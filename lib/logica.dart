// Lógica pura do Ouvir MP3 (sem Flutter): tom, grade de batidas do
// metrônomo, formatos/links e formas de acorde. Fica separada da tela
// para a bateria de testes provar o comportamento sem aparelho.
import 'dart:math';
import 'dart:typed_data';

import 'analise.dart';

/// Limite de transposição em semitons (acima disso o som fica estranho).
const transposeMax = 6;

int clampTranspose(int v) =>
    v < -transposeMax ? -transposeMax : (v > transposeMax ? transposeMax : v);

/// "Mi maior" +1 -> "Fá maior". Aceita o nome que a análise produz
/// ("Mi maior"/"Lá menor"); se não reconhecer, devolve o original.
String nomeTomTransposto(String keyName, int semitons) {
  final partes = keyName.trim().split(RegExp(r'\s+'));
  if (partes.length < 2) return keyName;
  final raiz = notePt.indexOf(partes[0]);
  if (raiz < 0) return keyName;
  final modo = partes.sublist(1).join(' ');
  final nova = ((raiz + semitons) % 12 + 12) % 12;
  return '${notePt[nova]} $modo';
}

/// Texto da folha de tom: "Mi maior → Fá maior (+1 semitom)".
String descricaoTom(String? keyName, int transpose) {
  if (transpose == 0) {
    return keyName == null ? 'Tom original' : '$keyName (original)';
  }
  final sinal = transpose > 0 ? '+' : '';
  final unidade = transpose.abs() == 1 ? 'semitom' : 'semitons';
  if (keyName == null) return '$sinal$transpose $unidade';
  return '$keyName → ${nomeTomTransposto(keyName, transpose)} '
      '($sinal$transpose $unidade)';
}

/// Um clique do metrônomo: índice da batida, subdivisão (0 = na batida)
/// e se é o tempo 1 do compasso (acento). O compasso é 4/4 a partir da
/// primeira batida detectada, igual à aba Compassos.
class Clique {
  Clique(this.batida, this.sub, this.acento);
  final int batida;
  final int sub;
  final bool acento;
}

/// Grade de batidas detectada na música (tempos em segundos da mídia).
/// O clique dispara quando a posição do play CRUZA o tempo da batida:
/// velocidade, pausa, seek e loop acompanham sozinhos, porque quem
/// manda é a posição na música, não um relógio solto.
class GradeBatidas {
  GradeBatidas(this.beats, {this.downbeat = 0});
  final List<double> beats;
  final int downbeat;

  /// Cliques com tempo em (de, ate] — o intervalo que a posição percorreu
  /// desde a última checagem. subdiv: 0.5 = uma batida sim outra não,
  /// 1 = toda batida, 2 = batida + meio tempo.
  List<Clique> cliquesEntre(double de, double ate, double subdiv) {
    if (ate <= de || beats.isEmpty) return const [];
    final cliques = <Clique>[];
    for (var i = 0; i < beats.length; i++) {
      final t = beats[i];
      if (t > ate && subdiv != 2) break;
      final passo = i + 1 < beats.length
          ? beats[i + 1] - t
          : (i > 0 ? t - beats[i - 1] : 0.5);
      final subs = subdiv == 2 ? const [0.0, 0.5] : const [0.0];
      for (var s = 0; s < subs.length; s++) {
        final quando = t + passo * subs[s];
        if (quando <= de || quando > ate) continue;
        if (subdiv == 0.5 && (i - downbeat) % 2 == 1) continue;
        cliques.add(Clique(i, s, s == 0 && (i - downbeat) % 4 == 0));
      }
      if (t > ate) break;
    }
    return cliques;
  }
}

const extensoesSuportadas = [
  'mp3',
  'wav',
  'flac',
  'm4a',
  'mp4',
  'mov',
  'wma',
  'ogg',
  'aac',
];

String extensaoDe(String caminhoOuUrl) {
  final limpo = caminhoOuUrl.split('?').first.split('#').first;
  final ponto = limpo.lastIndexOf('.');
  if (ponto < 0 || ponto == limpo.length - 1) return '';
  return limpo.substring(ponto + 1).toLowerCase();
}

