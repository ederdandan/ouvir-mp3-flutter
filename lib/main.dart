
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'analise.dart';
import 'logica.dart';

const appVersion = 'v0.23';
const nuvemUrl =
    'https://ederssilva-apps--ouvir-mp3-separador-api.us-east.modal.run';
const nuvemSenha = 'VZIkt1xfv8e552mqVWyD4s_IQkZD_wQa';
const channel = MethodChannel('separador/audio');
const fundo = Color(0xFF10141A);
const superficie = Color(0xFF1C232D);
const destaque = Color(0xFF35C4D8);
const stemNames = [
  'Voz', 'Bateria', 'Baixo', 'Guitarra', 'Piano', 'Outros',
  'Cordas (violão + viola)', 'Acompanhamento', 'Resto da banda',
];
const stemFiles = [
  'voz', 'bateria', 'baixo', 'guitarra', 'piano', 'outros',
  'cordas', 'acompanhamento', 'resto',
];
const stemIcons = [
  Icons.mic, Icons.album, Icons.graphic_eq,
  Icons.music_note, Icons.piano, Icons.more_horiz,
  Icons.music_note, Icons.library_music, Icons.more_horiz,
];
// O que cada escolha entrega. Violao e viola caem juntos em "cordas":
// nenhum modelo atual separa os dois de forma confiavel.
const modosSeparacao = <String, List<String>>{
  'voz-violao': ['voz', 'acompanhamento'],
  'voz-cordas': ['voz', 'cordas', 'resto'],
  'banda': ['voz', 'bateria', 'baixo', 'guitarra', 'piano', 'outros'],
};
// Separacao basica (estilo print de referencia, identidade propria):
// rotulo -> instrumentos pedidos a nuvem
const separacaoBasica = <String, List<String>>{
  'Vocais, Bateria, Baixo, Outros': ['voz', 'bateria', 'baixo', 'outros'],
  'Vocais + Instrumental': ['voz', 'acompanhamento'],
  'Pra cantar junto (karaokê)': ['voz', 'acompanhamento'],
  'Pra tocar viola/violão junto': ['voz', 'cordas', 'resto'],
  'Banda completa': ['voz', 'bateria', 'baixo', 'guitarra', 'piano', 'outros'],
};
// interruptores da separacao personalizada: id -> rotulo
const instrumentosPersonalizados = <String, String>{
  'voz': 'Voz',
  'bateria': 'Bateria',
  'baixo': 'Baixo',
  'guitarra': 'Guitarra / Violão',
  'piano': 'Piano / Teclado',
  'outros': 'Outros',
  'cordas': 'Cordas (viola + violão juntos)',
};
const extraNames = [
  'Pad', 'Piano (gerado)', 'Baixo (gerado)', 'Bateria (gerada)',
  '2ª voz', '3ª voz', 'Voz grave', 'Voz aguda',
];
const extraFiles = [
  'pad', 'piano-gerado', 'baixo-gerado', 'bateria-gerada',
  'segunda-voz', 'terca-voz', 'voz-grave', 'voz-aguda',
];
const extraIcons = [
  Icons.waves, Icons.piano, Icons.graphic_eq, Icons.album,
  Icons.mic, Icons.mic, Icons.record_voice_over, Icons.record_voice_over,
];

Analysis _analyzeEntry(Float32List mono) => analyzeSamples(mono, 22050);

void main() => runApp(const SeparadorApp());

class SeparadorApp extends StatelessWidget {
  const SeparadorApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ouvir MP3',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: fundo,
        colorScheme: const ColorScheme.dark(
            primary: destaque, surface: superficie),
        // alvo de toque mínimo de 48dp em todo botão (UX item 7)
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
              minimumSize: const Size(48, 48)),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
              minimumSize: const Size(48, 48)),
        ),
        textButtonTheme: TextButtonThemeData(
          style:
              TextButton.styleFrom(minimumSize: const Size(48, 48)),
        ),
        sliderTheme: const SliderThemeData(
          activeTrackColor: destaque,
          thumbColor: Colors.white,
          trackHeight: 3,
        ),
      ),
      home: const HomePage(),
    );
  }
}

class Projeto {
  Projeto(this.id, this.nome, this.artista, this.data, this.dir);
  final String id;
  String nome;
  String artista;
  final DateTime data;
  final Directory dir;
  bool separado = false;
  // repertório (item 14): tom/BPM/modo no item, recentes, fixar
  String? tom;
  double? bpm;
  String? modo;
  bool fixado = false;
  DateTime? ultimoUso;
}

class LinhaLetra {
  LinhaLetra(this.inicio, this.fim, this.texto);
  final double inicio, fim;
  final String texto;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  // biblioteca
  final projetos = <Projeto>[];
  String busca = '';
  bool carregandoBiblioteca = true;

  // projeto aberto
  Projeto? projeto;
  Analysis? analysis;
  var letra = <LinhaLetra>[];
  final players = List.generate(stemFiles.length, (_) => AudioPlayer());
  final originalPlayer = AudioPlayer();
  final volumes = List.filled(stemFiles.length, 0.8);
  final muted = List.filled(stemFiles.length, false);
  final solo = List.filled(stemFiles.length, false);
  final stemPronta = List.filled(stemFiles.length, false);
  final extraPlayers = List.generate(8, (_) => AudioPlayer());
  final extraPronta = List.filled(8, false);
  final extraVolumes = List.filled(8, 0.0);
  final extraMuted = List.filled(8, false);
  bool gerando = false;
  bool separando = false;
  String etapa = '';
  double progresso = 0;
  bool cifraSimples = false;
  var conferencia = <int, Map<String, dynamic>>{};
  bool conferindo = false;
  // motor que gerou a cifra exibida: 'btc' (nuvem) ou 'local'
  // (aparelho, reserva). segmentosLocais guarda a cifra do aparelho
  // pra dupla conferência mesmo depois que a do BTC entra.
  String motorCifra = 'local';
  var segmentosLocais = <ChordSeg>[];
  bool refazendoCifra = false;

  // scroll sincronizado das abas Cifra e Compassos: controller e
  // chaves estáveis por item; arrastar pausa o automático da aba e
  // aparece o botão "Voltar ao atual".
  final cifraScroll = ScrollController();
  final compassosScroll = ScrollController();
  final _chavesCifraLetra = <int, GlobalKey>{};
  final _chavesCifraAcordes = <int, GlobalKey>{};
  final _chavesCompassos = <int, GlobalKey>{};
  bool autoScrollCifra = true;
  bool autoScrollCompassos = true;
  bool _arrastandoCifra = false;
  bool _arrastandoCompassos = false;
  int _ultimoAlvoCifra = -9999;
  int _ultimoAlvoCompasso = -9999;
  int tab = 0;
  int transpose = 0;
  double studySpeed = 1;
  Duration? loopA, loopB;
  bool playing = false;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  Timer? ticker;
  int _ultimoSalvo = -1;

  // metronomo
  bool metroOn = false;
  double metroBpm = 100;
  double metroVolume = 0.7;
  double metroPan = 0;
  double subdiv = 1;
  final clickPlayer = AudioPlayer();
  String _cliqueChave = '';
  int metaAnaliseVersao = 3;

  String arquivoMusica = 'musica.mp3';
  String modoSeparacao = 'voz-cordas';
  // modo lembrado entre músicas (preferencias.json); null = nunca
  // escolheu, a folha de modos aparece na primeira música
  String? modoLembrado;
  // escolha de instrumentos (basica ou personalizada) + HI-FI,
  // lembrada entre musicas e salva no projeto
  List<String> instrumentosEscolhidos = ['voz', 'cordas', 'resto'];
  bool hifi = false;
  bool tutorialVisto = false;
  // preset do mixer: 'karaoke' | 'so-voz' | 'tudo' | 'personalizado'
  String presetAtivo = 'tudo';
  // modo "ouvir original" (item 6): só o original toca
  bool ouvirOriginal = false;
  // cifra: leitura limpa é o padrão; tempos e ✓/⚠ só no conferir
  bool modoConferir = false;
  double cifraFonte = 1.0;
  // --- núcleo de áudio: só player audível e pronto toca ---
  bool _querTocar = false;
  bool _originalPronto = false;
  bool _cliquePronto = false;
  final _trilhaTocando = List.filled(stemFiles.length, false);
  final _extraTocando = List.filled(8, false);
  bool _originalTocando = false;
  bool _cliqueTocando = false;
  String _ultimaSelecao = '';
  int _syncGen = 0;
  bool _entradaEmCurso = false;
  bool get temTrilhas => stemPronta.any((p) => p);
  double get bpmOriginal => analysis?.bpm ?? metroBpm;

