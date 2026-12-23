import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'analise.dart';
import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

const appVersion = 'v0.7';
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
const nuvemUrl =
    'https://ederssilva-apps--ouvir-mp3-separador-separar-endpoint.us-east.modal.run';
const nuvemSenha = 'VZIkt1xfv8e552mqVWyD4s_IQkZD_wQa';
const accent = Color(0xFF7C5CFF);

Analysis _analyzeEntry(Float32List mono) => analyzeSamples(mono, 22050);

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
  int tab = 0;
  Analysis? analysis;
  bool analyzing = false;
  int transpose = 0;
  bool metroOn = false;
  double metroBpm = 100;
  Timer? metroTimer;
  final clickPlayer = AudioPlayer();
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
        final base = '${dir.path}/${stemNames[i].toLowerCase()}';
        final arquivo =
            await File('$base.mp3').exists() ? '$base.mp3' : '$base.wav';
        if (!await File(arquivo).exists()) { ok = false; break; }
        await players[i].setFilePath(arquivo);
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
    say('Última música restaurada. Analisando…');
    analisar();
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

  Future<void> analisar() async {
    if (mp3Path == null || analyzing) return;
    setState(() => analyzing = true);
    try {
      final decoded = await channel.invokeMapMethod<String, dynamic>(
        'decode',
        {'path': mp3Path, 'maxSeconds': 600, 'targetRate': 22050, 'mono': true},
      );
      final bytes = await File(decoded!['path'] as String).readAsBytes();
      final frames = min(decoded['frames'] as int, bytes.length ~/ 4);
      final mono =
          Float32List.view(bytes.buffer, bytes.offsetInBytes, frames);
      final result = await compute(_analyzeEntry, mono);
      setState(() {
        analysis = result;
        metroBpm = result.bpm.roundToDouble();
      });
      say('Tom ${result.keyName} · ${result.bpm.round()} BPM · '
          '${result.segments.length} acordes. Toque em Separar quando quiser.');
    } catch (e) {
      say('Não consegui analisar: $e');
    } finally {
      setState(() => analyzing = false);
    }
  }

  String transposed(ChordSeg seg) {
    final root = (seg.root + transpose) % 12;
    var name = noteNames[root < 0 ? root + 12 : root] + seg.suffix;
    if (seg.bassShare >= 0.6 && seg.bassPc != seg.root) {
      final rel = (seg.bassPc - seg.root) % 12;
      if (rel == 3 || rel == 4 || rel == 7) {
        final bass = (seg.bassPc + transpose) % 12;
        name += '/${noteNames[bass < 0 ? bass + 12 : bass]}';
      }
    }
    return name;
  }

  int get currentSegIndex {
    final a = analysis;
    if (a == null) return -1;
    final t = position.inMilliseconds / 1000;
    for (var i = 0; i < a.segments.length; i++) {
      if (t >= a.segments[i].start && t < a.segments[i].end) return i;
    }
    return a.segments.length - 1;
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


  Future<void> separarNuvem() async {
    if (mp3Path == null || busy) return;
    setState(() {
      busy = true;
      progress = 0;
      stemsReady = false;
    });
    await WakelockPlus.enable();
    await channel.invokeMethod('bgStart', {'nome': mp3Name, 'motor': 'nuvem'});
    final relogio = Stopwatch()..start();
    final timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && busy) {
        say('Separando na nuvem… ${relogio.elapsed.inSeconds} s '
            '(a primeira vez liga a placa de vídeo, ~1–2 min).');
      }
    });
    try {
      say('Enviando a música pra nuvem…');
      final bytes = await File(mp3Path!).readAsBytes();
      const fronteira = '----ouvirmp3fronteira';
      final corpo = BytesBuilder()
        ..add('--$fronteira\r\n'
                'Content-Disposition: form-data; name="arquivo"; '
                'filename="musica.mp3"\r\n'
                'Content-Type: audio/mpeg\r\n\r\n'
            .codeUnits)
        ..add(bytes)
        ..add('\r\n--$fronteira--\r\n'.codeUnits);
      final cliente = HttpClient();
      final req = await cliente.postUrl(Uri.parse(nuvemUrl));
      req.headers.set('x-senha', nuvemSenha);
      req.headers.set('content-type',
          'multipart/form-data; boundary=$fronteira');
      req.add(corpo.toBytes());
      final resp = await req.close();
      final zipBytes = await resp.fold<BytesBuilder>(
          BytesBuilder(), (b, parte) => b..add(parte));
      cliente.close();
      if (resp.statusCode != 200) {
        throw Exception('nuvem respondeu ${resp.statusCode}');
      }
      say('Baixou as trilhas. Preparando o mixer…');
      final arquivo = ZipDecoder().decodeBytes(zipBytes.toBytes());
      final dir = await getApplicationDocumentsDirectory();
      for (var i = 0; i < 6; i++) {
        final nome = '${stemNames[i].toLowerCase()}.mp3';
        final entrada = arquivo.files.firstWhere((f) => f.name == nome);
        final caminho = '${dir.path}/$nome';
        await File(caminho).writeAsBytes(entrada.content as List<int>);
        await players[i].setFilePath(caminho);
        await players[i].seek(Duration.zero);
      }
      setState(() {
        stemsReady = true;
        position = Duration.zero;
        duration = players[0].duration ?? Duration.zero;
      });
      applyVolumes();
      say('PRONTO na nuvem em ${relogio.elapsed.inSeconds} s. '
          'Aperte o play e mexa no mixer.');
    } catch (e) {
      say('ERRO na nuvem: $e');
    } finally {
      timer.cancel();
      await WakelockPlus.disable();
      await channel.invokeMethod('bgStop');
      setState(() => busy = false);
      await saveState();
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
                              say('MP3 escolhido. Analisando acordes…');
                              analisar();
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
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed:
                          (mp3Path == null || busy) ? null : separarNuvem,
                      icon: const Icon(Icons.cloud_upload),
                      label: const Text('Separar rápido (nuvem)'),
                    ),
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
            if (analysis != null) _chordStrip(),
            Expanded(child: _tabBody()),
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
                        icon: const Icon(Icons.timer, size: 28),
                        tooltip: 'Metrônomo',
                        onPressed: _metroSheet,
                      ),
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
            NavigationBar(
              selectedIndex: tab,
              onDestinationSelected: (i) => setState(() => tab = i),
              destinations: const [
                NavigationDestination(
                    icon: Icon(Icons.tune), label: 'Mixer'),
                NavigationDestination(
                    icon: Icon(Icons.lyrics), label: 'Cifra'),
                NavigationDestination(
                    icon: Icon(Icons.grid_view), label: 'Compassos'),
                NavigationDestination(
                    icon: Icon(Icons.piano), label: 'Diagramas'),
              ],
            ),
          ],
        ),
      ),
    );
  }


  Widget _chordStrip() {
    final a = analysis!;
    final cur = currentSegIndex;
    return SizedBox(
      height: 54,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        itemCount: a.segments.length,
        itemBuilder: (_, i) {
          final seg = a.segments[i];
          final active = i == cur;
          return GestureDetector(
            onTap: () =>
                seekAll(Duration(milliseconds: (seg.start * 1000).round())),
            child: Container(
              margin: const EdgeInsets.only(right: 6),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active ? Colors.white : const Color(0xFF262637),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(transposed(seg),
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: active ? Colors.black : Colors.grey.shade300)),
            ),
          );
        },
      ),
    );
  }

  Widget _tabBody() {
    switch (tab) {
      case 1:
        return _cifraTab();
      case 2:
        return _compassosTab();
      case 3:
        return _diagramasTab();
      default:
        return _mixerTab();
    }
  }

  Widget _mixerTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
          child: Row(
            children: [
              const Text('Mixer',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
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
                          size: 20, color: dim ? Colors.grey : Colors.white),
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
      ],
    );
  }

  Widget _emptyAnalysis(String texto) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          analyzing
              ? 'Analisando a música…'
              : (mp3Path == null
                  ? 'Escolha um MP3 na pasta acima para ver $texto.'
                  : 'Análise ainda não pronta.'),
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.grey.shade400),
        ),
      ),
    );
  }

  Widget _cifraTab() {
    final a = analysis;
    if (a == null) return _emptyAnalysis('a cifra');
    final cur = currentSegIndex;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Row(
            children: [
              Text('Tom ${a.keyName} · ${a.bpm.round()} BPM',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const Spacer(),
              const Text('Transpor'),
              IconButton(
                  icon: const Icon(Icons.remove),
                  onPressed: () => setState(() => transpose--)),
              Text(transpose > 0 ? '+$transpose' : '$transpose'),
              IconButton(
                  icon: const Icon(Icons.add),
                  onPressed: () => setState(() => transpose++)),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: a.segments.length,
            itemBuilder: (_, i) {
              final seg = a.segments[i];
              final active = i == cur;
              return ListTile(
                dense: true,
                leading: Text(
                    fmt(Duration(milliseconds: (seg.start * 1000).round())),
                    style: TextStyle(color: Colors.grey.shade500)),
                title: Text(transposed(seg),
                    style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: active ? accent : Colors.white)),
                trailing: Text('${(seg.confidence * 100).round()}%',
                    style: TextStyle(color: Colors.grey.shade500)),
                onTap: () => seekAll(
                    Duration(milliseconds: (seg.start * 1000).round())),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _compassosTab() {
    final a = analysis;
    if (a == null) return _emptyAnalysis('os compassos');
    final bars = (a.beats.length / 4).ceil();
    final t = position.inMilliseconds / 1000;
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: bars,
      itemBuilder: (_, bar) {
        final cells = <Widget>[];
        for (var beat = 0; beat < 4; beat++) {
          final idx = bar * 4 + beat;
          if (idx >= a.beats.length) {
            cells.add(const Expanded(child: SizedBox()));
            continue;
          }
          final bt = a.beats[idx];
          final seg = a.segments.firstWhere(
              (sg) => bt >= sg.start - 0.01 && bt < sg.end,
              orElse: () => a.segments.last);
          final isStart = (seg.start - bt).abs() < 0.05;
          final active = t >= bt &&
              (idx + 1 >= a.beats.length || t < a.beats[idx + 1]);
          cells.add(Expanded(
            child: GestureDetector(
              onTap: () =>
                  seekAll(Duration(milliseconds: (bt * 1000).round())),
              child: Container(
                height: 52,
                margin: const EdgeInsets.all(3),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: active ? Colors.white : const Color(0xFF262637),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(isStart ? transposed(seg) : '',
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: active ? Colors.black : Colors.grey.shade300)),
              ),
            ),
          ));
        }
        return Row(
          children: [
            SizedBox(
                width: 28,
                child: Text('${bar + 1}',
                    style: TextStyle(color: Colors.grey.shade500))),
            ...cells,
          ],
        );
      },
    );
  }

  static const _shapes = <String, String>{
    'C': 'x32010', 'Cm': 'x35543', 'C7': 'x32310', 'Cmaj7': 'x32000',
    'D': 'xx0232', 'Dm': 'xx0231', 'D7': 'xx0212', 'Dmaj7': 'xx0222',
    'E': '022100', 'Em': '022000', 'E7': '020100', 'Emaj7': '021100',
    'F': '133211', 'Fm': '133111', 'F7': '131211', 'Fmaj7': 'xx3210',
    'G': '320003', 'Gm': '355333', 'G7': '320001', 'Gmaj7': '320002',
    'A': 'x02220', 'Am': 'x02210', 'A7': 'x02020', 'Amaj7': 'x02120',
    'B': 'x24442', 'Bm': 'x24432', 'B7': 'x21202', 'Bmaj7': 'x24342',
  };

  Widget _diagram(String chord, bool active) {
    final base = chord.split('/').first;
    final shape = _shapes[base];
    return Column(
      children: [
        Text(chord,
            style: TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.bold,
                color: active ? Colors.white : Colors.grey.shade500)),
        const SizedBox(height: 8),
        Container(
          width: 150,
          height: 190,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: active ? Colors.white : const Color(0xFF3A3A4A),
            borderRadius: BorderRadius.circular(10),
          ),
          child: shape == null
              ? Center(
                  child: Text('sem diagrama',
                      style: TextStyle(
                          color: active ? Colors.black54 : Colors.grey)))
              : CustomPaint(painter: _FretPainter(shape, active)),
        ),
      ],
    );
  }

  Widget _diagramasTab() {
    final a = analysis;
    if (a == null) return _emptyAnalysis('os diagramas');
    final cur = currentSegIndex;
    final current = transposed(a.segments[cur]);
    final next = cur + 1 < a.segments.length
        ? transposed(a.segments[cur + 1])
        : '—';
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [_diagram(current, true), _diagram(next, false)],
        ),
        const SizedBox(height: 18),
        Text('Acorde atual e próximo · violão',
            style: TextStyle(color: Colors.grey.shade400)),
      ],
    );
  }

  void _toggleMetro(bool on) {
    metroTimer?.cancel();
    setState(() => metroOn = on);
    if (!on) return;
    _click();
    metroTimer = Timer.periodic(
        Duration(milliseconds: (60000 / metroBpm).round()), (_) => _click());
  }

  Future<void> _click() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/clique.wav');
      if (!await f.exists()) {
        final pcm = Int16List(2205);
        for (var i = 0; i < pcm.length; i++) {
          pcm[i] = (sin(2 * pi * 1800 * i / 44100) *
                  20000 *
                  (1 - i / pcm.length))
              .round();
        }
        await f.writeAsBytes(wavBytes(pcm, 2205));
      }
      await clickPlayer.setFilePath(f.path);
      await clickPlayer.play();
    } catch (_) {}
  }

  void _metroSheet() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Text('Metrônomo Inteligente',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  Switch(
                    value: metroOn,
                    onChanged: (v) {
                      _toggleMetro(v);
                      setSheet(() {});
                    },
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text('${metroBpm.round()} BPM',
                  style: const TextStyle(
                      fontSize: 36, fontWeight: FontWeight.bold)),
              Row(
                children: [
                  IconButton(
                      icon: const Icon(Icons.remove, size: 30),
                      onPressed: () {
                        setState(() => metroBpm--);
                        setSheet(() {});
                        if (metroOn) _toggleMetro(true);
                      }),
                  Expanded(
                    child: Slider(
                      value: metroBpm,
                      min: 40,
                      max: 200,
                      onChanged: (v) {
                        setState(() => metroBpm = v);
                        setSheet(() {});
                      },
                      onChangeEnd: (_) {
                        if (metroOn) _toggleMetro(true);
                      },
                    ),
                  ),
                  IconButton(
                      icon: const Icon(Icons.add, size: 30),
                      onPressed: () {
                        setState(() => metroBpm++);
                        setSheet(() {});
                        if (metroOn) _toggleMetro(true);
                      }),
                ],
              ),
              if (analysis != null)
                TextButton(
                  onPressed: () {
                    setState(() => metroBpm = analysis!.bpm.roundToDouble());
                    setSheet(() {});
                    if (metroOn) _toggleMetro(true);
                  },
                  child: const Text('Voltar ao original'),
                ),
            ],
          ),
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


