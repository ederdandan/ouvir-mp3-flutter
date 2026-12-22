import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

const modelUrl =
    'https://huggingface.co/StemSplitio/htdemucs-6s-onnx/resolve/main/htdemucs_6s_fp16weights.onnx';
const seg = 343980; // 7,8 s a 44,1 kHz
const stemNames = ['Bateria', 'Baixo', 'Outros', 'Voz', 'Guitarra', 'Piano'];
const channel = MethodChannel('separador/audio');

void main() => runApp(const SeparadorApp());

class SeparadorApp extends StatelessWidget {
  const SeparadorApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ouvir MP3 — Separador',
      theme: ThemeData.dark(useMaterial3: true),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String? mp3Path;
  String mp3Name = '';
  String provider = 'XNNPACK';
  int scopeSeconds = 60;
  bool busy = false;
  double progress = 0;
  final log = <String>[];
  final player = AudioPlayer();
  final wavPaths = <String, String>{};

  void say(String s) => setState(() => log.insert(0, s));

  Future<File> modelFile() async {
    final dir = await getApplicationDocumentsDirectory();
    final f = File('${dir.path}/htdemucs_6s_fp16.onnx');
    if (await f.exists() && await f.length() > 100000000) return f;
    say('Baixando o modelo de 136 MB (só desta vez)…');
    final client = HttpClient();
    final req = await client.getUrl(Uri.parse(modelUrl));
    final resp = await req.close();
    final sink = f.openWrite();
    var got = 0;
    await for (final chunk in resp) {
      sink.add(chunk);
      got += chunk.length;
      if (got % (10 * 1024 * 1024) < chunk.length) {
        say('Modelo: ${(got / 1048576).toStringAsFixed(0)} MB');
      }
    }
    await sink.close();
    client.close();
    say('Modelo guardado no aparelho.');
    return f;
  }

  OrtProvider providerEnum() {
    switch (provider) {
      case 'NNAPI':
        return OrtProvider.NNAPI;
      case 'CPU':
        return OrtProvider.CPU;
      default:
        return OrtProvider.XNNPACK;
    }
  }

  Future<void> separar() async {
    if (mp3Path == null || busy) return;
    setState(() {
      busy = true;
      progress = 0;
      wavPaths.clear();
    });
    final totalWatch = Stopwatch()..start();
    try {
      final model = await modelFile();
      say('Decodificando o MP3…');
      final decoded = await channel.invokeMapMethod<String, dynamic>(
        'decode',
        {'path': mp3Path, 'maxSeconds': scopeSeconds},
      );
      final rawPath = decoded!['path'] as String;
      final frames = decoded['frames'] as int;
      final bytes = await File(rawPath).readAsBytes();
      final interleaved =
          Float32List.view(bytes.buffer, bytes.offsetInBytes, frames * 2);
      say('Áudio pronto: ${(frames / 44100).toStringAsFixed(1)} s');

      final ort = OnnxRuntime();
      say('Aceleradores disponíveis: ${await ort.getAvailableProviders()}');
      final sessionWatch = Stopwatch()..start();
      final session = await ort.createSession(
        model.path,
        options: OrtSessionOptions(
          intraOpNumThreads: 4,
          interOpNumThreads: 1,
          providers: [providerEnum(), OrtProvider.CPU],
        ),
      );
      say('Sessão $provider aberta em '
          '${(sessionWatch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s');

      final hop = (seg * 0.75).floor();
      final starts = <int>[];
      for (var s = 0; s < frames; s += hop) {
        starts.add(min(s, max(0, frames - seg)));
        if (s + seg >= frames) break;
      }
      final uniqueStarts = starts.toSet().toList();
      final acc = List.generate(6, (_) => Float32List(2 * frames));
      final weight = Float32List(frames);
      final win = Float32List(seg);
      for (var i = 0; i < seg; i++) {
        win[i] = min(1.0, min(i, seg - 1 - i) / (seg / 4) + 0.001);
      }

      var done = 0;
      for (final start in uniqueStarts) {
        final segWatch = Stopwatch()..start();
        final mix = Float32List(2 * seg);
        final n = min(seg, frames - start);
        for (var i = 0; i < n; i++) {
          mix[i] = interleaved[(start + i) * 2];
          mix[seg + i] = interleaved[(start + i) * 2 + 1];
        }
        final input = await OrtValue.fromList(mix, [1, 2, seg]);
        final outputs = await session.run({'mix': input});
        final out = outputs.values.first;
        final data = await out.asFlattenedList();
        for (var s = 0; s < 6; s++) {
          final base = s * 2 * seg;
          for (var i = 0; i < n; i++) {
            final w = win[i];
            acc[s][start + i] += (data[base + i] as num).toDouble() * w;
            acc[s][frames + start + i] +=
                (data[base + seg + i] as num).toDouble() * w;
          }
        }
        for (var i = 0; i < n; i++) {
          weight[start + i] += win[i];
        }
        await input.dispose();
        await out.dispose();
        done++;
        setState(() => progress = done / uniqueStarts.length);
        say('Trecho $done de ${uniqueStarts.length}: '
            '${(segWatch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s');
      }
      await session.close();

      final dir = await getApplicationDocumentsDirectory();
      for (var s = 0; s < 6; s++) {
        final pcm = Int16List(2 * frames);
        var sumSq = 0.0;
        for (var i = 0; i < frames; i++) {
          final w = weight[i] == 0 ? 1.0 : weight[i];
          final l = (acc[s][i] / w).clamp(-1.0, 1.0);
          final r = (acc[s][frames + i] / w).clamp(-1.0, 1.0);
          pcm[i * 2] = (l * 32767).round();
          pcm[i * 2 + 1] = (r * 32767).round();
          sumSq += l * l;
        }
        final path = '${dir.path}/${stemNames[s].toLowerCase()}.wav';
        await File(path).writeAsBytes(wavBytes(pcm, frames));
        wavPaths[stemNames[s]] = path;
        say('${stemNames[s]}: energia '
            '${sqrt(sumSq / frames).toStringAsFixed(4)}');
      }
      // instrumental = soma de tudo menos a voz
      final inst = Int16List(2 * frames);
      for (var i = 0; i < frames; i++) {
        final w = weight[i] == 0 ? 1.0 : weight[i];
        var l = 0.0, r = 0.0;
        for (var s = 0; s < 6; s++) {
          if (s == 3) continue;
          l += acc[s][i] / w;
          r += acc[s][frames + i] / w;
        }
        inst[i * 2] = (l.clamp(-1.0, 1.0) * 32767).round();
        inst[i * 2 + 1] = (r.clamp(-1.0, 1.0) * 32767).round();
      }
      final instPath = '${dir.path}/instrumental.wav';
      await File(instPath).writeAsBytes(wavBytes(inst, frames));
      wavPaths['Instrumental'] = instPath;

      say('PRONTO em ${(totalWatch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s '
          'com $provider. Toque numa trilha pra ouvir.');
    } catch (e) {
      say('ERRO: $e');
    } finally {
      setState(() => busy = false);
    }
  }

