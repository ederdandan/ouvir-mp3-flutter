// Lógica pura do Ouvir MP3 (sem Flutter): tom, grade de batidas do
// metrônomo, formatos/links e formas de acorde. Fica separada da tela
// para a bateria de testes provar o comportamento sem aparelho.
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
  GradeBatidas(this.beats);
  final List<double> beats;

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
        if (subdiv == 0.5 && i % 2 == 1) continue;
        cliques.add(Clique(i, s, s == 0 && i % 4 == 0));
      }
      if (t > ate) break;
    }
    return cliques;
  }
}

const extensoesSuportadas = [
  'mp3', 'wav', 'flac', 'm4a', 'mp4', 'mov', 'wma', 'ogg', 'aac',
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
      RegExp(r'\.(mp3|wav|flac|m4a|mp4|mov|wma|ogg|aac)$',
          caseSensitive: false),
      '');
  nome = nome.replaceAll(RegExp(r'[-_]+'), ' ').trim();
  return nome.isEmpty ? 'Música do link' : nome;
}

/// Forma de pestana gerada para qualquer acorde (Mi na 6ª corda ou
/// Lá na 5ª, a de casa mais baixa). Sempre 6 caracteres, um por corda.
String? formaGerada(String acorde) {
  final m =
      RegExp(r'^([A-G]#?)(m7|maj7|m|7|sus4|dim)?$').firstMatch(acorde);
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
        'dim' => 'x${c + 1}${c + 2}$c${c + 1}x',
        _ => '$c${c + 2}${c + 2}${c + 1}$c$c',
      };
  String formaA(int c) => switch (tipo) {
        'm' => 'x$c${c + 2}${c + 2}${c + 1}$c',
        '7' => 'x$c${c + 2}$c${c + 2}$c',
        'm7' => 'x$c${c + 2}$c${c + 1}$c',
        'maj7' => 'x$c${c + 2}${c + 1}${c + 2}$c',
        'sus4' => 'x$c${c + 2}${c + 2}${c + 3}$c',
        'dim' => 'x${c + 1}${c + 2}$c${c + 1}x',
        _ => 'x$c${c + 2}${c + 2}${c + 2}$c',
      };
  final escolhida = casaE <= casaA ? formaE(casaE) : formaA(casaA);
  // casa escolhida é sempre <= 5, então casa+3 <= 8: um dígito por corda
  return escolhida.length == 6 ? escolhida : null;
}