class _FretPainter extends CustomPainter {
  _FretPainter(this.shape, this.active);
  final String shape;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = active ? Colors.black87 : Colors.white70
      ..strokeWidth = 1.4;
    final dot = Paint()..color = active ? Colors.black : Colors.white;
    final frets = shape.split('').map((c) => c == 'x' ? -1 : int.parse(c)).toList();
    final maxFret = frets.reduce(max);
    final baseFret = maxFret > 4 ? frets.where((f) => f > 0).reduce(min) : 1;
    final w = size.width, h = size.height;
    for (var sIdx = 0; sIdx < 6; sIdx++) {
      final x = w * sIdx / 5;
      canvas.drawLine(Offset(x, 14), Offset(x, h - 4), line);
    }
    for (var f = 0; f <= 4; f++) {
      final y = 14 + (h - 18) * f / 4;
      canvas.drawLine(Offset(0, y), Offset(w, y),
          Paint()
            ..color = line.color
            ..strokeWidth = f == 0 && baseFret == 1 ? 4 : 1.4);
    }
    for (var sIdx = 0; sIdx < 6; sIdx++) {
      final x = w * sIdx / 5;
      final fret = frets[sIdx];
      if (fret < 0) {
        final tp = TextPainter(
          text: TextSpan(
              text: '×',
              style: TextStyle(color: line.color, fontSize: 15)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(x - tp.width / 2, -4));
      } else if (fret == 0) {
        canvas.drawCircle(Offset(x, 5), 4,
            Paint()
              ..color = line.color
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4);
      } else {
        final rel = fret - baseFret + 1;
        final y = 14 + (h - 18) * (rel - 0.5) / 4;
        canvas.drawCircle(Offset(x, y), 9, dot);
      }
    }
    if (baseFret > 1) {
      final tp = TextPainter(
        text: TextSpan(
            text: '$baseFret',
            style: TextStyle(color: line.color, fontSize: 13)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, const Offset(-2, 10));
    }
  }

  @override
  bool shouldRepaint(covariant _FretPainter old) =>
      old.shape != shape || old.active != active;
}