bool extensaoSuportada(String caminhoOuUrl) =>
    extensoesSuportadas.contains(extensaoDe(caminhoOuUrl));

/// Link direto válido: http(s) apontando para um arquivo de mídia
/// conhecido. Link de página (YouTube, SoundCloud...) não é arquivo
/// direto e é recusado aqui, com explicação na tela.
bool linkDiretoValido(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null || (u.scheme != 'http' && u.scheme != 'https')) return false;
  if (u.host.isEmpty) return false;
  return extensaoSuportada(u.path);
}

String nomeDoLink(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null || u.pathSegments.isEmpty) return 'Música do link';
  var nome = Uri.decodeComponent(u.pathSegments.last);
  nome = nome.replaceAll(
    RegExp(r'\.(mp3|wav|flac|m4a|mp4|mov|wma|ogg|aac)$', caseSensitive: false),
    '',
  );
  nome = nome.replaceAll(RegExp(r'[-_]+'), ' ').trim();
  return nome.isEmpty ? 'Música do link' : nome;
}

/// Forma de pestana gerada para qualquer acorde (Mi na 6ª corda ou
/// Lá na 5ª, a de casa mais baixa). Sempre 6 caracteres, um por corda.
String? formaGerada(String acorde) {
  final m = RegExp(
    r'^([A-G]#?)(m7b5|mMaj7|maj7|m7|m6|sus4|sus2|dim|aug|m|7|6)?$',
  ).firstMatch(acorde);
  if (m == null) return null;
  final raiz = noteNames.indexOf(m.group(1)!);
  if (raiz < 0) return null;
  final tipo = m.group(2) ?? '';
  final casaE = (raiz - 4 + 12) % 12;
  final casaA = (raiz - 9 + 12) % 12;
  String formaE(int c) => switch (tipo) {
    'm' => '$c${c + 2}${c + 2}$c$c$c',
    '7' => '$c${c + 2}$c${c + 1}$c$c',
    'm7' => '$c${c + 2}$c$c$c$c',
    'maj7' => '$c${c + 2}${c + 1}${c + 1}$c$c',
    'sus4' => '$c${c + 2}${c + 2}${c + 2}$c$c',
    'sus2' => '$c${c + 2}${c + 4}${c + 4}$c$c',
    'dim' => 'x${c + 1}${c + 2}$c${c + 1}x',
    'aug' => '$c${c + 3}${c + 2}${c + 1}${c + 1}$c',
    'm6' => '$c${c + 2}${c + 2}$c${c + 2}$c',
    '6' => '$c${c + 2}${c + 2}${c + 1}${c + 2}$c',
    'mMaj7' => '$c${c + 2}${c + 1}$c$c$c',
    'm7b5' => '$c${c + 1}$c$c${c + 3}$c',
    _ => '$c${c + 2}${c + 2}${c + 1}$c$c',
  };
  String formaA(int c) => switch (tipo) {
    'm' => 'x$c${c + 2}${c + 2}${c + 1}$c',
    '7' => 'x$c${c + 2}$c${c + 2}$c',
    'm7' => 'x$c${c + 2}$c${c + 1}$c',
    'maj7' => 'x$c${c + 2}${c + 1}${c + 2}$c',
    'sus4' => 'x$c${c + 2}${c + 2}${c + 3}$c',
    'sus2' => 'x$c${c + 2}${c + 2}$c$c',
    'dim' => 'x${c + 1}${c + 2}$c${c + 1}x',
    'aug' => 'x$c${c + 3}${c + 2}${c + 2}${c + 1}',
    'm6' => 'x$c${c + 2}${c + 2}${c + 1}${c + 2}',
    '6' => 'x$c${c + 2}${c + 2}${c + 2}${c + 2}',
    'mMaj7' => 'x$c${c + 2}${c + 1}${c + 1}$c',
    'm7b5' => 'x$c${c + 1}${c + 2}${c + 1}${c + 3}',
    _ => 'x$c${c + 2}${c + 2}${c + 2}$c',
  };
  final escolhida = casaE <= casaA ? formaE(casaE) : formaA(casaA);
  // na forma escolhida casa+4 <= 9: um dígito por corda
  return escolhida.length == 6 ? escolhida : null;
}

