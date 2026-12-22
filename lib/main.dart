import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

const appVersion = 'v0.4';
const modelUrl =
    'https://huggingface.co/StemSplitio/htdemucs-6s-onnx/resolve/main/htdemucs_6s_fp16weights.onnx';
const seg = 343980; // 7,8 s a 44,1 kHz
const stemNames = ['Voz', 'Bateria', 'Baixo', 'Guitarra', 'Piano', 'Outros'];
const stemModelIndex = [3, 0, 1, 4, 5, 2];
const stemIcons = [
  Icons.mic,
  Icons.album,
  Icons.graphic_eq,
  Icons.music_note,
  Icons.piano,
  Icons.more_horiz,
];
const channel = MethodChannel('separador/audio');
const accent = Color(0xFF7C5CFF);

void main() => runApp(const SeparadorApp());

class SeparadorApp extends StatelessWidget {
  const SeparadorApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ouvir MP3 — Separador',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF101018),
        colorScheme: const ColorScheme.dark(
          primary: accent,
          surface: Color(0xFF1B1B28),
        ),
        sliderTheme: const SliderThemeData(
          activeTrackColor: accent,
          thumbColor: Colors.white,
          trackHeight: 3,
        ),
      ),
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
  String status = 'Escolha um MP3 para começar.';
  final log = <String>[];

  // Um player por trilha, pré-carregados: o play é instantâneo e o mixer
  // mexe no volume de cada um em tempo real, como no Moises.
  final players = List.generate(6, (_) => AudioPlayer());
  final originalPlayer = AudioPlayer();
  final volumes = List.filled(6, 1.0);
  final muted = List.filled(6, false);
  final solo = List.filled(6, false);
  bool stemsReady = false;
  bool playing = false;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  Timer? ticker;

  @override
  void initState() {
    super.initState();
    restoreState();
    ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      final p = stemsReady ? players[0] : originalPlayer;
      setState(() {
        position = p.position;
        duration = p.duration ?? duration;
        playing = p.playing;
      });
    });
  }

  @override
  void dispose() {
    ticker?.cancel();
    for (final p in players) {
      p.dispose();
    }
    originalPlayer.dispose();
    super.dispose();
  }

  Future<void> saveState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('mp3Path', mp3Path ?? '');
    await prefs.setString('mp3Name', mp3Name);
    await prefs.setString('provider', provider);
    await prefs.setInt('scope', scopeSeconds);
    await prefs.setBool('stemsReady', stemsReady);
  }

  Future<void> restoreState() async {
    final prefs = await SharedPreferences.getInstance();
    final path = prefs.getString('mp3Path') ?? '';
    if (path.isEmpty || !await File(path).exists()) return;
    setState(() {
      mp3Path = path;
      mp3Name = prefs.getString('mp3Name') ?? '';
      provider = prefs.getString('provider') ?? 'XNNPACK';
      scopeSeconds = prefs.getInt('scope') ?? 60;
    });
    await originalPlayer.setFilePath(path);
    if (prefs.getBool('stemsReady') ?? false) {
      final dir = await getApplicationDocumentsDirectory();
      var ok = true;
      for (var i = 0; i < 6; i++) {
        final wav = '${dir.path}/${stemNames[i].toLowerCase()}.wav';
        if (!await File(wav).exists()) { ok = false; break; }
        await players[i].setFilePath(wav);
      }
      if (ok) {
        setState(() {
          stemsReady = true;
          duration = players[0].duration ?? Duration.zero;
        });
        applyVolumes();
        say('Trilhas da última separação restauradas. Aperte o play.');
        return;
      }
    }
    applyVolumes();
    say('Última música restaurada. Toque em Separar.');
  }

  void say(String s) => setState(() {
        status = s;
        log.insert(0, s);
      });

  void applyVolumes() {
    final anySolo = solo.any((s) => s);
    for (var i = 0; i < 6; i++) {
      final audible = stemsReady && !muted[i] && (!anySolo || solo[i]);
      players[i].setVolume(audible ? volumes[i] : 0);
    }
    originalPlayer.setVolume(stemsReady ? 0 : 1);
  }

  Future<void> togglePlay() async {
    final all = stemsReady ? players : [originalPlayer];
    if (playing) {
      for (final p in all) {
        await p.pause();
      }
    } else {
      // realinha todo mundo antes de tocar
      final pos = position;
      for (final p in all) {
        await p.seek(pos);
      }
      for (final p in all) {
        p.play();
      }
    }
    setState(() => playing = !playing);
  }

  Future<void> seekAll(Duration d) async {
    final all = stemsReady ? players : [originalPlayer];
    for (final p in all) {
      await p.seek(d);
    }
    setState(() => position = d);
  }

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
        say('Baixando o modelo: ${(got / 1048576).toStringAsFixed(0)} MB');
      }
    }
    await sink.close();
    client.close();
    return f;
  }

  OrtProvider providerEnum() {
    switch (provider) {
      case 'XNNPACK':
        return OrtProvider.XNNPACK;
      case 'CPU':
        return OrtProvider.CPU;
      default:
        return OrtProvider.NNAPI;
    }
  }

  Future<void> separar() async {
    if (mp3Path == null || busy) return;
    setState(() {
      busy = true;
      progress = 0;
      stemsReady = false;
    });
    final totalWatch = Stopwatch()..start();
    try {
      await WakelockPlus.enable();
      await channel.invokeMethod('bgStart',
          {'texto': 'Separando $mp3Name com $provider…'});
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

      final ort = OnnxRuntime();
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
        final eta = segWatch.elapsedMilliseconds *
            (uniqueStarts.length - done) /
            1000;
        setState(() => progress = done / uniqueStarts.length);
        say('Separando… trecho $done de ${uniqueStarts.length} '
            '(${(segWatch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s, '
            'faltam ~${eta.toStringAsFixed(0)} s)');
      }
      await session.close();

      final dir = await getApplicationDocumentsDirectory();
      for (var ui = 0; ui < 6; ui++) {
        final s = stemModelIndex[ui];
        final pcm = Int16List(2 * frames);
        for (var i = 0; i < frames; i++) {
          final w = weight[i] == 0 ? 1.0 : weight[i];
          final l = (acc[s][i] / w).clamp(-1.0, 1.0);
          final r = (acc[s][frames + i] / w).clamp(-1.0, 1.0);
          pcm[i * 2] = (l * 32767).round();
          pcm[i * 2 + 1] = (r * 32767).round();
        }
        final path = '${dir.path}/${stemNames[ui].toLowerCase()}.wav';
        await File(path).writeAsBytes(wavBytes(pcm, frames));
        // pré-carrega: quando tocar no play, já está pronto
        await players[ui].setFilePath(path);
        await players[ui].seek(Duration.zero);
      }
      setState(() {
        stemsReady = true;
        position = Duration.zero;
        duration = Duration(milliseconds: (frames * 1000 / 44100).round());
      });
      applyVolumes();
      say('PRONTO em ${(totalWatch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s '
          'com $provider. Aperte o play e mexa no mixer.');
    } catch (e) {
      say('ERRO: $e');
    } finally {
      await WakelockPlus.disable();
      await channel.invokeMethod('bgStop');
      setState(() => busy = false);
      await saveState();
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

  String fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  void preset(String kind) {
    setState(() {
      for (var i = 0; i < 6; i++) {
        muted[i] = false;
        solo[i] = false;
        volumes[i] = 1;
      }
      if (kind == 'karaoke') muted[0] = true; // sem voz
      if (kind == 'voz') solo[0] = true;
    });
    applyVolumes();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            // cabeçalho estilo Moises
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.music_note, color: accent),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          mp3Name.isEmpty ? 'Ouvir MP3' : mp3Name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w600),
                        ),
                        Text(
                          'Separador de instrumentos · $appVersion',
                          style: TextStyle(
                              fontSize: 13, color: Colors.grey.shade400),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.folder_open),
                    tooltip: 'Escolher MP3',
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
                                stemsReady = false;
                              });
                              await originalPlayer.setFilePath(f!.path!);
                              applyVolumes();
                              say('MP3 escolhido. Toque em Separar.');
                              await saveState();
                            }
                          },
                  ),
                ],
              ),
            ),
            // controles de separação
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: SegmentedButton<String>(
                          segments: const [
                            ButtonSegment(
                                value: 'NNAPI', label: Text('NNAPI ⚠')),
                            ButtonSegment(
                                value: 'XNNPACK', label: Text('XNNPACK')),
                            ButtonSegment(
                                value: 'CPU', label: Text('Processador')),
                          ],
                          selected: {provider},
                          onSelectionChanged: busy
                              ? null
                              : (s) {
                                  setState(() => provider = s.first);
                                  saveState();
                                },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: SegmentedButton<int>(
                          segments: const [
                            ButtonSegment(value: 60, label: Text('1 minuto')),
                            ButtonSegment(
                                value: 600, label: Text('Música toda')),
                          ],
                          selected: {scopeSeconds},
                          onSelectionChanged: busy
                              ? null
                              : (s) {
                                  setState(() => scopeSeconds = s.first);
                                  saveState();
                                },
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton(
                        onPressed:
                            (mp3Path == null || busy) ? null : separar,
                        child: const Text('Separar'),
                      ),
                    ],
                  ),
                  if (busy) ...[
                    const SizedBox(height: 10),
                    LinearProgressIndicator(value: progress),
                  ],
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(status,
                        style: TextStyle(
                            fontSize: 13, color: Colors.grey.shade300)),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            // presets
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
              child: Row(
                children: [
                  const Text('Mixer',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  ActionChip(
                      label: const Text('Karaokê'),
                      onPressed: stemsReady ? () => preset('karaoke') : null),
                  const SizedBox(width: 8),
                  ActionChip(
                      label: const Text('Só voz'),
                      onPressed: stemsReady ? () => preset('voz') : null),
                  const SizedBox(width: 8),
                  ActionChip(
                      label: const Text('Tudo'),
                      onPressed: stemsReady ? () => preset('tudo') : null),
                ],
              ),
            ),
            // trilhas do mixer
            Expanded(
              child: ListView.builder(
                itemCount: 6,
                itemBuilder: (_, i) {
                  final dim = !stemsReady || muted[i];
                  return Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 20,
                          backgroundColor: dim
                              ? Colors.grey.shade800
                              : accent.withValues(alpha: 0.3),
                          child: Icon(stemIcons[i],
                              size: 20,
                              color: dim ? Colors.grey : Colors.white),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 74,
                          child: Text(stemNames[i],
                              style: TextStyle(
                                  color: dim ? Colors.grey : Colors.white)),
                        ),
                        Expanded(
                          child: Slider(
                            value: volumes[i],
                            onChanged: stemsReady
                                ? (v) {
                                    setState(() => volumes[i] = v);
                                    applyVolumes();
                                  }
                                : null,
                          ),
                        ),
                        _miniChip('M', muted[i], () {
                          setState(() => muted[i] = !muted[i]);
                          applyVolumes();
                        }),
                        const SizedBox(width: 6),
                        _miniChip('S', solo[i], () {
                          setState(() => solo[i] = !solo[i]);
                          applyVolumes();
                        }),
                      ],
                    ),
                  );
                },
              ),
            ),
            // transporte fixo
            Container(
              color: const Color(0xFF171724),
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
              child: Column(
                children: [
                  Row(
                    children: [
                      Text(fmt(position),
                          style: const TextStyle(fontSize: 12)),
                      Expanded(
                        child: Slider(
                          value: duration.inMilliseconds == 0
                              ? 0
                              : (position.inMilliseconds /
                                      duration.inMilliseconds)
                                  .clamp(0.0, 1.0),
                          onChanged: (v) => seekAll(Duration(
                              milliseconds:
                                  (v * duration.inMilliseconds).round())),
                        ),
                      ),
                      Text(fmt(duration),
                          style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.replay_10, size: 30),
                        onPressed: () =>
                            seekAll(position - const Duration(seconds: 10)),
                      ),
                      const SizedBox(width: 18),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          shape: const CircleBorder(),
                          padding: const EdgeInsets.all(18),
                        ),
                        onPressed: mp3Path == null ? null : togglePlay,
                        child: Icon(playing ? Icons.pause : Icons.play_arrow,
                            size: 32),
                      ),
                      const SizedBox(width: 18),
                      IconButton(
                        icon: const Icon(Icons.forward_10, size: 30),
                        onPressed: () =>
                            seekAll(position + const Duration(seconds: 10)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _miniChip(String label, bool active, VoidCallback onTap) {
    return InkWell(
      onTap: stemsReady ? onTap : null,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? accent : Colors.grey.shade800,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(label,
            style: TextStyle(
                fontWeight: FontWeight.bold,
                color: active ? Colors.white : Colors.grey.shade300)),
      ),
    );
  }
}