  Uint8List wavBytes(Int16List pcm, int frames) {
    final dataSize = frames * 4;
    final b = BytesBuilder();
    void str(String s) => b.add(s.codeUnits);
    void u32(int v) =>
        b.add((ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
    void u16(int v) =>
        b.add((ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
    str('RIFF');
    u32(36 + dataSize);
    str('WAVEfmt ');
    u32(16);
    u16(1);
    u16(2);
    u32(44100);
    u32(44100 * 4);
    u16(4);
    u16(16);
    str('data');
    u32(dataSize);
    b.add(pcm.buffer.asUint8List(pcm.offsetInBytes, dataSize));
    return b.toBytes();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ouvir MP3 — Separador (protótipo)')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final picked = await FilePicker.pickFiles(
                        type: FileType.audio,
                      );
                      final f = picked.isEmpty ? null : picked.single;
                      if (f?.path != null) {
                        setState(() {
                          mp3Path = f!.path;
                          mp3Name = f.name;
                        });
                      }
                    },
              child: Text(mp3Name.isEmpty ? 'Escolher MP3' : mp3Name),
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'XNNPACK', label: Text('XNNPACK')),
                ButtonSegment(value: 'NNAPI', label: Text('NNAPI')),
                ButtonSegment(value: 'CPU', label: Text('Processador')),
              ],
              selected: {provider},
              onSelectionChanged: busy
                  ? null
                  : (s) => setState(() => provider = s.first),
            ),
            const SizedBox(height: 12),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 60, label: Text('1 minuto')),
                ButtonSegment(value: 600, label: Text('Música toda')),
              ],
              selected: {scopeSeconds},
              onSelectionChanged: busy
                  ? null
                  : (s) => setState(() => scopeSeconds = s.first),
            ),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: (mp3Path == null || busy) ? null : separar,
              child: const Text('Separar instrumentos'),
            ),
            if (busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: progress),
            ],
            if (wavPaths.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final name in [...stemNames, 'Instrumental'])
                    if (wavPaths[name] != null)
                      ActionChip(
                        label: Text('▶ $name'),
                        onPressed: () async {
                          await player.setFilePath(wavPaths[name]!);
                          await player.play();
                        },
                      ),
                  ActionChip(
                    label: const Text('⏸ Parar'),
                    onPressed: () => player.pause(),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Expanded(
              child: ListView.builder(
                itemCount: log.length,
                itemBuilder: (_, i) => Text(log[i]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