// ---------- cifra do motor BTC (nuvem) ----------
//
// O backend devolve cifra.json com rótulos Harte crus:
// {"motor":"btc","versao":1,"tempo_s":...,"segmentos":[
//   {"inicio":0.0,"fim":1.1,"acorde":"E"},{"acorde":"B:min7"}...]}
// Raiz sozinha ou raiz:qualidade; N/X = sem acorde. Aqui o rótulo vira
// o sufixo limpo que o resto do app já usa, e os segmentos são
// encaixados nas batidas detectadas no aparelho.

/// Qualidade Harte -> sufixo brasileiro exibido. minmaj7 vira mMaj7
/// (não simplificado pra m7: é outro acorde, e a forma Simplificada
/// da tela já reduz pra menor quando o usuário pede).
const qualidadesBtc = <String, String>{
  'maj': '',
  'min': 'm',
  '7': '7',
  'maj7': 'maj7',
  'min7': 'm7',
  'sus4': 'sus4',
  'sus2': 'sus2',
  'dim': 'dim',
  'dim7': 'dim',
  'hdim7': 'm7b5',
  'aug': 'aug',
  'min6': 'm6',
  'maj6': '6',
  'minmaj7': 'mMaj7',
};

const _raizPc = <String, int>{
  'C': 0,
  'C#': 1,
  'Db': 1,
  'D': 2,
  'D#': 3,
  'Eb': 3,
  'E': 4,
  'F': 5,
  'F#': 6,
  'Gb': 6,
  'G': 7,
  'G#': 8,
  'Ab': 8,
  'A': 9,
  'A#': 10,
  'Bb': 10,
  'B': 11,
  'Cb': 11,
  'Fb': 4,
  'E#': 5,
  'B#': 0,
};

/// Rótulo BTC -> (raiz em pitch class 0..11, sufixo limpo).
/// N/X (sem acorde), rótulo vazio ou qualidade desconhecida -> null.
(int, String)? rotuloBtc(String rotulo) {
  final r = rotulo.trim();
  if (r.isEmpty || r == 'N' || r == 'X') return null;
  final partes = r.split(':');
  if (partes.length > 2) return null;
  final raiz = _raizPc[partes[0]];
  if (raiz == null) return null;
  if (partes.length == 1) return (raiz, '');
  final sufixo = qualidadesBtc[partes[1]];
  if (sufixo == null) return null;
  return (raiz, sufixo);
}

/// Um segmento cru do cifra.json, antes do encaixe.
class SegmentoBtcBruto {
  SegmentoBtcBruto(this.inicio, this.fim, this.acorde);
  final double inicio, fim;
  final String acorde;
}

double _mediana(List<double> valores) {
  if (valores.isEmpty) return 0;
  final ordenados = [...valores]..sort();
  final meio = ordenados.length ~/ 2;
  return ordenados.length.isOdd
      ? ordenados[meio]
      : (ordenados[meio - 1] + ordenados[meio]) / 2;
}