  @override
  void initState() {
    super.initState();
    carregarBiblioteca();
    ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted || projeto == null) return;
      // posição vem de um player que está tocando de verdade; sem
      // nenhum audível tocando (tudo mutado), a posição congela e
      // retoma do mesmo ponto ao desmutar
      final ref = _playerReferencia();
      setState(() {
        if (ref != null && ref.playing) {
          position = ref.position;
          duration = ref.duration ?? duration;
        }
        playing = _querTocar;
      });
      if (_querTocar &&
          !_entradaEmCurso &&
          ref != null &&
          !ref.playing &&
          duration > Duration.zero &&
          position >= duration - const Duration(milliseconds: 400)) {
        // chegou ao fim: desliga o desejo e limpa quem tocava
        _querTocar = false;
        _pausarTocando();
        setState(() => playing = false);
      }
      if (loopA != null && loopB != null && position >= loopB!) {
        seekAll(loopA!);
      }
      _checarAutoScroll();
      if (playing && position.inSeconds % 5 == 0 &&
          position.inSeconds != _ultimoSalvo) {
        _ultimoSalvo = position.inSeconds;
        salvarMeta();
      }
    });
  }

  @override
  void dispose() {
    ticker?.cancel();
    cifraScroll.dispose();
    compassosScroll.dispose();
    for (final p in players) {
      p.dispose();
    }
    originalPlayer.dispose();
    clickPlayer.dispose();
    for (final p in extraPlayers) {
      p.dispose();
    }
    super.dispose();
  }

  // ---------- biblioteca / projetos ----------

  Future<Directory> pastaProjetos() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/projetos');
    await dir.create(recursive: true);
    return dir;
  }

  Future<File> _arquivoPreferencias() async {
    final docs = await getApplicationDocumentsDirectory();
    return File('${docs.path}/preferencias.json');
  }

  Future<void> _carregarPreferencias() async {
    try {
      final f = await _arquivoPreferencias();
      if (!await f.exists()) return;
      final pref =
          jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final modo = pref['modoSeparacao'] as String?;
      if (modo != null && modosSeparacao.containsKey(modo)) {
        modoLembrado = modo;
        modoSeparacao = modo;
      }
      final inst = (pref['instrumentos'] as List?)?.cast<String>();
      if (inst != null && inst.isNotEmpty) {
        instrumentosEscolhidos =
            inst.where(stemFiles.contains).toList();
      }
      hifi = pref['hifi'] as bool? ?? false;
      tutorialVisto = pref['tutorialVisto'] as bool? ?? false;
    } catch (_) {}
  }

  Future<void> _salvarPreferencias() async {
    try {
      final f = await _arquivoPreferencias();
      await f.writeAsString(jsonEncode({
        'modoSeparacao': modoLembrado,
        'instrumentos': instrumentosEscolhidos,
        'hifi': hifi,
        'tutorialVisto': tutorialVisto,
      }));
    } catch (_) {}
  }

  Future<void> carregarBiblioteca() async {
    await _carregarPreferencias();
    final raiz = await pastaProjetos();
    final lista = <Projeto>[];
    await for (final e in raiz.list()) {
      if (e is! Directory) continue;
      final metaFile = File('${e.path}/meta.json');
      if (!await metaFile.exists()) continue;
      try {
        final meta = jsonDecode(await metaFile.readAsString())
            as Map<String, dynamic>;
        final p = Projeto(
          meta['id'] as String,
          meta['nome'] as String? ?? 'Sem nome',
          meta['artista'] as String? ?? '',
          DateTime.tryParse(meta['data'] as String? ?? '') ?? DateTime.now(),
          e,
        );
        p.separado = await File('${e.path}/voz.mp3').exists() ||
            await File('${e.path}/voz.wav').exists();
        p.modo = meta['modoSeparacao'] as String?;
        p.fixado = meta['fixado'] as bool? ?? false;
        p.ultimoUso =
            DateTime.tryParse(meta['ultimoUso'] as String? ?? '');
        final a = meta['analise'] as Map<String, dynamic>?;
        p.tom = a?['keyName'] as String?;
        p.bpm = (a?['bpm'] as num?)?.toDouble();
        lista.add(p);
      } catch (_) {}
    }
    // fixados primeiro; depois recentes (último uso, senão criação)
    lista.sort((a, b) {
      if (a.fixado != b.fixado) return a.fixado ? -1 : 1;
      return (b.ultimoUso ?? b.data).compareTo(a.ultimoUso ?? a.data);
    });
    setState(() {
      projetos
        ..clear()
        ..addAll(lista);
      carregandoBiblioteca = false;
    });
    if (!tutorialVisto && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !tutorialVisto) mostrarTutorial();
      });
    }
  }

  Map<String, dynamic> _segJson(ChordSeg s) => {
        'start': s.start, 'end': s.end, 'chord': s.chord,
        'root': s.root, 'suffix': s.suffix,
        'confidence': s.confidence, 'bassPc': s.bassPc,
        'bassShare': s.bassShare,
      };

  ChordSeg _segDeJson(Map s) => ChordSeg(
        (s['start'] as num).toDouble(),
        (s['end'] as num).toDouble(),
        s['chord'] as String,
        s['root'] as int,
        s['suffix'] as String,
        (s['confidence'] as num).toDouble(),
        s['bassPc'] as int,
        (s['bassShare'] as num).toDouble(),
      );

  Future<void> salvarMeta() async {
    final p = projeto;
    if (p == null) return;
    final meta = <String, dynamic>{
      'id': p.id,
      'nome': p.nome,
      'artista': p.artista,
      'data': p.data.toIso8601String(),
      'transpose': transpose,
      'posicao': position.inMilliseconds,
      'arquivo': arquivoMusica,
      'cifraSimples': cifraSimples,
      'modoSeparacao': modoSeparacao,
      'instrumentos': instrumentosEscolhidos,
      'hifi': hifi,
      'fixado': p.fixado,
      'ultimoUso': (p.ultimoUso ?? p.data).toIso8601String(),
      'cifraFonte': cifraFonte,
      'volumes': volumes,
      'letra': [
        for (final l in letra)
          {'inicio': l.inicio, 'fim': l.fim, 'texto': l.texto}
      ],
      // dupla conferência (✓/⚠) sobrevive a fechar e reabrir;
      // chave vira texto porque JSON não tem chave inteira
      'conferencia': {
        for (final e in conferencia.entries) '${e.key}': e.value,
      },
      if (analysis != null)
        'analise': {
          'versao': 3,
          'duration': analysis!.duration,
          'bpm': analysis!.bpm,
          'keyName': analysis!.keyName,
          'keyShort': analysis!.keyShort,
          'beats': analysis!.beats,
          'downbeat': analysis!.downbeat,
          // qual motor gerou a cifra exibida e a cifra do aparelho
          // guardada pra conferir (projeto antigo não tem: abre local)
          'motor': motorCifra,
          'segments': [for (final s in analysis!.segments) _segJson(s)],
          'segmentosLocais': [for (final s in segmentosLocais) _segJson(s)],
        },
    };
    await File('${p.dir.path}/meta.json')
        .writeAsString(jsonEncode(meta));
  }


  Future<void> adicionarMusica() async {
    // Seletor aberto: o filtro por extensao do Android barra m4a
    // (mime audio/mp4 nao casa com a extensao). Validamos aqui.
    final picked = await FilePicker.pickFiles(type: FileType.any);
    if (picked.isEmpty || picked.first.path == null) return;
    final caminho = picked.first.path!;
    final extEscolhida = caminho.split('.').last.toLowerCase();
    if (!extensoesSuportadas.contains(extEscolhida) &&
        extEscolhida != 'ouvirmp3') {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'Formato .$extEscolhida nao suportado. Use MP3, WAV, FLAC, M4A, MP4, MOV ou WMA.')));
      }
      return;
    }
    if (caminho.toLowerCase().endsWith('.ouvirmp3')) {
      await importarProjeto(caminho);
      return;
    }
    final nome = picked.first.name
        .replaceAll(RegExp(r'\.(mp3|wav|flac|m4a|mp4|mov|wma|ogg|aac)$', caseSensitive: false), '');
    await importarArquivoLocal(caminho, nome);
  }

  // Copia o arquivo pra dentro do projeto, converte pra WAV quando o
  // formato nao e mp3/wav (player e analise dominam WAV) e abre separando.
  Future<void> importarArquivoLocal(String caminho, String nome) async {
    final raiz = await pastaProjetos();
    final id = DateTime.now().millisecondsSinceEpoch.toString();
    final dir = Directory('${raiz.path}/$id');
    await dir.create(recursive: true);
    final ext = caminho.split('.').last.toLowerCase();
    arquivoMusica = 'musica.$ext';
    await File(caminho).copy('${dir.path}/$arquivoMusica');
    if (ext != 'mp3' && ext != 'wav') {
      try {
        const canal = MethodChannel('separador/audio');
        await canal.invokeMethod('converterWav', {
          'entrada': '${dir.path}/$arquivoMusica',
          'saida': '${dir.path}/musica.wav',
        });
        await File('${dir.path}/$arquivoMusica').delete();
        arquivoMusica = 'musica.wav';
      } catch (_) {
        // mantem o original se a conversao falhar
      }
    }
    final p = Projeto(id, nome, '', DateTime.now(), dir);
    await abrirProjeto(p, novo: true);
  }


  Future<void> gravarMusica() async {
    final gravador = AudioRecorder();
    if (!await gravador.hasPermission()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Preciso da permissão do microfone pra gravar.')));
      }
      return;
    }
    final raiz = await pastaProjetos();
    final id = DateTime.now().millisecondsSinceEpoch.toString();
    final dir = Directory('${raiz.path}/$id');
    await dir.create(recursive: true);
    arquivoMusica = 'musica.m4a';
    await gravador.start(const RecordConfig(),
        path: '${dir.path}/musica.m4a');
    if (!mounted) return;
    final parar = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Gravando…'),
        content: const Text(
            'Toque ou cante. Quando terminar, toque em Parar e a gente separa.'),
        actions: [
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Parar e separar')),
        ],
      ),
    );
    await gravador.stop();
    await gravador.dispose();
    if (parar != true) return;
    final agora = DateTime.now();
    final p = Projeto(
        id,
        'Gravação ${agora.day}/${agora.month} ${agora.hour}:${agora.minute.toString().padLeft(2, '0')}',
        '',
        agora,
        dir);
    await abrirProjeto(p, novo: true);
  }

  Future<void> adicionarLinkDireto() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Link direto da música'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                  hintText: 'https://.../musica.mp3'),
            ),
            const SizedBox(height: 10),
            Text(
              'Precisa ser o endereço do arquivo (terminando em .mp3, '
              '.m4a...). Link de página de vídeo não baixa aqui — '
              'baixe o arquivo no aparelho e use "Apps de Arquivos".',
              style: TextStyle(color: Colors.grey.shade400, fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Importar')),
        ],
      ),
    );
    final url = ctrl.text.trim();
    if (ok != true || url.isEmpty) return;
    if (!linkDiretoValido(url)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Esse link não é de um arquivo de música direto. '
                'Ele precisa terminar em .mp3, .m4a, .wav etc.')));
      }
      return;
    }
    try {
      setState(() {
        separando = true;
        etapa = 'Baixando a música do link…';
      });
      final cliente = HttpClient();
      final req = await cliente
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 30));
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) {
        throw Exception('o servidor respondeu ${resp.statusCode}');
      }
      final bytes = BytesBuilder();
      await for (final parte in resp.timeout(const Duration(minutes: 5))) {
        bytes.add(parte);
        if (bytes.length > 90 * 1024 * 1024) {
          throw Exception('arquivo maior que 90 MB');
        }
      }
      cliente.close();
      final temp = File(
          '${(await getTemporaryDirectory()).path}/link.${extensaoDe(url)}');
      await temp.writeAsBytes(bytes.toBytes());
      setState(() => separando = false);
      await importarArquivoLocal(temp.path, nomeDoLink(url));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Não consegui baixar esse link: $e')));
      }
      setState(() => separando = false);
    }
  }

  Future<void> importarProjeto(String caminho) async {
    try {
      final bytes = await File(caminho).readAsBytes();
      final zip = ZipDecoder().decodeBytes(bytes);
      final raiz = await pastaProjetos();
      final id = DateTime.now().millisecondsSinceEpoch.toString();
      final dir = Directory('${raiz.path}/$id');
      await dir.create(recursive: true);
      var temMusica = false;
      for (final f in zip.files) {
        if (!f.isFile) continue;
        final nome = f.name.split('/').last;
        if (nome.startsWith('musica.')) temMusica = true;
        await File('${dir.path}/$nome')
            .writeAsBytes(f.content as List<int>);
      }
      if (!temMusica) {
        await dir.delete(recursive: true);
        throw Exception('o arquivo não tem a música dentro');
      }
      // meta ganha o novo id
      final metaFile = File('${dir.path}/meta.json');
      var nome = 'Projeto importado';
      var artista = '';
      if (await metaFile.exists()) {
        final meta = jsonDecode(await metaFile.readAsString())
            as Map<String, dynamic>;
        nome = meta['nome'] as String? ?? nome;
        artista = meta['artista'] as String? ?? '';
        meta['id'] = id;
        await metaFile.writeAsString(jsonEncode(meta));
      }
      await carregarBiblioteca();
      await abrirProjeto(Projeto(id, nome, artista, DateTime.now(), dir));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Não consegui abrir esse projeto: $e')));
      }
    }
  }

  Future<void> exportarProjeto(Projeto p) async {
    final zip = Archive();
    await for (final e in p.dir.list()) {
      if (e is File && !e.path.split('/').last.startsWith('envio.')) {
        final bytes = await e.readAsBytes();
        zip.addFile(ArchiveFile(
            e.path.split('/').last, bytes.length, bytes));
      }
    }
    final docs = await getApplicationDocumentsDirectory();
    final nomeLimpo = p.nome.replaceAll(RegExp(r"[^\w ]"), "").trim();
    final destino = File(
        '${docs.path}/${nomeLimpo.isEmpty ? 'projeto' : nomeLimpo}.ouvirmp3');
    await destino.writeAsBytes(ZipEncoder().encode(zip));
    await SharePlus.instance.share(ShareParams(files: [XFile(destino.path)]));
  }

  Future<void> apagarProjeto(Projeto p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Apagar projeto?'),
        content: Text('“${p.nome}” e as trilhas serão apagadas do aparelho.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Apagar')),
        ],
      ),
    );
    if (ok != true) return;
    await p.dir.delete(recursive: true);
    await carregarBiblioteca();
  }

  Future<void> renomearProjeto(Projeto p) async {
    final ctrl = TextEditingController(text: p.nome);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Renomear projeto'),
        content: TextField(controller: ctrl, autofocus: true),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Salvar')),
        ],
      ),
    );
    if (ok != true || ctrl.text.trim().isEmpty) return;
    p.nome = ctrl.text.trim();
    final metaFile = File('${p.dir.path}/meta.json');
    if (await metaFile.exists()) {
      final meta =
          jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
      meta['nome'] = p.nome;
      await metaFile.writeAsString(jsonEncode(meta));
    }
    setState(() {});
  }


  Future<void> alternarFixado(Projeto p) async {
    p.fixado = !p.fixado;
    final metaFile = File('${p.dir.path}/meta.json');
    if (await metaFile.exists()) {
      try {
        final meta =
            jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
        meta['fixado'] = p.fixado;
        await metaFile.writeAsString(jsonEncode(meta));
      } catch (_) {}
    }
    await carregarBiblioteca();
  }

  // "Ver como fica" (item 10): demonstração já separada, gerada no
  // aparelho sem gastar nuvem. Se já existe, abre a mesma.
  Future<void> abrirDemo() async {
    for (final p in projetos) {
      if (p.id == 'demo') {
        await abrirProjeto(p);
        return;
      }
    }
    final raiz = await pastaProjetos();
    final dir = Directory('${raiz.path}/demo');
    await dir.create(recursive: true);
    await File('${dir.path}/musica.wav')
        .writeAsBytes(gerarWavDemo('original'));
    await File('${dir.path}/voz.wav').writeAsBytes(gerarWavDemo('voz'));
    await File('${dir.path}/cordas.wav')
        .writeAsBytes(gerarWavDemo('cordas'));
    await File('${dir.path}/resto.wav')
        .writeAsBytes(gerarWavDemo('resto'));
    final p = Projeto(
        'demo', 'Demonstração — ver como fica', '', DateTime.now(), dir);
    p.separado = true;
    // meta pronta: abre já separado, com cifra e letra, sem nuvem
    analysis = Analysis(demoDuracao, demoBpm, batidasDemo(),
        segmentosDemo(), 'Lá menor', 'Am');
    letra = [
      for (final l in demoLetra) LinhaLetra(l.$1, l.$2, l.$3)
    ];
    modoSeparacao = 'voz-cordas';
    transpose = 0;
    position = Duration.zero;
    cifraSimples = false;
    motorCifra = 'local';
    segmentosLocais = segmentosDemo();
    projeto = p;
    await salvarMeta();
    projeto = null;
    analysis = null;
    letra = [];
    await carregarBiblioteca();
    await abrirProjeto(p);
  }

  Future<void> abrirProjeto(Projeto p, {bool novo = false}) async {
    _querTocar = false;
    _pausarTocando();
    _ultimaSelecao = '';
    _cliquePronto = false;
    _cliqueChave = '';
    _originalPronto = false;
    p.ultimoUso = DateTime.now();
    setState(() {
      presetAtivo = 'tudo';
      ouvirOriginal = false;
      modoConferir = false;
      playing = false;
      projeto = p;
      analysis = null;
      letra = [];
      motorCifra = 'local';
      segmentosLocais = [];
      conferencia = {};
      refazendoCifra = false;
      autoScrollCifra = true;
      autoScrollCompassos = true;
      _arrastandoCifra = false;
      _arrastandoCompassos = false;
      _ultimoAlvoCifra = -9999;
      _ultimoAlvoCompasso = -9999;
      _chavesCifraLetra.clear();
      _chavesCifraAcordes.clear();
      _chavesCompassos.clear();
      transpose = 0;
      studySpeed = 1;
      loopA = loopB = null;
      tab = 0;
      position = Duration.zero;
      for (var i = 0; i < stemFiles.length; i++) {
        stemPronta[i] = false;
        muted[i] = false;
        solo[i] = false;
        volumes[i] = 0.8;
      }
    });
    // descobre a extensao guardada (mp3, m4a, wav...)
    arquivoMusica = 'musica.mp3';
    await for (final e in p.dir.list()) {
      final nome = e.path.split('/').last;
      if (nome.startsWith('musica.')) arquivoMusica = nome;
    }
    try {
      await originalPlayer.setFilePath('${p.dir.path}/$arquivoMusica');
      _originalPronto = true;
      duration = originalPlayer.duration ?? Duration.zero;
    } catch (_) {
      if (mounted) {
        setState(() => etapa =
            'Não consegui abrir o áudio deste projeto. O arquivo pode '
            'estar corrompido.');
      }
    }
    // restaura meta salva
    final metaFile = File('${p.dir.path}/meta.json');
    if (await metaFile.exists()) {
      try {
        final meta = jsonDecode(await metaFile.readAsString())
            as Map<String, dynamic>;
        transpose = meta['transpose'] as int? ?? 0;
        cifraSimples = meta['cifraSimples'] as bool? ?? false;
        cifraFonte =
            (meta['cifraFonte'] as num?)?.toDouble().clamp(0.85, 1.4) ??
                1.0;
        modoSeparacao = meta['modoSeparacao'] as String? ?? 'voz-cordas';
        final instSalvos =
            (meta['instrumentos'] as List?)?.cast<String>();
        if (instSalvos != null && instSalvos.isNotEmpty) {
          instrumentosEscolhidos =
              instSalvos.where(stemFiles.contains).toList();
        }
        hifi = meta['hifi'] as bool? ?? hifi;
        position = Duration(milliseconds: meta['posicao'] as int? ?? 0);
        final vols = (meta['volumes'] as List?)?.cast<num>();
        if (vols != null) {
          for (var i = 0; i < min(stemFiles.length, vols.length); i++) {
            volumes[i] = vols[i].toDouble();
          }
        }
        letra = [
          for (final l in (meta['letra'] as List? ?? []))
            LinhaLetra((l['inicio'] as num).toDouble(),
                (l['fim'] as num).toDouble(), l['texto'] as String)
        ];
        // conferencia salva (chave texto -> índice); projeto antigo
        // sem o campo abre sem ✓/⚠, sem quebrar
        final confSalva = meta['conferencia'] as Map<String, dynamic>?;
        if (confSalva != null) {
          conferencia = {
            for (final e in confSalva.entries)
              if (int.tryParse(e.key) != null && e.value is Map)
                int.parse(e.key):
                    (e.value as Map).cast<String, dynamic>(),
          };
        }
        final a = meta['analise'] as Map<String, dynamic>?;
        metaAnaliseVersao = (a?['versao'] as int?) ?? 3;
        if (a != null && (a['versao'] as int? ?? 1) >= 2) {
          analysis = Analysis(
            (a['duration'] as num).toDouble(),
            (a['bpm'] as num).toDouble(),
            (a['beats'] as List).cast<num>().map((e) => e.toDouble()).toList(),
            [for (final s in (a['segments'] as List)) _segDeJson(s as Map)],
            a['keyName'] as String,
            a['keyShort'] as String,
            downbeat: (a['downbeat'] as num?)?.toInt() ?? 0,
          );
          // projeto antigo não tem motor/segmentosLocais: a cifra
          // dele é a do aparelho, e ela mesma serve de local
          motorCifra = a['motor'] == 'btc' ? 'btc' : 'local';
          segmentosLocais = [
            for (final s in (a['segmentosLocais'] as List? ?? []))
              _segDeJson(s as Map),
          ];
          if (motorCifra == 'local' && segmentosLocais.isEmpty) {
            segmentosLocais = List.of(analysis!.segments);
          }
          metroBpm = analysis!.bpm.roundToDouble();
        }
      } catch (_) {}
    }
    for (var i = 0; i < stemFiles.length; i++) {
      // mp3 da nuvem; wav na demonstração gerada no aparelho
      var f = File('${p.dir.path}/${stemFiles[i]}.mp3');
      if (!await f.exists()) {
        f = File('${p.dir.path}/${stemFiles[i]}.wav');
      }
      if (await f.exists()) {
        try {
          await players[i].setFilePath(f.path);
          stemPronta[i] = true;
        } catch (_) {
          // trilha corrompida: fica como nao pronta, da pra reseparar
        }
      }
    }
    for (var i = 0; i < 8; i++) {
      var f = File('${p.dir.path}/${extraFiles[i]}.mp3');
      if (!await f.exists()) {
        f = File('${p.dir.path}/${extraFiles[i]}.wav');
      }
      extraPronta[i] = await f.exists();
      extraVolumes[i] = 0;
      extraMuted[i] = false;
      if (extraPronta[i]) await extraPlayers[i].setFilePath(f.path);
    }
    if (duration == Duration.zero && temTrilhas) {
      duration =
          players[stemPronta.indexOf(true)].duration ?? Duration.zero;
    }
    setState(() {});
    applyVolumes();
    applyAudio();
    if (position > Duration.zero) await seekAll(position);
    if (analysis == null) {
      await analisar();
    } else if ((metaAnaliseVersao) < 3) {
      // grade de batidas antiga: reanalisa so o andamento, mantendo
      // a cifra exibida (BTC ou local) intacta
      final segmentos = analysis!.segments;
      final motor = motorCifra;
      await analisar();
      if (analysis != null) {
        analysis!.segments = segmentos;
        motorCifra = motor;
        await salvarMeta();
      }
    }
    if (metroOn && analysis != null) _ligarMetro();
    if (novo) {
      await salvarMeta();
      // antes de separar, pergunta o que tem na musica (basica ou
      // personalizada), ja preenchido com a ultima escolha
      escolherESeparar();
    }
  }

  Future<void> fecharProjeto() async {
    _querTocar = false;
    _pausarTocando();
    await salvarMeta();
    setState(() {
      projeto = null;
      playing = false;
    });
    await carregarBiblioteca();
  }

  // ---------- analise local (tom, BPM, acordes) ----------

  Future<void> analisar() async {
    final p = projeto;
    if (p == null) return;
    setState(() => etapa = 'Analisando tom, andamento e acordes…');
    try {
      final decoded = await channel.invokeMapMethod<String, dynamic>(
        'decode',
        {
          'path': '${p.dir.path}/$arquivoMusica',
          'maxSeconds': 600,
          'targetRate': 22050,
          'mono': true,
        },
      );
      final bytes = await File(decoded!['path'] as String).readAsBytes();
      final frames = min(decoded['frames'] as int, bytes.length ~/ 4);
      final mono =
          Float32List.view(bytes.buffer, bytes.offsetInBytes, frames);
      final result = await compute(_analyzeEntry, mono);
      setState(() {
        analysis = result;
        motorCifra = 'local';
        segmentosLocais = List.of(result.segments);
        conferencia = {};
        metroBpm = result.bpm.roundToDouble();
        etapa = '';
      });
      await salvarMeta();
      if (metroOn) _ligarMetro();
    } catch (e) {
      setState(() => etapa = 'Não consegui analisar os acordes.');
    }
  }

  // ---------- separacao na nuvem (progressiva) ----------

  Future<dynamic> nuvemGet(String caminho) async {
    final cliente = HttpClient();
    final req = await cliente
        .getUrl(Uri.parse('$nuvemUrl$caminho'))
        .timeout(const Duration(seconds: 30));
    req.headers.set('x-senha', nuvemSenha);
    final resp = await req.close().timeout(const Duration(seconds: 60));
    final bytes = await resp.fold<BytesBuilder>(
        BytesBuilder(), (b, parte) => b..add(parte));
    cliente.close();
    if (resp.statusCode != 200) {
      throw Exception('nuvem respondeu ${resp.statusCode}');
    }
    return bytes.toBytes();
  }

  Future<void> escolherESeparar() async {
    if (projeto == null || separando) return;
    var escolhidos = List<String>.of(instrumentosEscolhidos);
    var hifiLocal = hifi;
    String? basicaAtiva;
    for (final e in separacaoBasica.entries) {
      if (e.value.length == escolhidos.length &&
          e.value.every(escolhidos.contains)) {
        basicaAtiva = e.key;
        break;
      }
    }
    final confirmar = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: superficie,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (context, setFolha) {
          Widget cartaoBasica(String rotulo, List<String> inst) {
            final ativo = basicaAtiva == rotulo;
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Material(
                color: ativo ? Colors.white : fundo,
                borderRadius: BorderRadius.circular(16),
                child: ListTile(
                  minTileHeight: 64,
                  leading: Icon(Icons.call_split,
                      color: ativo ? Colors.black : destaque),
                  title: Text(rotulo,
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: ativo ? Colors.black : Colors.white)),
                  subtitle: Text('${inst.length} faixas',
                      style: TextStyle(
                          color: ativo
                              ? Colors.black54
                              : Colors.grey.shade400)),
                  trailing: ativo
                      ? const Icon(Icons.check_circle,
                          color: Colors.black54)
                      : null,
                  onTap: () => setFolha(() {
                    basicaAtiva = rotulo;
                    escolhidos = List<String>.of(inst);
                  }),
                ),
              ),
            );
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('O que tem nessa música?',
                        style: TextStyle(
                            fontSize: 20, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text(
                        'Escolha o que separar. A gente lembra sua '
                        'escolha pras próximas músicas.',
                        style: TextStyle(color: Colors.grey.shade400)),
                    const SizedBox(height: 16),
                    const Text('Separação básica',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 10),
                    for (final e in separacaoBasica.entries)
                      cartaoBasica(e.key, e.value),
                    const SizedBox(height: 8),
                    const Text('Separação personalizada',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text(
                        'Ligue só os instrumentos que você quer '
                        'receber. Violão e viola vêm juntos em '
                        'Cordas: a tecnologia atual não separa os dois.',
                        style: TextStyle(color: Colors.grey.shade400)),
                    const SizedBox(height: 10),
                    for (final e in instrumentosPersonalizados.entries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Material(
                          color: fundo,
                          borderRadius: BorderRadius.circular(16),
                          child: SwitchListTile(
                            minTileHeight: 60,
                            secondary: Icon(
                                stemIcons[stemFiles.indexOf(e.key)],
                                color: destaque),
                            title: Text(e.value),
                            value: escolhidos.contains(e.key),
                            activeThumbColor: destaque,
                            onChanged: (ligado) => setFolha(() {
                              basicaAtiva = null;
                              if (ligado) {
                                if (!escolhidos.contains(e.key)) {
                                  escolhidos.add(e.key);
                                }
                              } else {
                                escolhidos.remove(e.key);
                              }
                            }),
                          ),
                        ),
                      ),
                    const SizedBox(height: 6),
                    Material(
                      color: fundo,
                      borderRadius: BorderRadius.circular(16),
                      child: SwitchListTile(
                        minTileHeight: 64,
                        secondary:
                            const Icon(Icons.bolt, color: destaque),
                        title: const Text('HI-FI',
                            style:
                                TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: const Text(
                            'Qualidade maior (320 kbps); o download '
                            'das trilhas fica maior'),
                        value: hifiLocal,
                        activeThumbColor: destaque,
                        onChanged: (v) =>
                            setFolha(() => hifiLocal = v),
                      ),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: destaque,
                          foregroundColor: Colors.black,
                          minimumSize: const Size(48, 56),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                        onPressed: escolhidos.isEmpty
                            ? null
                            : () => Navigator.pop(context, true),
                        child: Text(
                            escolhidos.isEmpty
                                ? 'Escolha pelo menos um instrumento'
                                : 'Separar',
                            style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    if (confirmar != true || escolhidos.isEmpty) return;
    // ordem canonica das trilhas
    escolhidos.sort((a, b) =>
        stemFiles.indexOf(a).compareTo(stemFiles.indexOf(b)));
    setState(() {
      instrumentosEscolhidos = escolhidos;
      hifi = hifiLocal;
      modoLembrado = modoSeparacao;
    });
    await _salvarPreferencias();
    await salvarMeta();
    separarNuvem();
  }

  // Cópia leve pra enviar à nuvem: WAV de 3 min tem ~32 MB; AAC 192k
  // tem ~4 MB. Converter só a cópia do envio acelera muito no
  // 4G/Wi-Fi fraco. Sem conversor, vai o original mesmo.
  Future<(String, String)> _prepararEnvio(Projeto p) async {
    var caminhoEnvio = '${p.dir.path}/$arquivoMusica';
    var nomeEnvio = arquivoMusica;
    final tamanhoOriginal = await File(caminhoEnvio).length();
    if (!arquivoMusica.endsWith('.mp3') ||
        tamanhoOriginal > 10 * 1024 * 1024) {
      try {
        setState(() => etapa = 'Preparando a música pra enviar…');
        await channel.invokeMethod('converterM4a', {
          'entrada': caminhoEnvio,
          'saida': '${p.dir.path}/envio.m4a',
        });
        caminhoEnvio = '${p.dir.path}/envio.m4a';
        nomeEnvio = 'envio.m4a';
      } catch (_) {
        // sem conversor, envia o original mesmo
      }
    }
    return (caminhoEnvio, nomeEnvio);
  }

  Future<void> separarNuvem() async {
    final p = projeto;
    if (p == null || separando) return;
    final esperadas = List<String>.of(instrumentosEscolhidos);
    setState(() {
      separando = true;
      progresso = 0;
      etapa = 'Separando ${esperadas.length} faixa(s)${hifi ? ' em HI-FI' : ''}…';
    });
    // mixer mostra so o pedido: trilha antiga fora da escolha sai
    for (var i = 0; i < stemFiles.length; i++) {
      if (!esperadas.contains(stemFiles[i]) && stemPronta[i]) {
        stemPronta[i] = false;
        await players[i].pause();
        final f = File('${p.dir.path}/${stemFiles[i]}.mp3');
        if (await f.exists()) await f.delete();
      }
    }
    await WakelockPlus.enable();
    await channel.invokeMethod('bgStart', {'nome': p.nome, 'motor': 'nuvem'});
    final relogio = Stopwatch()..start();
    var trilhasProntas = false;
    try {
      final (caminhoEnvio, nomeEnvio) = await _prepararEnvio(p);
      final dados = await File(caminhoEnvio).readAsBytes();
      const fronteira = '----ouvirmp3fronteira';
      final corpo = BytesBuilder()
        ..add(('--$fronteira\r\n'
                'Content-Disposition: form-data; name="modo"\r\n\r\n'
                '$modoSeparacao\r\n'
                '--$fronteira\r\n'
                'Content-Disposition: form-data; '
                'name="instrumentos"\r\n\r\n'
                '${esperadas.join(',')}\r\n'
                '--$fronteira\r\n'
                'Content-Disposition: form-data; name="hifi"\r\n\r\n'
                '${hifi ? '1' : '0'}\r\n'
                '--$fronteira\r\n'
                'Content-Disposition: form-data; name="arquivo"; '
                'filename="$nomeEnvio"\r\n'
                'Content-Type: audio/mpeg\r\n\r\n')
            .codeUnits)
        ..add(dados)
        ..add('\r\n--$fronteira--\r\n'.codeUnits);
      final cliente = HttpClient();
      final req =
          await cliente.postUrl(Uri.parse('$nuvemUrl/trabalho'));
      req.headers.set('x-senha', nuvemSenha);
      req.headers.set(
          'content-type', 'multipart/form-data; boundary=$fronteira');
      final total = corpo.length;
      req.contentLength = total;
      final bytesCorpo = corpo.toBytes();
      const pedaco = 262144;
      for (var i = 0; i < bytesCorpo.length; i += pedaco) {
        final fim = min(i + pedaco, bytesCorpo.length);
        req.add(bytesCorpo.sublist(i, fim));
        final pct = fim / total;
        setState(() {
          progresso = pct * 0.2;
          etapa = 'Enviando a música… ${(pct * 100).round()}%';
        });
      }
      final resp = await req.close();
      final respBytes = await resp.fold<BytesBuilder>(
          BytesBuilder(), (b, parte) => b..add(parte));
      cliente.close();
      if (resp.statusCode != 200) {
        throw Exception('envio recusado (${resp.statusCode})');
      }
      final jobId =
          (jsonDecode(utf8.decode(respBytes.toBytes())) as Map)['id'];
      final baixadas = <String>{};
      // cifra do motor novo chega em paralelo, sem segurar trilhas,
      // play nem letra: baixa fora do Future.wait das trilhas
      var cifraVista = false;
      var cifraAplicada = false;
      String? cifraErro;
      Future<void>? cifraPendente;
      while (true) {
        await Future.delayed(const Duration(seconds: 2));
        final statusBytes = await nuvemGet('/trabalho/$jobId');
        final status =
            jsonDecode(utf8.decode(statusBytes as List<int>)) as Map;
        final fase = status['fase'] as String;
        final prontos = (status['prontos'] as List).cast<String>();
        if (status['cifra_erro'] != null) {
          cifraErro = '${status['cifra_erro']}';
        }
        if (prontos.contains('cifra') && !cifraVista) {
          cifraVista = true;
          cifraPendente = _baixarEAplicarCifra('$jobId', p.id).then((ok) {
            cifraAplicada = ok;
            if (!ok) cifraErro ??= 'não consegui aplicar a cifra nova';
          });
        }
        // baixa as trilhas novas em paralelo, assim que ficam prontas
        final novas = prontos
            .where((n) => n != 'cifra' && !baixadas.contains(n))
            .toList();
        await Future.wait([
          for (final nome in novas)
            () async {
              if (nome == 'letra') {
                final lb = await nuvemGet('/arquivo/$jobId/letra.json');
                final lista =
                    jsonDecode(utf8.decode(lb as List<int>)) as List;
                if (mounted) {
                  setState(() {
                    _chavesCifraLetra.clear();
                    _ultimoAlvoCifra = -9999;
                    letra = [
                      for (final l in lista)
                        LinhaLetra((l['inicio'] as num).toDouble(),
                            (l['fim'] as num).toDouble(),
                            l['texto'] as String)
                    ];
                  });
                }
              } else if (stemFiles.contains(nome)) {
                final tb = await nuvemGet('/arquivo/$jobId/$nome.mp3');
                final caminho = '${p.dir.path}/$nome.mp3';
                await File(caminho).writeAsBytes(tb as List<int>);
                final i = stemFiles.indexOf(nome);
                await players[i].setFilePath(caminho);
                if (mounted) setState(() => stemPronta[i] = true);
              }
              baixadas.add(nome);
            }(),
        ]);
        if (novas.isNotEmpty) {
          applyVolumes();
          applyAudio();
        }
        final seg = relogio.elapsed.inSeconds;
        final trilhasBaixadas =
            esperadas.where(baixadas.contains).length;
        if (!trilhasProntas && trilhasBaixadas >= esperadas.length) {
          // Nao espera a letra pra liberar: ela chega em segundo plano.
          trilhasProntas = true;
          p.separado = true;
          await salvarMeta();
          if (mounted) {
            setState(() {
              separando = false;
              progresso = 1;
              etapa = 'Pronto! Aperte o play. '
                  'A letra chega em seguida.';
            });
          }
        } else if (!trilhasProntas && mounted) {
          setState(() {
            progresso = 0.2 + 0.8 * (trilhasBaixadas / esperadas.length);
            // etapas em linguagem simples + play liberado na 1ª
            // trilha (item 11); o original toca até ela chegar
            final jaPodeOuvir = trilhasBaixadas >= 1
                ? ' Já pode apertar o play — o resto chega em seguida.'
                : '';
            etapa = switch (fase) {
              'na fila' =>
                'Ligando a nuvem… a primeira do dia demora um '
                    'pouquinho mais (${seg}s).',
              'separando' =>
                'Separando a voz e os instrumentos… ${seg}s.'
                    '$jaPodeOuvir',
              'letra' => 'Ouvindo a letra… ${seg}s.$jaPodeOuvir',
              'pronto' => '',
              _ => etapa,
            };
          });
        }
        if (fase == 'pronto') break;
        if (fase == 'erro') {
          throw Exception(status['erro'] ?? 'erro na nuvem');
        }
        if (relogio.elapsed.inMinutes > 10) {
          throw Exception('demorou demais');
        }
      }
      // trilhas e letra já liberaram o play; aqui só esperamos a
      // cifra (arquivo pequeno) pra dizer honestamente qual motor
      // gerou a cifra exibida. Se demorar, ela aplica quando chegar.
      if (cifraPendente != null) {
        try {
          await cifraPendente.timeout(const Duration(seconds: 15));
        } catch (_) {}
      }
      p.separado = true;
      await salvarMeta();
      if (mounted && projeto?.id == p.id) {
        setState(() {
          progresso = 1;
          etapa = cifraAplicada
              ? 'Pronto! Aperte o play.'
              : 'Pronto! Aperte o play. A cifra ficou a do aparelho '
                  'desta vez — dá pra refazer em “Mais opções da '
                  'cifra”, na aba Cifra.';
        });
      }
    } catch (e) {
      if (mounted && !trilhasProntas) {
        setState(() => etapa =
            'Não consegui separar agora. Confira a internet e tente de novo.');
      }
    } finally {
      await WakelockPlus.disable();
      await channel.invokeMethod('bgStop');
      if (mounted) setState(() => separando = false);
    }
  }

  Future<void> _baixarExtras(String jobId, List<String> nomes) async {
    final p = projeto!;
    final baixadas = <String>{};
    final relogio = Stopwatch()..start();
    while (true) {
      if (relogio.elapsed.inMinutes > 10) {
        throw Exception('demorou demais');
      }
      await Future.delayed(const Duration(seconds: 3));
      final statusBytes = await nuvemGet('/trabalho/$jobId');
      final status =
          jsonDecode(utf8.decode(statusBytes as List<int>)) as Map;
      final prontos = (status['prontos'] as List).cast<String>();
      for (final nome in prontos) {
        if (baixadas.contains(nome) || !nomes.contains(nome)) continue;
        final tb = await nuvemGet('/arquivo/$jobId/$nome.mp3');
        final caminho = '${p.dir.path}/$nome.mp3';
        await File(caminho).writeAsBytes(tb as List<int>);
        final i = extraFiles.indexOf(nome);
        await extraPlayers[i].setFilePath(caminho);
        setState(() {
          extraPronta[i] = true;
          extraVolumes[i] = 0.5;
        });
        applyVolumes();
        applyAudio();
        baixadas.add(nome);
      }
      setState(() {
        progresso = baixadas.length / nomes.length;
        etapa = 'Gerando… ${baixadas.length} de ${nomes.length} '
            '(${(progresso * 100).round()}%)';
      });
      if (status['fase'] == 'pronto') break;
      if (status['fase'] == 'erro') {
        throw Exception(status['erro'] ?? 'erro');
      }
    }
  }

  Future<void> adicionarInstrumentos() async {
    final p = projeto;
    final a = analysis;
    if (p == null || a == null || gerando) return;
    setState(() {
      gerando = true;
      progresso = 0;
      etapa = 'Gerando instrumentos seguindo a cifra…';
    });
    try {
      final cliente = HttpClient();
      final req =
          await cliente.postUrl(Uri.parse('$nuvemUrl/acompanhamento'));
      req.headers.set('x-senha', nuvemSenha);
      req.headers.set('content-type', 'application/json');
      req.add(utf8.encode(jsonEncode({
        'duracao': a.duration,
        'batidas': a.beats,
        'acordes': [
          for (final seg in a.segments)
            {
              'inicio': seg.start,
              'fim': seg.end,
              'raiz': (seg.root + transpose) % 12,
              'sufixo': seg.suffix,
            }
        ],
      })));
      final resp = await req.close();
      final bytes = await resp.fold<BytesBuilder>(
          BytesBuilder(), (b, parte) => b..add(parte));
      cliente.close();
      final jobId =
          (jsonDecode(utf8.decode(bytes.toBytes())) as Map)['id'];
      await _baixarExtras(
          jobId, ['pad', 'piano-gerado', 'baixo-gerado', 'bateria-gerada']);
      setState(() => etapa = 'Instrumentos adicionados! Mexa nos volumes.');
    } catch (e) {
      setState(() => etapa = 'Não consegui gerar os instrumentos agora.');
    } finally {
      setState(() => gerando = false);
    }
  }

  Future<void> adicionarVozes() async {
    final p = projeto;
    if (p == null || gerando || !stemPronta[0]) return;
    setState(() {
      gerando = true;
      progresso = 0;
      etapa = 'Gerando vozes de harmonia…';
    });
    try {
      final dados = await File('${p.dir.path}/voz.mp3').readAsBytes();
      const fronteira = '----ouvirmp3vozes';
      final corpo = BytesBuilder()
        ..add(('--$fronteira\r\n'
                'Content-Disposition: form-data; name="arquivo"; '
                'filename="voz.mp3"\r\n\r\n')
            .codeUnits)
        ..add(dados)
        ..add('\r\n--$fronteira--\r\n'.codeUnits);
      final cliente = HttpClient();
      final req = await cliente.postUrl(Uri.parse('$nuvemUrl/vozes'));
      req.headers.set('x-senha', nuvemSenha);
      req.headers.set(
          'content-type', 'multipart/form-data; boundary=$fronteira');
      req.add(corpo.toBytes());
      final resp = await req.close();
      final bytes = await resp.fold<BytesBuilder>(
          BytesBuilder(), (b, parte) => b..add(parte));
      cliente.close();
      final jobId =
          (jsonDecode(utf8.decode(bytes.toBytes())) as Map)['id'];
      await _baixarExtras(jobId,
          ['segunda-voz', 'terca-voz', 'voz-grave', 'voz-aguda']);
      setState(() => etapa =
          'Vozes prontas! Suba o volume da 2ª/3ª voz ou troque o registro.');
    } catch (e) {
      setState(() => etapa = 'Não consegui gerar as vozes agora.');
    } finally {
      setState(() => gerando = false);
    }
  }


  // ---------- cifra do motor novo (BTC na nuvem) ----------

  // Aplica o cifra.json baixado: encaixa nas batidas do aparelho,
  // guarda a cifra local pra dupla conferência e já confere
  // (✓/⚠) na hora, sem outra ida à nuvem. Devolve false sem mexer
  // em nada se não houver análise ou acorde reconhecível.
  bool _aplicarCifraBtc(Map<String, dynamic> json, String projetoId) {
    final a = analysis;
    if (a == null || projeto?.id != projetoId) return false;
    final novos =
        segmentosBtcDeJson(json, duracao: a.duration, beats: a.beats);
    if (novos.isEmpty) return false;
    setState(() {
      if (motorCifra == 'local') {
        // primeira cifra do motor novo: a exibida até aqui é a do
        // aparelho e fica guardada pra conferir
        segmentosLocais = List.of(a.segments);
      }
      analysis =
          Analysis(a.duration, a.bpm, a.beats, novos, a.keyName, a.keyShort);
      motorCifra = 'btc';
      conferencia = conferirSegmentos(novos, segmentosLocais);
      _chavesCifraAcordes.clear();
      _ultimoAlvoCifra = -9999;
    });
    salvarMeta();
    return true;
  }

  Future<bool> _baixarEAplicarCifra(String jobId, String projetoId) async {
    try {
      final cb = await nuvemGet('/arquivo/$jobId/cifra.json');
      final json =
          jsonDecode(utf8.decode(cb as List<int>)) as Map<String, dynamic>;
      return _aplicarCifraBtc(json, projetoId);
    } catch (_) {
      return false;
    }
  }

  // Só a cifra, sem reseparar: pra projeto antigo já separado (ou
  // quando o motor novo falhou na separação). Envia a mesma cópia
  // leve da separação e faz polling até a cifra ficar pronta.
  Future<void> refazerCifra() async {
    final p = projeto;
    if (p == null || analysis == null || refazendoCifra || separando) {
      return;
    }
    setState(() {
      refazendoCifra = true;
      etapa = 'Refazendo a cifra…';
    });
    await WakelockPlus.enable();
    final relogio = Stopwatch()..start();
    try {
      final (caminhoEnvio, nomeEnvio) = await _prepararEnvio(p);
      final dados = await File(caminhoEnvio).readAsBytes();
      const fronteira = '----ouvirmp3cifra';
      final corpo = BytesBuilder()
        ..add(('--$fronteira\r\n'
                'Content-Disposition: form-data; name="arquivo"; '
                'filename="$nomeEnvio"\r\n'
                'Content-Type: audio/mpeg\r\n\r\n')
            .codeUnits)
        ..add(dados)
        ..add('\r\n--$fronteira--\r\n'.codeUnits);
      final cliente = HttpClient();
      final req = await cliente
          .postUrl(Uri.parse('$nuvemUrl/cifra'))
          .timeout(const Duration(seconds: 30));
      req.headers.set('x-senha', nuvemSenha);
      req.headers.set(
          'content-type', 'multipart/form-data; boundary=$fronteira');
      final bytesCorpo = corpo.toBytes();
      req.contentLength = bytesCorpo.length;
      const pedaco = 262144;
      for (var i = 0; i < bytesCorpo.length; i += pedaco) {
        final fim = min(i + pedaco, bytesCorpo.length);
        req.add(bytesCorpo.sublist(i, fim));
        if (mounted && projeto?.id == p.id) {
          setState(() => etapa =
              'Enviando a música… '
              '${(fim / bytesCorpo.length * 100).round()}%');
        }
      }
      final resp = await req.close().timeout(const Duration(minutes: 2));
      final respBytes = await resp.fold<BytesBuilder>(
          BytesBuilder(), (b, parte) => b..add(parte));
      cliente.close();
      if (resp.statusCode != 200) {
        throw Exception('envio recusado (${resp.statusCode})');
      }
      final jobId =
          (jsonDecode(utf8.decode(respBytes.toBytes())) as Map)['id'];
      var aplicada = false;
      while (true) {
        if (relogio.elapsed.inMinutes >= 6) {
          throw Exception('demorou demais');
        }
        await Future.delayed(const Duration(seconds: 2));
        final statusBytes = await nuvemGet('/trabalho/$jobId');
        final status =
            jsonDecode(utf8.decode(statusBytes as List<int>)) as Map;
        final prontos =
            ((status['prontos'] as List?) ?? []).cast<String>();
        if (prontos.contains('cifra')) {
          aplicada = await _baixarEAplicarCifra('$jobId', p.id);
          break;
        }
        if (status['fase'] == 'erro' || status['cifra_erro'] != null) {
          throw Exception(status['cifra_erro'] ?? status['erro'] ?? 'erro');
        }
        if (status['fase'] == 'pronto') {
          throw Exception('terminou sem cifra');
        }
        if (mounted && projeto?.id == p.id) {
          setState(() => etapa =
              'Ouvindo a música pra refazer a cifra… '
              '${relogio.elapsed.inSeconds}s');
        }
      }
      if (!aplicada) throw Exception('cifra vazia');
      if (mounted && projeto?.id == p.id) {
        final concordam =
            conferencia.values.where((c) => c['concorda'] == true).length;
        setState(() => etapa = conferencia.isEmpty
            ? 'Cifra refeita!'
            : 'Cifra refeita! A segunda análise confirma $concordam '
                'de ${conferencia.length} acordes (✓/⚠ no modo '
                'conferir).');
      }
    } catch (e) {
      if (mounted && projeto?.id == p.id) {
        setState(() => etapa =
            'Não consegui refazer a cifra agora (${relogio.elapsed.inSeconds}s). '
            'A cifra atual ficou como estava — confira a internet e '
            'tente de novo.');
      }
    } finally {
      await WakelockPlus.disable();
      if (mounted) setState(() => refazendoCifra = false);
    }
  }

  Future<void> conferirCifra() async {
    final p = projeto;
    final a = analysis;
    if (p == null || a == null || conferindo) return;
    // cifra exibida já é a do motor novo e a do aparelho está
    // guardada: conferir é local e instantâneo, sem nuvem
    if (motorCifra == 'btc' && segmentosLocais.isNotEmpty) {
      setState(() {
        conferencia = conferirSegmentos(a.segments, segmentosLocais);
        final concordam =
            conferencia.values.where((c) => c['concorda'] == true).length;
        etapa = 'Conferência: a segunda análise confirma '
            '$concordam de ${conferencia.length} acordes.';
      });
      await salvarMeta();
      return;
    }
    setState(() {
      conferindo = true;
      etapa = 'Conferindo a cifra com uma segunda análise…';
    });
    try {
      // harmonia = guitarra + piano + outros (sem voz, bateria e baixo)
      final partes = <List<int>>[];
      for (final nome in ['cordas', 'acompanhamento', 'guitarra', 'piano', 'outros']) {
        final f = File('${p.dir.path}/$nome.mp3');
        if (await f.exists()) partes.add(await f.readAsBytes());
      }
      if (partes.isEmpty) throw Exception('sem trilhas');
      // envia a primeira parte harmonica disponivel mais forte (guitarra)
      // e os acordes; a nuvem compara acorde a acorde
      const fronteira = '----ouvirmp3conf';
      final acordesJson = jsonEncode([
        for (final seg in a.segments)
          {
            'inicio': seg.start,
            'fim': seg.end,
            'raiz': seg.root,
            'sufixo': seg.suffix,
          }
      ]);
      final corpo = BytesBuilder()
        ..add(('--$fronteira\r\n'
                'Content-Disposition: form-data; name="arquivo"; '
                'filename="harmonia.mp3"\r\n\r\n')
            .codeUnits)
        ..add(partes.first)
        ..add(('\r\n--$fronteira\r\n'
                'Content-Disposition: form-data; name="acordes"\r\n\r\n'
                '$acordesJson\r\n--$fronteira--\r\n')
            .codeUnits);
      final cliente = HttpClient();
      final req = await cliente.postUrl(Uri.parse('$nuvemUrl/conferir'));
      req.headers.set('x-senha', nuvemSenha);
      req.headers.set(
          'content-type', 'multipart/form-data; boundary=$fronteira');
      req.add(corpo.toBytes());
      final resp = await req.close();
      final bytes = await resp.fold<BytesBuilder>(
          BytesBuilder(), (b, parte) => b..add(parte));
      cliente.close();
      final jobId =
          (jsonDecode(utf8.decode(bytes.toBytes())) as Map)['id'];
      final relogio = Stopwatch()..start();
      while (true) {
        if (relogio.elapsed.inMinutes > 10) {
          throw Exception('demorou demais');
        }
        await Future.delayed(const Duration(seconds: 3));
        final sb = await nuvemGet('/trabalho/$jobId');
        final status = jsonDecode(utf8.decode(sb as List<int>)) as Map;
        if (status['fase'] == 'pronto') break;
        if (status['fase'] == 'erro') throw Exception('erro');
      }
      final cb = await nuvemGet('/arquivo/$jobId/conferencia.json');
      final lista = jsonDecode(utf8.decode(cb as List<int>)) as List;
      var concordam = 0;
      setState(() {
        conferencia = {
          for (var i = 0; i < lista.length; i++)
            i: (lista[i] as Map).cast<String, dynamic>()
        };
        concordam =
            lista.where((e) => (e as Map)['concorda'] == true).length;
        etapa = 'Conferência: $concordam de ${lista.length} acordes '
            'confirmados pela segunda análise.';
      });
      await salvarMeta();
    } catch (e) {
      setState(() => etapa = 'Não consegui conferir a cifra agora.');
    } finally {
      setState(() => conferindo = false);
    }
  }

  // ---------- audio: só player audível e pronto toca ----------
  //
  // v0.20 ligava os até 19 players juntos (original + 9 trilhas +
  // 8 extras + clique), mutados ou não: cada ExoPlayer decodifica
  // mesmo com volume 0, e no POCO o som picotava — as trilhas da
  // nuvem estavam limpas. Agora quem manda é selecionarAudiveis
  // (logica.dart, com testes): inaudível pausa; ao voltar a ser
  // audível, entra com seek pra posição atual e play se estiver
  // tocando. Volume/pitch/velocidade só nos audíveis.

  SelecaoAudivel get _selecao => selecionarAudiveis(
        trilhasProntas: stemPronta,
        trilhasMutadas: muted,
        trilhasSolo: solo,
        trilhasVolumes: volumes,
        extrasProntos: extraPronta,
        extrasMutados: extraMuted,
        extrasVolumes: extraVolumes,
        originalPronto: _originalPronto,
        ouvirOriginal: ouvirOriginal,
        metronomoLigado: metroOn,
        cliquePronto: _cliquePronto,
      );

  double get _velocidade =>
      (studySpeed * metroBpm / bpmOriginal).clamp(0.25, 3.0);
  double get _pitch => pow(2, transpose / 12).toDouble();

  // Player que está tocando de verdade (fonte da posição).
  AudioPlayer? _playerReferencia() {
    final tocando = <AudioPlayer>[
      for (var i = 0; i < players.length; i++)
        if (_trilhaTocando[i]) players[i],
      for (var i = 0; i < extraPlayers.length; i++)
        if (_extraTocando[i]) extraPlayers[i],
      if (_originalTocando) originalPlayer,
      if (_cliqueTocando) clickPlayer,
    ];
    if (tocando.isEmpty) return null;
    // quem já está soando manda na posição; quem ainda está no
    // seek de entrada tem posição velha e não pode mandar
    for (final p in tocando) {
      if (p.playing) return p;
    }
    return tocando.first;
  }

  Duration get _posicaoAtual {
    final ref = _playerReferencia();
    return (ref != null && ref.playing) ? ref.position : position;
  }

  void _pausarTocando() {
    for (var i = 0; i < players.length; i++) {
      if (_trilhaTocando[i]) players[i].pause();
      _trilhaTocando[i] = false;
    }
    for (var i = 0; i < extraPlayers.length; i++) {
      if (_extraTocando[i]) extraPlayers[i].pause();
      _extraTocando[i] = false;
    }
    if (_originalTocando) originalPlayer.pause();
    if (_cliqueTocando) clickPlayer.pause();
    _originalTocando = false;
    _cliqueTocando = false;
  }

  // Aplica volumes e liga/desliga players conforme a seleção.
  // Mexer num slider sem mudar a seleção só ajusta volume de quem
  // já toca — nada de seek/play à toa no arrasto.
  void applyVolumes() {
    final sel = _selecao;
    for (var i = 0; i < players.length; i++) {
      if (sel.trilhas[i]) players[i].setVolume(volumes[i]);
    }
    for (var i = 0; i < extraPlayers.length; i++) {
      if (sel.extras[i]) extraPlayers[i].setVolume(extraVolumes[i]);
    }
    if (sel.original) originalPlayer.setVolume(1);
    if (sel.clique) clickPlayer.setVolume(metroVolume);
    if (sel.chave == _ultimaSelecao) return;
    _ultimaSelecao = sel.chave;
    _sincronizar(sel);
  }

  Future<void> _sincronizar(SelecaoAudivel sel) async {
    final gen = ++_syncGen;
    final alvo = _posicaoAtual;
    // quem saiu do audível (ou pausou tudo) para de decodificar
    for (var i = 0; i < players.length; i++) {
      if (_trilhaTocando[i] && (!_querTocar || !sel.trilhas[i])) {
        players[i].pause();
        _trilhaTocando[i] = false;
      }
    }
    for (var i = 0; i < extraPlayers.length; i++) {
      if (_extraTocando[i] && (!_querTocar || !sel.extras[i])) {
        extraPlayers[i].pause();
        _extraTocando[i] = false;
      }
    }
    if (_originalTocando && (!_querTocar || !sel.original)) {
      originalPlayer.pause();
      _originalTocando = false;
    }
    if (_cliqueTocando && (!_querTocar || !sel.clique)) {
      clickPlayer.pause();
      _cliqueTocando = false;
    }
    if (!_querTocar) return;
    // quem entrou: parâmetros atuais + seek pra posição + play
    Future<void> entrar(AudioPlayer player, double volume,
        {bool comPitch = true}) async {
      player.setVolume(volume);
      player.setSpeed(_velocidade);
      if (comPitch) player.setPitch(_pitch);
      await player.seek(alvo);
      if (gen == _syncGen && _querTocar) player.play();
    }

    final entradas = <Future<void>>[];
    for (var i = 0; i < players.length; i++) {
      if (sel.trilhas[i] && !_trilhaTocando[i]) {
        _trilhaTocando[i] = true;
        entradas.add(entrar(players[i], volumes[i]));
      }
    }
    for (var i = 0; i < extraPlayers.length; i++) {
      if (sel.extras[i] && !_extraTocando[i]) {
        _extraTocando[i] = true;
        entradas.add(entrar(extraPlayers[i], extraVolumes[i]));
      }
    }
    if (sel.original && !_originalTocando) {
      _originalTocando = true;
      entradas.add(entrar(originalPlayer, 1));
    }
    if (sel.clique && !_cliqueTocando) {
      _cliqueTocando = true;
      entradas.add(entrar(clickPlayer, metroVolume, comPitch: false));
    }
    if (entradas.isEmpty) return;
    _entradaEmCurso = true;
    await Future.wait(entradas);
    if (gen == _syncGen) _entradaEmCurso = false;
  }

  // Tom/velocidade só em quem está audível; quem entrar depois
  // recebe os parâmetros atuais no _sincronizar.
  void applyAudio() {
    final sel = _selecao;
    for (var i = 0; i < players.length; i++) {
      if (!sel.trilhas[i]) continue;
      players[i].setSpeed(_velocidade);
      players[i].setPitch(_pitch);
    }
    for (var i = 0; i < extraPlayers.length; i++) {
      if (!sel.extras[i]) continue;
      extraPlayers[i].setSpeed(_velocidade);
      extraPlayers[i].setPitch(_pitch);
    }
    if (sel.original) {
      originalPlayer.setSpeed(_velocidade);
      originalPlayer.setPitch(_pitch);
    }
    if (sel.clique) clickPlayer.setSpeed(_velocidade);
  }

  Future<void> togglePlay() async {
    if (_querTocar) {
      _querTocar = false;
      _syncGen++;
      _pausarTocando();
      setState(() => playing = false);
      return;
    }
    if (duration > Duration.zero &&
        position >= duration - const Duration(milliseconds: 500)) {
      position = Duration.zero;
    }
    _querTocar = true;
    setState(() => playing = true);
    if (metroOn && !_cliquePronto) _ligarMetro();
    _ultimaSelecao = '';
    applyVolumes();
  }

  Future<void> seekAll(Duration d) async {
    var destino = d;
    if (destino < Duration.zero) destino = Duration.zero;
    if (duration > Duration.zero && destino > duration) destino = duration;
    setState(() => position = destino);
    // seek só em quem está tocando; inaudível entra já na posição
    // certa quando voltar a ser audível
    final alvos = <AudioPlayer>[
      for (var i = 0; i < players.length; i++)
        if (_trilhaTocando[i]) players[i],
      for (var i = 0; i < extraPlayers.length; i++)
        if (_extraTocando[i]) extraPlayers[i],
      if (_originalTocando) originalPlayer,
      if (_cliqueTocando) clickPlayer,
    ];
    await Future.wait([for (final p in alvos) p.seek(destino)]);
  }

  String simplificar(String nome) {
    if (!cifraSimples) return nome;
    var n = nome.split('/').first;
    // sufixos do motor novo reduzem pra tríade mais próxima
    n = n
        .replaceAll('m7b5', 'm')
        .replaceAll('mMaj7', 'm')
        .replaceAll('maj7', '')
        .replaceAll('sus4', '')
        .replaceAll('sus2', '')
        .replaceAll('aug', '');
    if (n.endsWith('m7')) n = n.substring(0, n.length - 1);
    if (n.endsWith('7')) n = n.substring(0, n.length - 1);
    if (n.endsWith('m6')) n = n.substring(0, n.length - 1);
    if (n.endsWith('6')) n = n.substring(0, n.length - 1);
    if (n.endsWith('dim')) n = '${n.substring(0, n.length - 3)}m';
    return n;
  }

  String transposed(ChordSeg seg) {
    int norm(int v) => ((v % 12) + 12) % 12;
    var name = noteNames[norm(seg.root + transpose)] + seg.suffix;
    if (seg.bassShare >= 0.6 && seg.bassPc != seg.root) {
      final rel = norm(seg.bassPc - seg.root);
      if (rel == 3 || rel == 4 || rel == 7) {
        name += '/${noteNames[norm(seg.bassPc + transpose)]}';
      }
    }
    return simplificar(name);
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

  int get currentLyricIndex {
    final t = position.inMilliseconds / 1000;
    for (var i = 0; i < letra.length; i++) {
      if (t >= letra[i].inicio && t < letra[i].fim) return i;
    }
    return -1;
  }

  // ---------- scroll sincronizado (Cifra e Compassos) ----------
  //
  // Quem manda é a posição do play (ticker de 250 ms): seek, loop,
  // velocidade e pausa acompanham sozinhos. Só rola quando o item
  // atual muda e está fora da área confortável (deveRolar, em
  // logica.dart); arrastar com o dedo pausa o automático da aba.

  GlobalKey _chaveDe(Map<int, GlobalKey> chaves, int i) =>
      chaves.putIfAbsent(i, () => GlobalKey());

  // Item que o scroll da Cifra deve acompanhar: linha da letra
  // (a atual, ou a próxima quando está entre linhas; -1 =
  // introdução), ou o segmento quando ainda não há letra.
  int get _alvoCifra {
    if (letra.isEmpty) return currentSegIndex;
    final atual = currentLyricIndex;
    if (atual >= 0) return atual;
    final t = position.inMilliseconds / 1000;
    if (t < letra.first.inicio) {
      // introdução só existe se há acorde antes da primeira linha
      final temIntro = analysis?.segments
              .any((seg) => seg.end <= letra.first.inicio + 0.5) ??
          false;
      return temIntro ? -1 : 0;
    }
    for (var i = 0; i < letra.length; i++) {
      if (letra[i].inicio > t) return i;
    }
    return letra.length - 1;
  }

  int get _alvoCompasso {
    final a = analysis;
    if (a == null || a.beats.length < 4) return -1;
    final total = a.beats.length ~/ 4;
    final t = position.inMilliseconds / 1000;
    var batida = 0;
    for (var i = 0; i < a.beats.length; i++) {
      if (a.beats[i] <= t) batida = i;
    }
    final c = batida ~/ 4;
    return c >= total ? total - 1 : c;
  }

  void _checarAutoScroll() {
    if (tab == 1) {
      final alvo = _alvoCifra;
      if (alvo != _ultimoAlvoCifra &&
          _rolarParaItem(
            letra.isEmpty ? _chavesCifraAcordes : _chavesCifraLetra,
            alvo,
            autoScroll: autoScrollCifra,
            arrastando: _arrastandoCifra,
          )) {
        _ultimoAlvoCifra = alvo;
      }
    } else if (tab == 2) {
      final alvo = _alvoCompasso;
      if (alvo >= 0 &&
          alvo != _ultimoAlvoCompasso &&
          _rolarParaItem(
            _chavesCompassos,
            alvo,
            autoScroll: autoScrollCompassos,
            arrastando: _arrastandoCompassos,
          )) {
        _ultimoAlvoCompasso = alvo;
      }
    }
  }

  // Rola até o item se ele estiver fora da área confortável (ou
  // sempre, com forcar, no botão "Voltar ao atual"). Devolve false
  // quando o item ainda não foi construído: quem chama não marca o
  // alvo como feito e tenta de novo no próximo tick.
  bool _rolarParaItem(
    Map<int, GlobalKey> chaves,
    int indice, {
    required bool autoScroll,
    required bool arrastando,
    bool forcar = false,
  }) {
    if (arrastando || (!autoScroll && !forcar)) return true;
    final ctx = chaves[indice]?.currentContext;
    if (ctx == null) return false;
    if (!forcar) {
      final caixa = ctx.findRenderObject();
      final viewport =
          Scrollable.of(ctx).context.findRenderObject();
      if (caixa is! RenderBox || viewport is! RenderBox) return false;
      final rolar = deveRolar(
        autoScroll: autoScroll,
        arrastando: arrastando,
        topoItem: caixa.localToGlobal(Offset.zero).dy,
        alturaItem: caixa.size.height,
        topoViewport: viewport.localToGlobal(Offset.zero).dy,
        alturaViewport: viewport.size.height,
      );
      if (!rolar) return true;
    }
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.3,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeInOut,
    );
    return true;
  }

  // Arrastar com o dedo pausa o automático da aba (a animação do
  // ensureVisible não tem dragDetails, então não se desliga sozinha).
  bool _aoRolarCifra(ScrollNotification n) {
    if (n is ScrollStartNotification && n.dragDetails != null) {
      setState(() {
        _arrastandoCifra = true;
        autoScrollCifra = false;
      });
    } else if (n is ScrollEndNotification && _arrastandoCifra) {
      setState(() => _arrastandoCifra = false);
    }
    return false;
  }

  bool _aoRolarCompassos(ScrollNotification n) {
    if (n is ScrollStartNotification && n.dragDetails != null) {
      setState(() {
        _arrastandoCompassos = true;
        autoScrollCompassos = false;
      });
    } else if (n is ScrollEndNotification && _arrastandoCompassos) {
      setState(() => _arrastandoCompassos = false);
    }
    return false;
  }

  Widget _botaoVoltarAoAtual(VoidCallback onPressed) => Positioned(
        right: 16,
        bottom: 16,
        child: FilledButton.icon(
          onPressed: onPressed,
          icon: const Icon(Icons.my_location),
          label: const Text('Voltar ao atual'),
        ),
      );

  String fmt(Duration d) {
    final m = d.inMinutes;
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  // ---------- telas ----------

  @override
  Widget build(BuildContext context) {
    return projeto == null ? _biblioteca() : _telaProjeto();
  }


  // ---------- tutorial (primeira vez + menu) ----------
  Future<void> mostrarTutorial() async {
    const passos = <(IconData, String, String)>[
      (Icons.add_circle_outline, 'Adicione uma música',
       'Toque em “Adicionar música” e escolha o arquivo. Também dá pra gravar ou colar um link.'),
      (Icons.tune, 'Escolha os instrumentos',
       'Antes de separar, diga o que tem na música: voz, bateria, baixo… ou use uma opção pronta.'),
      (Icons.graphic_eq, 'Mixer e karaokê',
       'Cada instrumento vira uma trilha. Tire a voz pra cantar junto, ou deixe só ela pra aprender.'),
      (Icons.lyrics_outlined, 'Cifra com letra',
       'A cifra e a letra acompanham a música sozinhas. Toque num acorde pra ouvir dali.'),
      (Icons.timer_outlined, 'Metrônomo e tom',
       'O metrônomo clica nas batidas da música. Dá pra mudar o tom e a velocidade sem deformar o som.'),
      (Icons.share_outlined, 'Compartilhe o projeto',
       'Envie a música já separada pra quem vai tocar junto. Abre pronta, sem separar de novo.'),
    ];
    var passo = 0;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final (icone, titulo, texto) = passos[passo];
          final ultimo = passo == passos.length - 1;
          return AlertDialog(
            icon: Icon(icone, size: 52, color: destaque),
            title: Text(titulo, textAlign: TextAlign.center),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(texto, textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 16, height: 1.4)),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < passos.length; i++)
                    Container(
                      width: i == passo ? 22 : 8, height: 8,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        color: i == passo ? destaque : Colors.grey.shade700,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                ],
              ),
            ]),
            actionsAlignment: MainAxisAlignment.spaceBetween,
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(ultimo ? '' : 'Pular'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: destaque,
                    foregroundColor: Colors.black),
                onPressed: ultimo
                    ? () => Navigator.pop(ctx)
                    : () => setLocal(() => passo++),
                child: Text(ultimo ? 'Começar' : 'Próximo'),
              ),
            ],
          );
        },
      ),
    );
    if (!tutorialVisto) {
      tutorialVisto = true;
      await _salvarPreferencias();
    }
  }

  Widget _biblioteca() {
    final visiveis = projetos
        .where((p) =>
            p.nome.toLowerCase().contains(busca.toLowerCase()) ||
            p.artista.toLowerCase().contains(busca.toLowerCase()))
        .toList();
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Row(
                children: [
                  const Text('Repertório',
                      style: TextStyle(
                          fontSize: 30, fontWeight: FontWeight.bold)),
                  const Spacer(),
                  PopupMenuButton<String>(
                    tooltip: 'Menu',
                    onSelected: (v) {
                      if (v == 'tutorial') mostrarTutorial();
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'tutorial',
                        child: ListTile(
                          leading: Icon(Icons.school_outlined),
                          title: Text('Tutorial'),
                          contentPadding: EdgeInsets.zero,
                        ),
                      ),
                      const PopupMenuItem(
                        enabled: false,
                        value: 'versao',
                        child: Text('Ouvir MP3 $appVersion'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            // um botão principal só (item 1); gravar/link secundários
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: destaque,
                  foregroundColor: Colors.black,
                  minimumSize: const Size.fromHeight(60),
                  textStyle: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
                onPressed: adicionarMusica,
                icon: const Icon(Icons.add, size: 26),
                label: const Text('Adicionar música'),
              ),
            ),
            Align(
              alignment: Alignment.center,
              child: PopupMenuButton<String>(
                tooltip: 'Outras formas de adicionar',
                onSelected: (v) {
                  if (v == 'gravar') gravarMusica();
                  if (v == 'link') adicionarLinkDireto();
                  if (v == 'demo') abrirDemo();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                      value: 'gravar',
                      child: Text('Gravar pelo microfone')),
                  PopupMenuItem(
                      value: 'link', child: Text('Colar link de arquivo')),
                  PopupMenuItem(
                      value: 'demo',
                      child: Text('Ver como fica (demonstração)')),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text('Outras formas de adicionar',
                      style: TextStyle(color: Colors.grey.shade400)),
                ),
              ),
            ),
            if (projetos.length >= 4)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 6),
                child: TextField(
                  decoration: InputDecoration(
                    hintText: 'Buscar no repertório…',
                    prefixIcon: const Icon(Icons.search),
                    filled: true,
                    fillColor: superficie,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onChanged: (v) => setState(() => busca = v),
                ),
              ),
            if (visiveis.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Text(
                    'Suas músicas (${visiveis.length})',
                    style: TextStyle(color: Colors.grey.shade400)),
              ),
            Expanded(
              child: carregandoBiblioteca
                  ? const Center(child: CircularProgressIndicator())
                  : visiveis.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.library_music,
                                    size: 56, color: destaque),
                                const SizedBox(height: 14),
                                const Text(
                                  'Nenhuma música ainda.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 16),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.builder(
                          itemCount: visiveis.length,
                          itemBuilder: (_, i) {
                            final p = visiveis[i];
                            final detalhes = [
                              if (p.tom != null) 'Tom ${p.tom}',
                              if (p.bpm != null)
                                '${p.bpm!.round()} BPM',
                              if (p.separado && p.modo != null)
                                nomeModoSeparacao(p.modo!),
                            ].join(' · ');
                            return ListTile(
                              minTileHeight: 72,
                              leading: Container(
                                width: 56,
                                height: 56,
                                decoration: BoxDecoration(
                                  color: superficie,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Icon(
                                  p.separado
                                      ? Icons.graphic_eq
                                      : Icons.music_note,
                                  color: destaque,
                                  size: 28,
                                ),
                              ),
                              title: Row(
                                children: [
                                  if (p.fixado) ...[
                                    const Icon(Icons.push_pin,
                                        size: 16, color: destaque),
                                    const SizedBox(width: 4),
                                  ],
                                  Expanded(
                                    child: Text(p.nome,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis),
                                  ),
                                ],
                              ),
                              subtitle: Text(
                                detalhes.isNotEmpty
                                    ? detalhes
                                    : p.separado
                                        ? 'Separado · pronto pra tocar'
                                        : 'Ainda não separado',
                                style:
                                    TextStyle(color: Colors.grey.shade500),
                              ),
                              trailing: PopupMenuButton<String>(
                                onSelected: (v) {
                                  if (v == 'exportar') exportarProjeto(p);
                                  if (v == 'apagar') apagarProjeto(p);
                                  if (v == 'renomear') renomearProjeto(p);
                                  if (v == 'fixar') alternarFixado(p);
                                },
                                itemBuilder: (_) => [
                                  PopupMenuItem(
                                      value: 'fixar',
                                      child: Text(p.fixado
                                          ? 'Desafixar do repertório'
                                          : 'Fixar no repertório')),
                                  const PopupMenuItem(
                                      value: 'exportar',
                                      child: Text(
                                          'Compartilhar (abre já separado)')),
                                  const PopupMenuItem(
                                      value: 'renomear',
                                      child: Text('Renomear')),
                                  const PopupMenuItem(
                                      value: 'apagar',
                                      child: Text('Apagar')),
                                ],
                              ),
                              onTap: () => abrirProjeto(p),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _telaProjeto() {
    final p = projeto!;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_down),
                    tooltip: 'Voltar pro repertório',
                    onPressed: fecharProjeto,
                  ),
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: superficie,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.music_note, color: destaque),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(p.nome,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.bold)),
                        InkWell(
                          onTap: analysis == null ? null : _detalhesSheet,
                          child: Padding(
                            padding:
                                const EdgeInsets.symmetric(vertical: 4),
                            child: Text(
                              analysis == null
                                  ? 'Analisando…'
                                  : transpose == 0
                                      ? 'Tom ${analysis!.keyName} · '
                                          '${analysis!.bpm.round()} BPM'
                                      : 'Tom ${nomeTomTransposto(analysis!.keyName, transpose)} '
                                          '(${transpose > 0 ? '+' : ''}$transpose) · '
                                          '${analysis!.bpm.round()} BPM',
                              style: TextStyle(
                                  fontSize: 13,
                                  color: Colors.grey.shade400),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
              child: Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: () => exportarProjeto(p),
                    icon: const Icon(Icons.ios_share, size: 18),
                    label: const Text('Compartilhar'),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'manda pra quem for tocar junto — abre já separado',
                      style: TextStyle(
                          fontSize: 12, color: Colors.grey.shade500),
                    ),
                  ),
                ],
              ),
            ),
            if (analysis != null) _faixaAcordes(),
            if (etapa.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: Row(
                  children: [
                    if (separando)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(etapa),
                          if (separando) ...[
                            const SizedBox(height: 6),
                            LinearProgressIndicator(
                              value: progresso,
                              minHeight: 6,
                              borderRadius: BorderRadius.circular(3),
                            ),
                            const SizedBox(height: 2),
                            Text('${(progresso * 100).round()}%',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey.shade400)),
                          ],
                        ],
                      ),
                    ),
                    if (!separando && !temTrilhas)
                      TextButton(
                        onPressed: escolherESeparar,
                        child: const Text('Tentar de novo'),
                      ),
                  ],
                ),
              ),
            Expanded(child: _abaAtual()),
            _transporte(),
            _barraAbas(),
          ],
        ),
      ),
    );
  }


  // Detalhes que saíram do topo (item 4): só quem quer, toca.
  void _detalhesSheet() {
    final a = analysis;
    if (a == null) return;
    final confianca = a.segments.isEmpty
        ? 0
        : (a.segments.map((s) => s.confidence).reduce((x, y) => x + y) /
                a.segments.length *
                100)
            .round();
    showModalBottomSheet(
      context: context,
      backgroundColor: superficie,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Detalhes da música',
                  style:
                      TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 14),
              _detalhe('Tom original', a.keyName),
              if (transpose != 0)
                _detalhe('Tom atual',
                    '${nomeTomTransposto(a.keyName, transpose)} '
                    '(${transpose > 0 ? '+' : ''}$transpose)'),
              _detalhe('Andamento', '${a.bpm.round()} BPM'),
              _detalhe('Duração',
                  fmt(Duration(milliseconds: (a.duration * 1000).round()))),
              _detalhe('Compassos', '${a.beats.length ~/ 4}'),
              _detalhe('Modo de separação',
                  nomeModoSeparacao(modoSeparacao)),
              _detalhe(
                  'Cifra',
                  motorCifra == 'btc'
                      ? 'motor novo (nuvem)'
                      : 'motor do aparelho (reserva)'),
              _detalhe('Confiança média dos acordes', '$confianca%'),
            ],
          ),
        ),
      ),
    );
  }

  Widget _detalhe(String rotulo, String valor) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: [
            Expanded(
                child: Text(rotulo,
                    style: TextStyle(color: Colors.grey.shade400))),
            Text(valor,
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
      );

  Widget _faixaAcordes() {
    final a = analysis!;
    final atual = currentSegIndex;
    return SizedBox(
      height: 58,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        itemCount: a.segments.length,
        itemBuilder: (_, i) {
          final seg = a.segments[i];
          final largura = max(56.0, (seg.end - seg.start) * 26);
          final ativo = i == atual;
          return GestureDetector(
            onTap: () =>
                seekAll(Duration(milliseconds: (seg.start * 1000).round())),
            child: Container(
              width: largura,
              margin: const EdgeInsets.only(right: 4),
              decoration: BoxDecoration(
                color: ativo ? Colors.white : superficie,
                borderRadius: BorderRadius.circular(8),
              ),
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.only(left: 10),
              child: Text(
                modoConferir && conferencia.containsKey(i)
                    ? '${transposed(seg)} ${conferencia[i]!['concorda'] == true ? '✓' : '⚠'}'
                    : transposed(seg),
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: ativo ? Colors.black : Colors.grey.shade300,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _abaAtual() => switch (tab) {
        1 => _cifraTab(),
        2 => _compassosTab(),
        3 => _diagramasTab(),
        _ => _mixerTab(),
      };

  // Presets do mixer (item 5): ativo destacado; mexer na mão
  // vira "Personalizado". Preset também sai do "ouvir original".
  void _aplicarPreset(String preset) {
    setState(() {
      presetAtivo = preset;
      ouvirOriginal = false;
      switch (preset) {
        case 'karaoke':
          muted[0] = true;
          solo.fillRange(0, stemFiles.length, false);
          extraMuted.fillRange(0, 8, true);
        case 'so-voz':
          solo.fillRange(0, stemFiles.length, false);
          solo[0] = true;
          muted[0] = false;
        case 'tudo':
          muted.fillRange(0, stemFiles.length, false);
          solo.fillRange(0, stemFiles.length, false);
          extraMuted.fillRange(0, 8, false);
      }
    });
    applyVolumes();
  }

  void _mexeuNaMao() {
    if (presetAtivo != 'personalizado') {
      setState(() => presetAtivo = 'personalizado');
    }
  }

  Widget _mixerTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      children: [
        Row(
          children: [
            _presetBtn('Karaokê', 'karaoke'),
            const SizedBox(width: 8),
            _presetBtn('Só a voz', 'so-voz'),
            const SizedBox(width: 8),
            _presetBtn('Tudo', 'tudo'),
          ],
        ),
        if (presetAtivo == 'personalizado')
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                const Icon(Icons.tune, size: 18, color: destaque),
                const SizedBox(width: 6),
                const Text('Personalizado — do seu jeito',
                    style: TextStyle(color: destaque)),
              ],
            ),
          ),
        const SizedBox(height: 10),
        // Original (item 6): antes de separar é ele que toca;
        // depois vira botão discreto, fora da lista de trilhas
        if (!temTrilhas)
          Container(
            padding: const EdgeInsets.all(14),
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: superficie,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                const Icon(Icons.music_note, color: destaque),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(separando
                      ? 'Original tocando enquanto separa…'
                      : 'Original — ainda não separado'),
                ),
              ],
            ),
          )
        else
          Align(
            alignment: Alignment.centerLeft,
            child: ouvirOriginal
                ? FilledButton.icon(
                    onPressed: () {
                      setState(() => ouvirOriginal = false);
                      applyVolumes();
                    },
                    icon: const Icon(Icons.graphic_eq),
                    label: const Text('Voltar pras trilhas'),
                  )
                : OutlinedButton.icon(
                    onPressed: () {
                      setState(() => ouvirOriginal = true);
                      applyVolumes();
                    },
                    icon: const Icon(Icons.music_note),
                    label: const Text('Ouvir original'),
                  ),
          ),
        const SizedBox(height: 6),
        for (var i = 0; i < stemFiles.length; i++)
          if (stemPronta[i]) _linhaTrilha(i),
        if (extraPronta.any((p) => p)) ...[
          const SizedBox(height: 14),
          const Text('Adicionados',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          for (var i = 0; i < 8; i++)
            if (extraPronta[i]) _linhaExtra(i),
        ],
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed:
                    (analysis == null || gerando) ? null : adicionarInstrumentos,
                icon: const Icon(Icons.add),
                label: const Text('Instrumentos'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                onPressed:
                    (!stemPronta[0] || gerando) ? null : adicionarVozes,
                icon: const Icon(Icons.mic),
                label: const Text('Vozes'),
              ),
            ),
          ],
        ),
        if (!separando)
          Padding(
            padding: const EdgeInsets.only(top: 18),
            child: temTrilhas
                ? OutlinedButton.icon(
                    onPressed: escolherESeparar,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Separar de novo / trocar o modo'),
                  )
                : FilledButton.icon(
                    onPressed: escolherESeparar,
                    icon: const Icon(Icons.cloud_upload),
                    label: const Text('Separar instrumentos na nuvem'),
                  ),
          ),
        const SizedBox(height: 18),
        const Text('Estudo',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Row(
          children: [
            for (final v in [0.5, 0.75, 1.0])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: _opcaoBtn('${v}x', studySpeed == v, () {
                  setState(() => studySpeed = v);
                  applyAudio();
                }),
              ),
            const Spacer(),
            TextButton(
              onPressed: () => setState(() {
                if (loopA == null) {
                  loopA = position;
                } else if (loopB == null &&
                    position > loopA! + const Duration(seconds: 1)) {
                  loopB = position;
                } else if (loopB == null) {
                  loopA = position;
                } else {
                  loopA = loopB = null;
                }
              }),
              child: Text(loopA == null
                  ? 'Loop A–B'
                  : loopB == null
                      ? 'A ${fmt(loopA!)} · marcar B'
                      : 'Loop ${fmt(loopA!)}–${fmt(loopB!)} ✕'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _presetBtn(String label, String preset) => Expanded(
        child: presetAtivo == preset
            ? FilledButton(
                onPressed: temTrilhas ? () => _aplicarPreset(preset) : null,
                child: Text(label),
              )
            : OutlinedButton(
                onPressed: temTrilhas ? () => _aplicarPreset(preset) : null,
                child: Text(label),
              ),
      );

  // Botão de opção com alvo de 48dp (substitui ChoiceChip baixo)
  Widget _opcaoBtn(String label, bool ativo, VoidCallback onTap) =>
      ativo
          ? FilledButton(onPressed: onTap, child: Text(label))
          : OutlinedButton(onPressed: onTap, child: Text(label));

  Widget _linhaTrilha(int i) {
    final pronta = stemPronta[i];
    final apagada = !pronta || muted[i];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 74,
            child: Column(
              children: [
                Icon(stemIcons[i],
                    size: 28,
                    color: apagada ? Colors.grey.shade700 : Colors.white),
                Text(stemNames[i],
                    style: TextStyle(
                        fontSize: 12,
                        color:
                            apagada ? Colors.grey.shade700 : Colors.white)),
              ],
            ),
          ),
          Expanded(
            child: Slider(
              value: volumes[i],
              onChanged: pronta
                  ? (v) {
                      setState(() => volumes[i] = v);
                      _mexeuNaMao();
                      applyVolumes();
                    }
                  : null,
              onChangeEnd: (_) => salvarMeta(),
            ),
          ),
          _botaoMS('Mudo', muted[i], pronta, () {
            setState(() => muted[i] = !muted[i]);
            _mexeuNaMao();
            applyVolumes();
          }),
          const SizedBox(width: 6),
          _botaoMS('Solo', solo[i], pronta, () {
            setState(() => solo[i] = !solo[i]);
            _mexeuNaMao();
            applyVolumes();
          }),
        ],
      ),
    );
  }

  Widget _linhaExtra(int i) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 74,
            child: Column(
              children: [
                Icon(extraIcons[i], size: 28, color: destaque),
                Text(extraNames[i],
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 11)),
              ],
            ),
          ),
          Expanded(
            child: Slider(
              value: extraVolumes[i],
              onChanged: (v) {
                setState(() => extraVolumes[i] = v);
                _mexeuNaMao();
                applyVolumes();
              },
            ),
          ),
          _botaoMS('Mudo', extraMuted[i], true, () {
            setState(() => extraMuted[i] = !extraMuted[i]);
            _mexeuNaMao();
            applyVolumes();
          }),
        ],
      ),
    );
  }

  Widget _botaoMS(String label, bool ativo, bool habilitado,
          VoidCallback onTap) =>
      SizedBox(
        width: 52,
        height: 48,
        child: FilledButton(
          style: FilledButton.styleFrom(
            padding: EdgeInsets.zero,
            backgroundColor: ativo ? destaque : superficie,
            foregroundColor: ativo ? Colors.black : Colors.white,
          ),
          onPressed: habilitado ? onTap : null,
          child: Text(label, style: const TextStyle(fontSize: 12)),
        ),
      );

  // Mais opções da cifra (item 3): jargão fora da frente, com
  // texto curto — nada de ícone sem nome.
  void _maisOpcoesCifra() {
    showModalBottomSheet(
      context: context,
      backgroundColor: superficie,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Mais opções da cifra',
                  style:
                      TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Text(
                motorCifra == 'btc'
                    ? 'Cifra do motor novo (nuvem). '
                        'Motor de acordes BTC (ISMIR 2019), uso não comercial.'
                    : 'Cifra do motor do aparelho (reserva). '
                        'Refazer busca a do motor novo na nuvem.',
                style:
                    TextStyle(fontSize: 13, color: Colors.grey.shade400),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: (refazendoCifra || separando)
                    ? null
                    : () {
                        Navigator.pop(sheetContext);
                        refazerCifra();
                      },
                icon: const Icon(Icons.refresh),
                label: Text(refazendoCifra
                    ? 'Refazendo a cifra…'
                    : 'Refazer cifra (motor novo)'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: conferindo
                    ? null
                    : () {
                        Navigator.pop(sheetContext);
                        setState(() => modoConferir = true);
                        conferirCifra();
                      },
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('Conferir acordes (segunda análise)'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () {
                  setState(() => modoConferir = !modoConferir);
                  Navigator.pop(sheetContext);
                },
                icon: Icon(modoConferir
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined),
                label: Text(modoConferir
                    ? 'Esconder tempos e ✓/⚠ (leitura limpa)'
                    : 'Mostrar tempos e ✓/⚠ (modo conferir)'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _cifraTexto()));
                  Navigator.pop(sheetContext);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Cifra copiada!')),
                  );
                },
                icon: const Icon(Icons.copy),
                label: const Text('Copiar cifra com letra'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cifraTab() {
    if (analysis == null) return _vazio('Analisando os acordes…');
    final intro = letra.isEmpty
        ? analysis!.segments
        : analysis!.segments
            .where((s) => s.end <= letra.first.inicio + 0.5)
            .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Row(
            children: [
              _opcaoBtn('Simplificada', cifraSimples, () {
                setState(() => cifraSimples = true);
                salvarMeta();
              }),
              const SizedBox(width: 8),
              _opcaoBtn('Completa', !cifraSimples, () {
                setState(() => cifraSimples = false);
                salvarMeta();
              }),
              const Spacer(),
              // fonte da letra ajustável na própria tela (item 12)
              IconButton(
                icon: const Icon(Icons.text_decrease),
                tooltip: 'Letra menor',
                onPressed: () {
                  setState(() =>
                      cifraFonte = (cifraFonte - 0.1).clamp(0.85, 1.4));
                  salvarMeta();
                },
              ),
              IconButton(
                icon: const Icon(Icons.text_increase),
                tooltip: 'Letra maior',
                onPressed: () {
                  setState(() =>
                      cifraFonte = (cifraFonte + 0.1).clamp(0.85, 1.4));
                  salvarMeta();
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _maisOpcoesCifra,
              icon: const Icon(Icons.more_horiz),
              label: const Text('Mais opções da cifra'),
            ),
          ),
        ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              letra.isEmpty
                  ? _cifraSemLetra()
                  : _cifraComLetra(intro),
              if (!autoScrollCifra)
                _botaoVoltarAoAtual(() {
                  setState(() => autoScrollCifra = true);
                  _ultimoAlvoCifra = _alvoCifra;
                  _rolarParaItem(
                    letra.isEmpty
                        ? _chavesCifraAcordes
                        : _chavesCifraLetra,
                    _alvoCifra,
                    autoScroll: true,
                    arrastando: false,
                    forcar: true,
                  );
                }),
            ],
          ),
        ),
      ],
    );
  }

  // Sem letra: uma linha por acorde, com o tempo em que ele entra.
  // scrollCacheExtent grande mantém todos os itens construídos, senão o
  // ensureVisible não alcança item fora da tela.
  Widget _cifraSemLetra() {
    final atual = currentSegIndex;
    return NotificationListener<ScrollNotification>(
      onNotification: _aoRolarCifra,
      child: ListView.builder(
        controller: cifraScroll,
        scrollCacheExtent: const ScrollCacheExtent.pixels(20000),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        itemCount: analysis!.segments.length + 1,
        itemBuilder: (_, idx) {
          if (idx == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Text(
                separando
                    ? 'A letra chega junto com as trilhas…'
                    : 'Sem letra ainda. Separe na nuvem pra '
                        'reconhecer a letra. Os acordes já estão aqui:',
                style: TextStyle(color: Colors.grey.shade400),
              ),
            );
          }
          final i = idx - 1;
          final seg = analysis!.segments[i];
          final ativa = i == atual;
          return GestureDetector(
            onTap: () => seekAll(
                Duration(milliseconds: (seg.start * 1000).round())),
            child: Container(
              key: _chaveDe(_chavesCifraAcordes, i),
              margin: const EdgeInsets.only(bottom: 6),
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: ativa
                    ? destaque.withValues(alpha: 0.18)
                    : superficie,
                borderRadius: BorderRadius.circular(12),
                border: ativa ? Border.all(color: destaque) : null,
              ),
              child: Row(
                children: [
                  // tempo só no modo conferir (leitura limpa, item 12)
                  if (modoConferir)
                    SizedBox(
                      width: 52,
                      child: Text(
                        fmt(Duration(
                            milliseconds: (seg.start * 1000).round())),
                        style: TextStyle(color: Colors.grey.shade400),
                      ),
                    ),
                  Text(
                    modoConferir && conferencia.containsKey(i)
                        ? '${transposed(seg)} '
                            '${conferencia[i]!['concorda'] == true ? '✓' : '⚠'}'
                        : transposed(seg),
                    style: TextStyle(
                      fontSize: 21 * cifraFonte,
                      fontWeight: FontWeight.bold,
                      color: ativa ? Colors.white : destaque,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _cifraComLetra(List<ChordSeg> intro) {
    final linhaAtual = currentLyricIndex;
    final naIntro = _alvoCifra == -1;
    return NotificationListener<ScrollNotification>(
      onNotification: _aoRolarCifra,
      child: ListView.builder(
        controller: cifraScroll,
        scrollCacheExtent: const ScrollCacheExtent.pixels(20000),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        itemCount: letra.length + (intro.isNotEmpty ? 1 : 0),
        itemBuilder: (_, idx) {
          if (intro.isNotEmpty && idx == 0) {
            return Container(
              key: _chaveDe(_chavesCifraLetra, -1),
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: naIntro
                    ? destaque.withValues(alpha: 0.15)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Introdução',
                      style: TextStyle(
                          fontSize: 15, color: Colors.grey.shade500)),
                  const SizedBox(height: 4),
                  Text(
                    intro.map(transposed).join('  '),
                    style: const TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.bold,
                        color: destaque),
                  ),
                ],
              ),
            );
          }
          final i = intro.isNotEmpty ? idx - 1 : idx;
          final linha = letra[i];
          final ativa = i == linhaAtual;
          final acordes = analysis!.segments
              .where((s) =>
                  s.start >= linha.inicio - 0.5 && s.start < linha.fim)
              .toList();
          return GestureDetector(
            onTap: () => seekAll(
                Duration(milliseconds: (linha.inicio * 1000).round())),
            child: Container(
              key: _chaveDe(_chavesCifraLetra, i),
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: ativa
                    ? destaque.withValues(alpha: 0.15)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: _linhaComAcordes(linha, acordes, ativa),
            ),
          );
        },
      ),
    );
  }

  // acorde desenhado sobre a palavra onde ele entra, sem quebrar a linha
  Widget _linhaComAcordes(
      LinhaLetra linha, List<ChordSeg> acordes, bool ativa) {
    final palavras = linha.texto.split(' ');
    final duracao = max(0.1, linha.fim - linha.inicio);
    final porPalavra = <int, String>{};
    for (final seg in acordes) {
      final frac = ((seg.start - linha.inicio) / duracao).clamp(0, 0.99);
      final idx = (frac * palavras.length).floor();
      porPalavra[idx] =
          porPalavra.containsKey(idx)
              ? '${porPalavra[idx]} ${transposed(seg)}'
              : transposed(seg);
    }
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        for (var i = 0; i < palavras.length; i++)
          Padding(
            padding: const EdgeInsets.only(right: 9),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  porPalavra[i] ?? ' ',
                  style: TextStyle(
                      fontSize: 16 * cifraFonte,
                      fontWeight: FontWeight.bold,
                      color: ativa ? destaque : Colors.grey.shade500),
                ),
                Text(
                  palavras[i],
                  style: TextStyle(
                      fontSize: 26 * cifraFonte,
                      fontWeight: FontWeight.w600,
                      color: ativa ? Colors.white : Colors.grey.shade500),
                ),
              ],
            ),
          ),
      ],
    );
  }

  String _cifraTexto() {
    final b = StringBuffer('${projeto!.nome}\n\n');
    for (final linha in letra) {
      final acordes = analysis!.segments
          .where((s) => s.start >= linha.inicio - 0.5 && s.start < linha.fim)
          .map(transposed)
          .join(' ');
      if (acordes.isNotEmpty) b.writeln(acordes);
      b.writeln(linha.texto);
    }
    return b.toString();
  }

  // Grade contínua (item 13): 4 compassos por linha, acorde só
  // onde muda, número pequeno e um trechinho da letra.
  Widget _compassosTab() {
    final a = analysis;
    if (a == null) return _vazio('Analisando os compassos…');
    final compassos = <List<double>>[];
    for (var i = 0; i + 3 < a.beats.length; i += 4) {
      compassos.add(a.beats.sublist(i, i + 4));
    }
    final compassoAtual = _alvoCompasso;
    final linhas = (compassos.length + 3) ~/ 4;
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: _aoRolarCompassos,
          child: ListView.builder(
            controller: compassosScroll,
            scrollCacheExtent: const ScrollCacheExtent.pixels(20000),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            itemCount: linhas,
            itemBuilder: (_, linha) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var k = 0; k < 4; k++)
                      Expanded(
                        child: linha * 4 + k < compassos.length
                            ? _celulaCompasso(linha * 4 + k, compassos,
                                linha * 4 + k == compassoAtual)
                            : const SizedBox(),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
        if (!autoScrollCompassos)
          _botaoVoltarAoAtual(() {
            setState(() => autoScrollCompassos = true);
            _ultimoAlvoCompasso = _alvoCompasso;
            _rolarParaItem(
              _chavesCompassos,
              _alvoCompasso,
              autoScroll: true,
              arrastando: false,
              forcar: true,
            );
          }),
      ],
    );
  }

  Widget _celulaCompasso(
      int c, List<List<double>> compassos, bool atual) {
    final a = analysis!;
    final beats = compassos[c];
    final fim =
        c + 1 < compassos.length ? compassos[c + 1].first : a.duration;
    // acordes que entram neste compasso, sem repetir seguido
    final acordes = <String>[];
    for (final b in beats) {
      final nome = _acordeEm(b);
      if (nome.isNotEmpty && (acordes.isEmpty || acordes.last != nome)) {
        acordes.add(nome);
      }
    }
    final texto = letra
        .where((l) => l.inicio < fim && l.fim > beats.first)
        .map((l) => l.texto)
        .join(' ');
    return GestureDetector(
      onTap: () =>
          seekAll(Duration(milliseconds: (beats.first * 1000).round())),
      child: Container(
        key: _chaveDe(_chavesCompassos, c),
        height: 96,
        margin: const EdgeInsets.only(right: 6),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: atual
              ? destaque.withValues(alpha: 0.18)
              : superficie,
          borderRadius: BorderRadius.circular(10),
          border: atual ? Border.all(color: destaque) : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${c + 1}',
                style:
                    TextStyle(fontSize: 11, color: Colors.grey.shade500)),
            const SizedBox(height: 2),
            Text(
              acordes.isEmpty ? '·' : acordes.join(' '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.bold,
                color: atual ? Colors.white : destaque,
              ),
            ),
            if (texto.isNotEmpty)
              Expanded(
                child: Text(
                  texto,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11, color: Colors.grey.shade400),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _acordeEm(double tempo) {
    final a = analysis!;
    for (final s in a.segments) {
      if (tempo >= s.start - 0.05 && tempo < s.end) {
        // só mostra na casa onde o acorde entra
        return (tempo - s.start).abs() < 0.6 ? transposed(s) : '';
      }
    }
    return '';
  }

  static const _shapes = <String, String>{
    'C': 'x32010', 'Cm': 'x35543', 'C7': 'x32310', 'Cmaj7': 'x32000',
    'D': 'xx0232', 'Dm': 'xx0231', 'D7': 'xx0212', 'Dmaj7': 'xx0222',
    'E': '022100', 'Em': '022000', 'E7': '020100', 'Emaj7': '021100',
    'F': '133211', 'Fm': '133111', 'F7': '131211', 'Fmaj7': 'xx3210',
    'G': '320003', 'Gm': '355333', 'G7': '320001', 'Gmaj7': '320002',
    'A': 'x02220', 'Am': 'x02210', 'A7': 'x02020', 'Amaj7': 'x02120',
    'B': 'x24442', 'Bm': 'x24432', 'B7': 'x21202', 'Bmaj7': 'x24342',
    'C#': 'x46664', 'C#m': 'x46654', 'D#': 'x68886', 'D#m': 'x68876',
    'F#': '244322', 'F#m': '244222', 'G#': '466544', 'G#m': '466444',
    'A#': 'x13331', 'A#m': 'x13321',
  };

  Widget _diagramasTab() {
    final a = analysis;
    if (a == null) return _vazio('Analisando os acordes…');
    final i = currentSegIndex;
    final atual = i >= 0 ? transposed(a.segments[i]) : '—';
    final proximo =
        i + 1 < a.segments.length ? transposed(a.segments[i + 1]) : '—';
    return Center(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _diagrama(atual, true),
          const SizedBox(width: 24),
          _diagrama(proximo, false),
        ],
      ),
    );
  }

  Widget _diagrama(String acorde, bool ativo) {
    final base = acorde.split('/').first;
    final shape = _shapes[base] ?? formaGerada(base);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(acorde,
            style: TextStyle(
                fontSize: 32,
                fontWeight: FontWeight.bold,
                color: ativo ? Colors.white : Colors.grey.shade500)),
        const SizedBox(height: 10),
        Container(
          width: 158,
          height: 200,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: ativo ? Colors.white : superficie,
            borderRadius: BorderRadius.circular(12),
          ),
          child: shape == null
              ? Center(
                  child: Text('sem diagrama',
                      style: TextStyle(
                          color: ativo ? Colors.black54 : Colors.grey)))
              : CustomPaint(painter: _FretPainter(shape, ativo)),
        ),
      ],
    );
  }

  Widget _vazio(String texto) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(texto,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16)),
        ),
      );

  Widget _transporte() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
      child: Column(
        children: [
          Slider(
            value: duration.inMilliseconds == 0
                ? 0
                : (position.inMilliseconds / duration.inMilliseconds)
                    .clamp(0, 1),
            onChanged: (v) => seekAll(Duration(
                milliseconds: (v * duration.inMilliseconds).round())),
          ),
          Row(
            children: [
              Text(fmt(position),
                  style: TextStyle(color: Colors.grey.shade400)),
              const Spacer(),
              Text('-${fmt(duration - position)}',
                  style: TextStyle(color: Colors.grey.shade400)),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // metrônomo em 1 toque (item 8): toque liga/desliga
              // mostrando o BPM; segurar abre os ajustes
              GestureDetector(
                onTap: () {
                  setState(() => metroOn = !metroOn);
                  _ligarMetro();
                },
                onLongPress: _metroSheet,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: metroOn
                        ? destaque.withValues(alpha: 0.25)
                        : superficie,
                    borderRadius: BorderRadius.circular(24),
                    border:
                        metroOn ? Border.all(color: destaque) : null,
                  ),
                  alignment: Alignment.center,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.timer,
                          size: 20,
                          color: metroOn ? destaque : Colors.white),
                      const SizedBox(width: 6),
                      Text('Metrônomo ${metroBpm.round()}',
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color:
                                  metroOn ? destaque : Colors.white)),
                    ],
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.fast_rewind, size: 34),
                onPressed: () => seekAll(position - const Duration(seconds: 10)),
              ),
              IconButton(
                icon: Icon(playing ? Icons.pause : Icons.play_arrow,
                    size: 46),
                onPressed: togglePlay,
              ),
              IconButton(
                icon: const Icon(Icons.fast_forward, size: 34),
                onPressed: () => seekAll(position + const Duration(seconds: 10)),
              ),
              // transpor num lugar só, mostrando o tom (item 9)
              OutlinedButton(
                onPressed: _tomSheet,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24)),
                ),
                child: Text(
                  analysis == null
                      ? 'Tom'
                      : 'Tom ${nomeTomTransposto(analysis!.keyName, transpose).split(' ').first}'
                          '${transpose == 0 ? '' : ' (${transpose > 0 ? '+' : ''}$transpose)'}',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ],
          ),
          const Center(
            child: Text('Segure o metrônomo pra ajustar',
                style: TextStyle(fontSize: 11, color: Colors.grey)),
          ),
        ],
      ),
    );
  }

  Widget _barraAbas() {
    const abas = [
      (Icons.tune, 'Mixer'),
      (Icons.lyrics, 'Cifra'),
      (Icons.grid_view, 'Compassos'),
      (Icons.piano, 'Diagramas'),
    ];
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 2, 16, 12),
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: superficie,
        borderRadius: BorderRadius.circular(28),
      ),
      child: Row(
        children: [
          for (var i = 0; i < abas.length; i++)
            Expanded(
              child: GestureDetector(
                onTap: () => setState(() {
                  tab = i;
                  // entrar na aba confere o scroll já no próximo
                  // tick, mesmo se o item atual não mudou
                  _ultimoAlvoCifra = -9999;
                  _ultimoAlvoCompasso = -9999;
                }),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: tab == i
                        ? destaque.withValues(alpha: 0.25)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(abas[i].$1,
                          color: tab == i ? destaque : Colors.grey),
                      Text(abas[i].$2,
                          style: TextStyle(
                              fontSize: 11,
                              color: tab == i ? destaque : Colors.grey)),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ---------- tom e metronomo ----------

  void _tomSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: superficie,
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) => Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Mudar o tom (cifra e som)',
                  style:
                      TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    icon: const Icon(Icons.remove, size: 34),
                    onPressed: transpose <= -transposeMax
                        ? null
                        : () {
                            setState(() =>
                                transpose = clampTranspose(transpose - 1));
                            setSheet(() {});
                            applyAudio();
                            salvarMeta();
                          },
                  ),
                  Expanded(
                    child: Text(
                      descricaoTom(analysis?.keyName, transpose),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 19, fontWeight: FontWeight.w600),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.add, size: 34),
                    onPressed: transpose >= transposeMax
                        ? null
                        : () {
                            setState(() =>
                                transpose = clampTranspose(transpose + 1));
                            setSheet(() {});
                            applyAudio();
                            salvarMeta();
                          },
                  ),
                ],
              ),
              if (transpose != 0)
                TextButton(
                  onPressed: () {
                    setState(() => transpose = 0);
                    setSheet(() {});
                    applyAudio();
                    salvarMeta();
                  },
                  child: const Text('Voltar ao tom original'),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _metroSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: superficie,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text('Metrônomo',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold)),
                    const Spacer(),
                    Switch(
                      value: metroOn,
                      onChanged: (v) {
                        setState(() => metroOn = v);
                        setSheet(() {});
                        _ligarMetro();
                      },
                    ),
                  ],
                ),
                Row(
                  children: [
                    const Text('Volume do clique'),
                    Expanded(
                      child: Slider(
                        value: metroVolume,
                        onChanged: (v) {
                          setState(() => metroVolume = v);
                          setSheet(() {});
                          applyVolumes();
                        },
                      ),
                    ),
                  ],
                ),
                const Text('Ouvir o clique'),
                const SizedBox(height: 8),
                Row(
                  children: [
                    for (final (rotulo, pan) in [
                      ('Nos dois lados', 0.0),
                      ('Só esquerdo', -1.0),
                      ('Só direito', 1.0),
                    ])
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: _opcaoBtn(rotulo, metroPan == pan, () {
                            setState(() => metroPan = pan);
                            setSheet(() {});
                            _ligarMetro();
                          }),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                const Text('Clique'),
                const SizedBox(height: 8),
                Row(
                  children: [
                    for (final (rotulo, valor) in [
                      ('Metade das batidas', 0.5),
                      ('Em toda batida', 1.0),
                      ('Dobro', 2.0),
                    ])
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: _opcaoBtn(rotulo, subdiv == valor, () {
                            setState(() => subdiv = valor);
                            setSheet(() {});
                            _ligarMetro();
                          }),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.remove, size: 30),
                      onPressed: () {
                        setState(
                            () => metroBpm = (metroBpm - 1).clamp(40, 220));
                        setSheet(() {});
                        applyAudio();
                        _ligarMetro();
                      },
                    ),
                    Container(
                      width: 84,
                      height: 84,
                      decoration: const BoxDecoration(
                          color: Colors.white, shape: BoxShape.circle),
                      alignment: Alignment.center,
                      child: Text('${metroBpm.round()}',
                          style: const TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.bold,
                              color: Colors.black)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.add, size: 30),
                      onPressed: () {
                        setState(
                            () => metroBpm = (metroBpm + 1).clamp(40, 220));
                        setSheet(() {});
                        applyAudio();
                        _ligarMetro();
                      },
                    ),
                  ],
                ),
                const Center(child: Text('batidas por minuto (BPM)')),
                const SizedBox(height: 8),
                const Text(
                  'O clique segue as batidas da música. '
                  'Mudar o BPM muda a velocidade dela junto.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13),
                ),
                Center(
                  child: TextButton(
                    onPressed: () {
                      setState(
                          () => metroBpm = bpmOriginal.roundToDouble());
                      setSheet(() {});
                      applyAudio();
                      _ligarMetro();
                    },
                    child: const Text('Voltar ao andamento original'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Metronomo = trilha de clique pre-renderizada nas batidas reais,
  // tocando sincronizada ao transporte (play/pausa/seek/loop/
  // velocidade acompanham porque e mais uma trilha). Antes cada
  // clique era seek(0)+play num player: o ExoPlayer atrasa dezenas
  // de ms de forma variavel, e o clique saia fora do tempo mesmo
  // com a grade certa.
  Future<void> _ligarMetro() async {
    final a = analysis;
    if (!metroOn || a == null || a.beats.isEmpty) {
      // desligado: sincronizador pausa o clique (não decodifica)
      applyVolumes();
      return;
    }
    final chave =
        '${projeto?.id}-${a.beats.length}-${a.beats.first}-$subdiv-$metroPan-${a.downbeat}';
    if (chave != _cliqueChave) {
      _cliqueChave = chave;
      _cliquePronto = false;
      applyVolumes(); // pausa clique velho enquanto renderiza
      final bytes = await compute(
        (args) => renderTrilhaClique(args.$1, args.$2,
            subdiv: args.$3, pan: args.$4, downbeat: args.$5),
        (a.beats, a.duration, subdiv, metroPan, a.downbeat),
      );
      final docs = await getApplicationDocumentsDirectory();
      final caminho = '${docs.path}/trilha-clique.wav';
      await File(caminho).writeAsBytes(bytes);
      await clickPlayer.setFilePath(caminho);
      _cliquePronto = true;
    }
    // entra sincronizado: seek pra posição atual + play se tocando
    _ultimaSelecao = '';
    applyVolumes();
    applyAudio();
  }

}

class _FretPainter extends CustomPainter {
  _FretPainter(this.shape, this.active);
  final String shape;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final cor = active ? Colors.black : Colors.grey.shade300;
    final linha = Paint()
      ..color = cor
      ..strokeWidth = 1.6;
    final w = size.width - 28;
    final h = size.height - 18;
    const margemX = 14.0;
    final topo = h * 0.14;
    final passoX = w / 5;
    final passoY = (h - topo) / 5;
    // casas e cordas
    for (var i = 0; i < 6; i++) {
      canvas.drawLine(
          Offset(margemX + i * passoX, topo), Offset(margemX + i * passoX, h), linha);
    }
    for (var i = 0; i < 6; i++) {
      canvas.drawLine(Offset(margemX, topo + i * passoY),
          Offset(margemX + w, topo + i * passoY), linha);
    }
    final texto = TextPainter(textDirection: TextDirection.ltr);
    const cordas = ['E', 'A', 'D', 'G', 'B', 'e'];
    for (var i = 0; i < 6; i++) {
      final ch = i < shape.length ? shape[i] : 'x';
      if (ch == 'x' || ch == '0') {
        texto.text = TextSpan(
            text: ch == 'x' ? '×' : '○',
            style: TextStyle(color: cor, fontSize: 15));
        texto.layout();
        texto.paint(
            canvas, Offset(margemX + i * passoX - texto.width / 2, topo - 22));
      } else {
        final casa = int.parse(ch);
        final centro =
            Offset(margemX + i * passoX, topo + (casa - 0.5) * passoY);
        canvas.drawCircle(
            centro, 11, Paint()..color = cor);
      }
      texto.text = TextSpan(
          text: cordas[i],
          style: TextStyle(color: cor, fontSize: 11));
      texto.layout();
      texto.paint(canvas, Offset(margemX + i * passoX - texto.width / 2, h + 2));
    }
  }

  @override
  bool shouldRepaint(_FretPainter old) =>
      old.shape != shape || old.active != active;
}