/// Encaixa os segmentos do BTC na grade do aparelho:
/// - início de cada segmento vai pra batida mais próxima (se houver);
/// - N/X vira continuação do acorde anterior (no começo, do próximo);
/// - segmento curtíssimo (< 0,4 s ou < meia batida) funde no vizinho
///   (anterior; se for o primeiro, o próximo estica pra trás);
/// - iguais adjacentes fundem;
/// - cobertura de 0 até [duracao] sem buracos.
/// Sem nenhum acorde reconhecível devolve lista vazia (quem chama
/// mantém a cifra local). Confiança alta (0.9) e baixo = raiz, porque
/// o BTC não entrega baixo separado: bassShare 0 impede a exibição
/// inventar inversão (E/G#) que ninguém mediu.
List<ChordSeg> encaixarSegmentosBtc(
  List<SegmentoBtcBruto> brutos, {
  required double duracao,
  List<double> beats = const [],
}) {
  if (brutos.isEmpty) return const [];
  final ordenados = [...brutos]..sort((a, b) => a.inicio.compareTo(b.inicio));
  var fimTotal = duracao;
  if (fimTotal <= 0) {
    for (final s in ordenados) {
      if (s.fim > fimTotal) fimTotal = s.fim;
    }
  }
  if (fimTotal <= 0) return const [];

  // rótulo de cada um; N/X herda do anterior, e os do começo herdam
  // do primeiro acorde de verdade que aparecer
  final rotulos = [for (final s in ordenados) rotuloBtc(s.acorde)];
  (int, String)? anterior;
  for (var i = 0; i < rotulos.length; i++) {
    if (rotulos[i] != null) {
      anterior = rotulos[i];
    } else {
      rotulos[i] = anterior;
    }
  }
  (int, String)? proximo;
  for (var i = rotulos.length - 1; i >= 0; i--) {
    if (rotulos[i] != null) {
      proximo = rotulos[i];
    } else {
      rotulos[i] = proximo;
    }
  }
  if (rotulos.every((r) => r == null)) return const [];

  double snap(double t) {
    if (beats.isEmpty) return t;
    var melhor = beats.first;
    for (final b in beats) {
      if ((b - t).abs() < (melhor - t).abs()) melhor = b;
    }
    return melhor;
  }

  // inícios encaixados; o fim de cada um é o início do seguinte
  final inicios = <double>[];
  for (var i = 0; i < ordenados.length; i++) {
    var t = i == 0 ? 0.0 : snap(ordenados[i].inicio);
    if (t < 0) t = 0;
    if (t > fimTotal) t = fimTotal;
    inicios.add(t);
  }
  var segmentos = <ChordSeg>[
    for (var i = 0; i < ordenados.length; i++)
      ChordSeg(
        inicios[i],
        i + 1 < ordenados.length ? inicios[i + 1] : fimTotal,
        noteNames[rotulos[i]!.$1] + rotulos[i]!.$2,
        rotulos[i]!.$1,
        rotulos[i]!.$2,
        0.9,
        rotulos[i]!.$1,
        0,
      ),
  ];
  // snap pode zerar/inverter um segmento (dois inícios na mesma
  // batida): ele some e o vizinho cobre o trecho
  segmentos = segmentos.where((s) => s.end > s.start).toList();
  if (segmentos.isEmpty) return const [];

  void fecharBuracos() {
    segmentos.first.start = 0;
    for (var i = 0; i + 1 < segmentos.length; i++) {
      segmentos[i].end = segmentos[i + 1].start;
    }
    segmentos.last.end = fimTotal;
  }

  void fundirIguais() {
    final fundidos = <ChordSeg>[];
    for (final s in segmentos) {
      if (fundidos.isNotEmpty &&
          fundidos.last.root == s.root &&
          fundidos.last.suffix == s.suffix) {
        fundidos.last.end = s.end;
      } else {
        fundidos.add(s);
      }
    }
    segmentos = fundidos;
  }

  fecharBuracos();
  fundirIguais();

  final intervalos = <double>[
    for (var i = 1; i < beats.length; i++)
      if (beats[i] > beats[i - 1]) beats[i] - beats[i - 1],
  ];
  final meiaBatida = _mediana(intervalos) / 2;
  final minimo = meiaBatida > 0.4 ? meiaBatida : 0.4;
  while (segmentos.length > 1) {
    var pior = -1;
    var menor = double.infinity;
    for (var i = 0; i < segmentos.length; i++) {
      final dur = segmentos[i].end - segmentos[i].start;
      if (dur < minimo && dur < menor) {
        menor = dur;
        pior = i;
      }
    }
    if (pior < 0) break;
    // funde no vizinho: o anterior estica; se é o primeiro, o
    // próximo estica pra trás até o começo
    if (pior == 0) {
      segmentos[1].start = segmentos[0].start;
    } else {
      segmentos[pior - 1].end = segmentos[pior].end;
    }
    segmentos.removeAt(pior);
    fecharBuracos();
    fundirIguais();
  }
  fecharBuracos();
  return segmentos;
}

/// Lê o cifra.json do contrato e já devolve os segmentos encaixados.
/// [duracao] é a duração que o app conhece (a do áudio); se vier 0,
/// usa o tempo_s do próprio arquivo.
List<ChordSeg> segmentosBtcDeJson(
  Map<String, dynamic> json, {
  double duracao = 0,
  List<double> beats = const [],
}) {
  final lista = json['segmentos'];
  if (lista is! List) return const [];
  final brutos = <SegmentoBtcBruto>[];
  var fimAnterior = 0.0;
  for (var i = 0; i < lista.length; i++) {
    final s = lista[i];
    if (s is! Map) continue;
    // sem início declarado, começa onde o anterior terminou
    final inicio = (s['inicio'] as num?)?.toDouble() ?? fimAnterior;
    var fim = (s['fim'] as num?)?.toDouble() ?? 0;
    if (fim <= inicio) {
      // sem fim válido: até o próximo início, se houver
      fim = inicio;
      for (var j = i + 1; j < lista.length; j++) {
        final prox = lista[j];
        if (prox is Map && prox['inicio'] is num) {
          fim = (prox['inicio'] as num).toDouble();
          break;
        }
      }
    }
    brutos.add(SegmentoBtcBruto(inicio, fim, s['acorde'] as String? ?? 'N'));
    if (fim > fimAnterior) fimAnterior = fim;
  }
  final tempoS = (json['tempo_s'] as num?)?.toDouble() ?? 0;
  return encaixarSegmentosBtc(
    brutos,
    duracao: duracao > 0 ? duracao : tempoS,
    beats: beats,
  );
}

/// Família do acorde pra dupla conferência: maior (tríade maior, 7,
/// maj7, 6, sus, aug) ou menor (m, m7, dim, m7b5, m6, mMaj7).
String familiaAcorde(String sufixo) => switch (sufixo) {
  'm' || 'm7' || 'dim' || 'm7b5' || 'm6' || 'mMaj7' => 'menor',
  _ => 'maior',
};

/// Dupla conferência local: cada segmento exibido (BTC) é comparado
/// com o segmento do motor do aparelho que mais sobrepõe no tempo.
/// Concorda se mesma raiz e mesma família. Devolve o mapa que a tela
/// já renderiza (índice -> {'concorda': bool, 'local': nome}).
/// Sem segmentos locais, mapa vazio (nada pra conferir).
Map<int, Map<String, dynamic>> conferirSegmentos(
  List<ChordSeg> exibidos,
  List<ChordSeg> locais,
) {
  if (exibidos.isEmpty || locais.isEmpty) return const {};
  final resultado = <int, Map<String, dynamic>>{};
  for (var i = 0; i < exibidos.length; i++) {
    final seg = exibidos[i];
    ChordSeg? melhor;
    var maiorSobreposicao = 0.0;
    for (final local in locais) {
      final ini = seg.start > local.start ? seg.start : local.start;
      final fim = seg.end < local.end ? seg.end : local.end;
      final sobre = fim - ini;
      if (sobre > maiorSobreposicao) {
        maiorSobreposicao = sobre;
        melhor = local;
      }
    }
    if (melhor == null) continue;
    resultado[i] = {
      'concorda':
          melhor.root == seg.root &&
          familiaAcorde(melhor.suffix) == familiaAcorde(seg.suffix),
      'local': melhor.chord,
    };
  }
  return resultado;
}

// ---------- scroll sincronizado ----------

/// Decide se a lista deve rolar até o item atual. Só rola com o
/// auto-scroll ligado, sem o dedo arrastando, e se o item estiver
/// fora da área confortável da tela (entre 15% e 75% da altura da
/// área visível): item já bem visível não gera salto a cada batida.
/// Posições em coordenadas globais (topo do item e da área visível).
bool deveRolar({
  required bool autoScroll,
  required bool arrastando,
  required double topoItem,
  required double alturaItem,
  required double topoViewport,
  required double alturaViewport,
}) {
  if (!autoScroll || arrastando || alturaViewport <= 0) return false;
  final confortavelTopo = topoViewport + alturaViewport * 0.15;
  final confortavelFim = topoViewport + alturaViewport * 0.75;
  return topoItem < confortavelTopo || topoItem + alturaItem > confortavelFim;
}


/// Renderiza a trilha de clique inteira (WAV estereo 44,1 kHz) com um
/// clique exatamente no tempo de cada batida. Ela toca como mais uma
/// trilha sincronizada ao transporte — sem seek+play por clique, que
/// no ExoPlayer atrasa dezenas de ms de forma variavel e era o que
/// fazia o metronomo parecer fora do tempo mesmo com a grade certa.
Uint8List renderTrilhaClique(List<double> beats, double duracao,
    {double subdiv = 1, double pan = 0, int downbeat = 0}) {
  const taxa = 44100;
  final frames = max(1, (duracao * taxa).ceil());
  final pcm = Int16List(frames * 2);
  final volL = pan > 0 ? 1 - pan : 1.0;
  final volR = pan < 0 ? 1 + pan : 1.0;
  void clique(double tempo, double frequencia, double amplitude) {
    final inicio = (tempo * taxa).round();
    const amostras = 2205; // 50 ms
    for (var i = 0; i < amostras; i++) {
      final pos = inicio + i;
      if (pos < 0 || pos >= frames) continue;
      final env = exp(-i / 500);
      final v = sin(2 * pi * frequencia * i / taxa) * env * amplitude;
      pcm[pos * 2] = (pcm[pos * 2] + v * volL * 30000).round().clamp(-32768, 32767);
      pcm[pos * 2 + 1] =
          (pcm[pos * 2 + 1] + v * volR * 30000).round().clamp(-32768, 32767);
    }
  }

  final grade = GradeBatidas(beats, downbeat: downbeat);
  for (final c in grade.cliquesEntre(-1, duracao + 1, subdiv)) {
    final passo = c.batida + 1 < beats.length
        ? beats[c.batida + 1] - beats[c.batida]
        : 0.5;
    final tempo = beats[c.batida] + (c.sub == 1 ? passo / 2 : 0);
    if (c.acento) {
      clique(tempo, 2600, 1.0);
    } else if (c.sub == 1) {
      clique(tempo, 1200, 0.45);
    } else {
      clique(tempo, 1800, 0.8);
    }
  }
  final b = BytesBuilder();
  void str(String s) => b.add(s.codeUnits);
  void u32(int v) => b.add(
      (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
  void u16(int v) => b.add(
      (ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
  str('RIFF');
  u32(36 + frames * 4);
  str('WAVEfmt ');
  u32(16);
  u16(1);
  u16(2);
  u32(taxa);
  u32(taxa * 4);
  u16(4);
  u16(16);
  str('data');
  u32(frames * 4);
  b.add(pcm.buffer.asUint8List());
  return b.toBytes();
}

// ---------- quais players podem tocar (áudio picotando) ----------
//
// Causa do picote no POCO (v0.20): togglePlay/seekAll/applyAudio
// ligavam TODOS os players ao mesmo tempo — original + 9 trilhas +
// 8 extras + clique = até 19 ExoPlayers decodificando, mesmo
// mutados, fora do solo ou nem prontos, cada um com pitch/velocidade.
// Trilha mutada com volume 0 continua decodificando e comendo CPU.
// A regra agora: só toca quem está audível E pronto. Quem sai do
// audível pausa; quem volta entra com seek pra posição atual.
// Esta seleção é pura pra bateria provar sem aparelho.

/// Resultado da seleção: quem pode estar tocando agora.
class SelecaoAudivel {
  SelecaoAudivel(this.trilhas, this.extras, this.original, this.clique);
  final List<bool> trilhas;
  final List<bool> extras;
  final bool original;
  final bool clique;

  int get total =>
      trilhas.where((b) => b).length +
      extras.where((b) => b).length +
      (original ? 1 : 0) +
      (clique ? 1 : 0);

  /// Assinatura pra tela saber se a seleção mudou (volume mexendo
  /// sem cruzar o zero não muda a assinatura: nada de seek à toa).
  String get chave =>
      '${trilhas.map((b) => b ? 1 : 0).join()}|'
      '${extras.map((b) => b ? 1 : 0).join()}|'
      '${original ? 1 : 0}${clique ? 1 : 0}';
}

/// Quem é audível agora:
/// - trilha: pronta, sem mudo, volume > 0 e (sem solo ativo ou ela
///   é o solo). No modo "ouvir original", nenhuma trilha toca.
/// - extra (pad, 2ª voz...): pronto, sem mudo, volume > 0 e sem
///   solo ativo (solo é "só isto"). Extra recém-gerado nasce com
///   volume 0: não toca até o usuário subir.
/// - original: antes de chegar a 1ª trilha (enquanto separa, é ele
///   que toca) ou no modo "ouvir original". Com trilha pronta ele
///   pausa — tocar junto dobraria o som e gastaria um decodificador.
/// - clique do metrônomo: só com metrônomo ligado e trilha de
///   clique já renderizada/carregada.
SelecaoAudivel selecionarAudiveis({
  required List<bool> trilhasProntas,
  required List<bool> trilhasMutadas,
  required List<bool> trilhasSolo,
  required List<double> trilhasVolumes,
  required List<bool> extrasProntos,
  required List<bool> extrasMutados,
  required List<double> extrasVolumes,
  required bool originalPronto,
  required bool ouvirOriginal,
  required bool metronomoLigado,
  required bool cliquePronto,
}) {
  final temSolo = trilhasSolo.any((s) => s);
  final temTrilhaPronta = trilhasProntas.any((p) => p);
  return SelecaoAudivel(
    [
      for (var i = 0; i < trilhasProntas.length; i++)
        !ouvirOriginal &&
            trilhasProntas[i] &&
            !trilhasMutadas[i] &&
            trilhasVolumes[i] > 0.001 &&
            (!temSolo || trilhasSolo[i]),
    ],
    [
      for (var i = 0; i < extrasProntos.length; i++)
        !ouvirOriginal &&
            !temSolo &&
            extrasProntos[i] &&
            !extrasMutados[i] &&
            extrasVolumes[i] > 0.001,
    ],
    originalPronto && (ouvirOriginal || !temTrilhaPronta),
    metronomoLigado && cliquePronto,
  );
}

// ---------- modos de separação em linguagem de uso ----------

/// Nome do modo como o usuário pensa ("pra quê"), não pela trilha.
/// Mesmo nome no app e na PWA.
String nomeModoSeparacao(String modo) => switch (modo) {
  'voz-violao' => 'Pra cantar junto (karaokê)',
  'voz-cordas' => 'Pra tocar viola/violão junto',
  'banda' => 'Banda completa',
  _ => 'Pra tocar viola/violão junto',
};

String descricaoModoSeparacao(String modo) => switch (modo) {
  'voz-violao' =>
    'A voz separada do acompanhamento · 2 trilhas, o mais rápido',
  'voz-cordas' =>
    'Voz + cordas (violão e viola juntos) + resto da banda · rápido',
  'banda' =>
    'Estudar cada instrumento: voz, bateria, baixo, guitarra, '
        'piano e outros · mais lento',
  _ => '',
};

// ---------- demonstração "ver como fica" ----------
//
// Música curtinha sintetizada no aparelho (sem nuvem, sem arquivo
// no APK): progressão Am–F–C–G a 120 BPM, já "separada" em voz
// (melodia), cordas (acordes) e resto (baixo + chocalho). É um
// exemplo rotulado, pra pessoa ver o resultado antes de mandar a
// música de verdade.

const demoDuracao = 16.0;
const demoBpm = 120.0;

/// Acordes da demo por compasso: (raiz pc, sufixo, notas do acorde
/// em MIDI, nota do baixo em MIDI).
const _demoAcordes = <(int, String, List<int>, int)>[
  (9, 'm', [57, 60, 64], 45), // Am
  (5, '', [53, 57, 60], 41), // F
  (0, '', [55, 60, 64], 48), // C
  (7, '', [55, 59, 62], 43), // G
  (9, 'm', [57, 60, 64], 45),
  (5, '', [53, 57, 60], 41),
  (0, '', [55, 60, 64], 48),
  (7, '', [55, 59, 62], 43),
];

/// Melodia da "voz", uma nota por batida (32 batidas).
const _demoMelodia = [
  69, 72, 76, 72, 69, 72, 77, 72, //
  72, 76, 79, 76, 74, 71, 74, 79, //
  76, 72, 69, 72, 77, 72, 69, 65, //
  72, 76, 72, 67, 71, 74, 71, 67,
];

const demoLetra = <(double, double, String)>[
  (0, 4, 'Vem cantar comigo esta canção'),
  (4, 8, 'Toca a viola, bate o coração'),
  (8, 12, 'Se a voz sumir, é o karaokê'),
  (12, 16, 'E a cifra mostra onde pôr a mão'),
];

double _freqMidi(int midi) =>
    440 * pow(2, (midi - 69) / 12).toDouble();

/// WAV mono 22.050 Hz da parte pedida: 'original' (tudo junto),
/// 'voz', 'cordas' ou 'resto'. As três trilhas somam o original.
Uint8List gerarWavDemo(String parte) {
  const taxa = 22050;
  final frames = (demoDuracao * taxa).round();
  final mix = Float64List(frames);
  void nota(int midi, double inicio, double duracao, double amplitude,
      {double harmonico = 0.25}) {
    final f = _freqMidi(midi);
    final ini = (inicio * taxa).round();
    final n = (duracao * taxa).round();
    for (var i = 0; i < n; i++) {
      final pos = ini + i;
      if (pos < 0 || pos >= frames) continue;
      final t = i / taxa;
      // ataque curto + decaimento: soa como nota tocada, sem clique
      final env = min(1.0, i / (0.01 * taxa)) * exp(-t * 2.2);
      mix[pos] += amplitude *
          env *
          (sin(2 * pi * f * t) + harmonico * sin(4 * pi * f * t));
    }
  }

  final querVoz = parte == 'original' || parte == 'voz';
  final querCordas = parte == 'original' || parte == 'cordas';
  final querResto = parte == 'original' || parte == 'resto';
  for (var compasso = 0; compasso < 8; compasso++) {
    final acorde = _demoAcordes[compasso];
    final base = compasso * 2.0;
    for (var batida = 0; batida < 4; batida++) {
      final t = base + batida * 0.5;
      if (querVoz) {
        nota(_demoMelodia[compasso * 4 + batida], t, 0.48, 0.30,
            harmonico: 0.15);
      }
      if (querCordas) {
        for (final n in acorde.$3) {
          nota(n, t, 0.5, 0.13);
        }
      }
      if (querResto) {
        if (batida % 2 == 0) nota(acorde.$4, t, 0.45, 0.32, harmonico: 0.1);
        // chocalho: ruído curto determinístico na batida
        final ini = (t * taxa).round();
        var semente = 12345 + compasso * 4 + batida;
        for (var i = 0; i < 900; i++) {
          final pos = ini + i;
          if (pos >= frames) break;
          semente = (semente * 1103515245 + 12345) & 0x7fffffff;
          mix[pos] +=
              ((semente / 0x7fffffff) * 2 - 1) * 0.05 * exp(-i / 220);
        }
      }
    }
  }
  final pcm = Int16List(frames);
  for (var i = 0; i < frames; i++) {
    pcm[i] = (mix[i].clamp(-1.0, 1.0) * 30000).round();
  }
  final b = BytesBuilder();
  void str(String s) => b.add(s.codeUnits);
  void u32(int v) => b.add(
      (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
  void u16(int v) => b.add(
      (ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
  str('RIFF');
  u32(36 + frames * 2);
  str('WAVEfmt ');
  u32(16);
  u16(1); // PCM
  u16(1); // mono
  u32(taxa);
  u32(taxa * 2);
  u16(2);
  u16(16);
  str('data');
  u32(frames * 2);
  b.add(pcm.buffer.asUint8List());
  return b.toBytes();
}

/// Segmentos de acorde da demo (um por compasso), prontos pra tela.
List<ChordSeg> segmentosDemo() => [
      for (var i = 0; i < _demoAcordes.length; i++)
        ChordSeg(
          i * 2.0,
          i * 2.0 + 2.0,
          noteNames[_demoAcordes[i].$1] + _demoAcordes[i].$2,
          _demoAcordes[i].$1,
          _demoAcordes[i].$2,
          1.0,
          _demoAcordes[i].$1,
          0,
        ),
    ];

List<double> batidasDemo() =>
    [for (var i = 0; i < 32; i++) i * 0.5];
