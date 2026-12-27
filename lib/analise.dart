import 'dart:math';
import 'dart:typed_data';

// Núcleo de análise portado da versão web (mesmo algoritmo):
// croma + envelope de ataques -> BPM, batidas, acordes por batida e tom.
const noteNames = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];
const notePt = ['Dó', 'Dó#', 'Ré', 'Ré#', 'Mi', 'Fá', 'Fá#', 'Sol', 'Sol#', 'Lá', 'Lá#', 'Si'];

class ChordSeg {
  ChordSeg(this.start, this.end, this.chord, this.root, this.suffix,
      this.confidence, this.bassPc, this.bassShare);
  double start, end;
  String chord;
  int root;
  String suffix;
  double confidence;
  int bassPc;
  double bassShare;
  String get display {
    if (bassShare >= 0.6 && bassPc != root) {
      final rel = (bassPc - root) % 12;
      if (rel == 3 || rel == 4 || rel == 7) return '$chord/${noteNames[bassPc]}';
    }
    return chord;
  }
}

class Analysis {
  Analysis(this.duration, this.bpm, this.beats, this.segments, this.keyName,
      this.keyShort,
      {this.downbeat = 0});
  double duration, bpm;
  List<double> beats;
  // indice da batida que e o tempo 1 do compasso (0..3)
  int downbeat;
  List<ChordSeg> segments;
  String keyName, keyShort;
}

const _types = [
  ('', [0, 4, 7], 0.0),
  ('m', [0, 3, 7], 0.0),
  ('7', [0, 4, 7, 10], 0.055),
  ('maj7', [0, 4, 7, 11], 0.055),
  ('m7', [0, 3, 7, 10], 0.055),
  ('sus4', [0, 5, 7], 0.05),
  ('dim', [0, 3, 6], 0.05),
];

void _fft(Float64List re, Float64List im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      var t = re[i]; re[i] = re[j]; re[j] = t;
      t = im[i]; im[i] = im[j]; im[j] = t;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = -2 * pi / len, wr = cos(ang), wi = sin(ang);
    for (var i = 0; i < n; i += len) {
      var cwr = 1.0, cwi = 0.0;
      for (var k = 0; k < len ~/ 2; k++) {
        final ur = re[i + k], ui = im[i + k];
        final vr = re[i + k + len ~/ 2] * cwr - im[i + k + len ~/ 2] * cwi;
        final vi = re[i + k + len ~/ 2] * cwi + im[i + k + len ~/ 2] * cwr;
        re[i + k] = ur + vr;
        im[i + k] = ui + vi;
        re[i + k + len ~/ 2] = ur - vr;
        im[i + k + len ~/ 2] = ui - vi;
        final nwr = cwr * wr - cwi * wi;
        cwi = cwr * wi + cwi * wr;
        cwr = nwr;
      }
    }
  }
}

/// Rastreia as batidas no envelope de ataques: caminho de maior soma de
/// ataques com penalidade por intervalo longe do período esperado.
/// Devolve tempos em segundos, refinados por interpolação parabólica
/// (o salto do envelope é ~46 ms; sem refino o clique erra até 23 ms).
List<double> _gradeBatidas(
    Float32List onsetEnv, double hopTime, double beatDur, double duration) {
  final n = onsetEnv.length;
  final periodo = beatDur / hopTime; // em quadros do envelope
  if (n < 8 || periodo < 2) return [0];
  var maximo = 0.0;
  for (final v in onsetEnv) {
    if (v > maximo) maximo = v;
  }
  if (maximo <= 0) return [0];
  final env = Float64List(n);
  for (var i = 0; i < n; i++) {
    env[i] = onsetEnv[i] / maximo;
  }
  const peso = 60.0; // rigidez: 20 perseguia o dedilhado (intervalo oscilando +-8%)
  final lo = max(1, (periodo * 0.6).floor());
  final hi = max(lo + 1, (periodo * 1.45).ceil());
  final score = Float64List(n);
  final back = Int32List(n);
  for (var i = 0; i < n; i++) {
    var melhor = 0.0; // começar uma sequência nova aqui
    var melhorJ = -1;
    final j0 = max(0, i - hi);
    for (var j = j0; j <= i - lo; j++) {
      final pen = peso * pow(log((i - j) / periodo), 2);
      final v = score[j] - pen;
      if (v > melhor) {
        melhor = v;
        melhorJ = j;
      }
    }
    score[i] = env[i] + melhor;
    back[i] = melhorJ;
  }
  // termina na melhor pontuação do trecho final (evita cauda fraca)
  final inicioFim = max(0, n - (2 * periodo).ceil());
  var fim = inicioFim;
  for (var i = inicioFim; i < n; i++) {
    if (score[i] > score[fim]) fim = i;
  }
  final quadros = <int>[];
  var i = fim;
  while (i >= 0) {
    quadros.add(i);
    i = back[i];
  }
  final beats = <double>[];
  for (final q in quadros.reversed) {
    var desloc = 0.0;
    if (q > 0 && q < n - 1) {
      final denom = env[q - 1] - 2 * env[q] + env[q + 1];
      if (denom < 0) {
        desloc = (0.5 * (env[q - 1] - env[q + 1]) / denom).clamp(-1, 1);
      }
    }
    final t = (q + desloc) * hopTime;
    if (t >= 0 && t < duration) beats.add(t);
  }
  if (beats.isEmpty) beats.add(0);
  // completa o começo se a primeira batida detectada veio tarde
  while (beats[0] - beatDur >= -0.06) {
    beats.insert(0, max(0.0, beats[0] - beatDur));
  }
  return beats;
}

Analysis analyzeSamples(Float32List samples, int sampleRate) {
  final duration = samples.length / sampleRate;
  final frameSize = sampleRate > 30000 ? 8192 : 4096;
  final hop = frameSize ~/ 2;
  final hopTime = hop / sampleRate;
  final frames = max(1, (samples.length - frameSize) ~/ hop);
  final chroma = Float32List(frames * 12);
  final bass = Float32List(frames * 12);
  final window = Float32List(frameSize);
  for (var i = 0; i < frameSize; i++) {
    window[i] = 0.5 - 0.5 * cos(2 * pi * i / (frameSize - 1));
  }
  final re = Float64List(frameSize), im = Float64List(frameSize);
  for (var f = 0; f < frames; f++) {
    final start = f * hop;
    for (var i = 0; i < frameSize; i++) {
      re[i] = samples[start + i] * window[i];
      im[i] = 0;
    }
    _fft(re, im);
    for (var k = 1; k < frameSize ~/ 2; k++) {
      final freq = k * sampleRate / frameSize;
      if (freq < 50 || freq > 2500) continue;
      final m = sqrt(re[k] * re[k] + im[k] * im[k]);
      final midi = 69 + 12 * (log(freq / 440) / ln2);
      final pc = ((midi.round() % 12) + 12) % 12;
      final w = sqrt(m) / (1 + freq / 450);
      chroma[f * 12 + pc] += w;
      if (freq < 260) bass[f * 12 + pc] += w;
    }
  }
  // envelope de ataques
  const onsetHop = 512; // salto 23ms: fase do clique erra metade
  final onsetHopTime = onsetHop / sampleRate;
  final onsetFrames = max(1, samples.length ~/ onsetHop);
  final onsetEnv = Float32List(onsetFrames);
  var prevEnv = 0.0;
  for (var i = 0; i < onsetFrames; i++) {
    var e = 0.0;
    final start = i * onsetHop;
    for (var j = 1; j < onsetHop && start + j < samples.length; j++) {
      final d = samples[start + j] - samples[start + j - 1];
      e += d * d;
    }
    final env = sqrt(e / onsetHop);
    onsetEnv[i] = max(0.0, log(1 + env * 60) - log(1 + prevEnv * 60));
    prevEnv = env;
  }
  var mean = 0.0;
  for (final v in onsetEnv) {
    mean += v;
  }
  mean /= onsetFrames;
  for (var i = 0; i < onsetFrames; i++) {
    onsetEnv[i] = max(0.0, onsetEnv[i] - mean);
  }
  double autocorr(double lag) {
    if (lag < 1 || lag >= onsetFrames - 1) return 0;
    final l = lag.floor(), frac = lag - l;
    var s = 0.0;
    for (var i = 0; i + l + 1 < onsetFrames; i++) {
      s += onsetEnv[i] * (onsetEnv[i + l] * (1 - frac) + onsetEnv[i + l + 1] * frac);
    }
    return s / (onsetFrames - l - 1);
  }

  var bestBpm = 100.0, bestScore = -1.0;
  for (var bpm = 40.0; bpm <= 200; bpm += 0.25) {
    final lag = (60 / bpm) / onsetHopTime;
    final prior = exp(-pow(log(bpm / 100) / ln2, 2) * 1.2);
    final score =
        (autocorr(lag) + 0.4 * autocorr(lag * 2) + 0.25 * autocorr(lag / 2)) *
            prior;
    if (score > bestScore) {
      bestScore = score;
      bestBpm = bpm;
    }
  }
  // Grade de batidas por programação dinâmica (estilo Ellis): cada batida
  // cai num ataque real da música, com o intervalo perto do período do
  // BPM. Grade fixa (offset + período) deriva quando o BPM estimado erra
  // por 0,5: em 3 min o clique sai quase 1 s da batida. Aqui a grade
  // acompanha a música batida a batida, e o metrônomo clica nela.
  var bpm = bestBpm;
  final beatDur = 60 / bpm;
  final beats = _gradeBatidas(onsetEnv, onsetHopTime, beatDur, duration);
  if (beats.length >= 4) {
    final intervalos = <double>[
      for (var i = 1; i < beats.length; i++) beats[i] - beats[i - 1]
    ]..sort();
    // média aparada: a mediana quantiza no salto do envelope (~46 ms)
    final corte = intervalos.length ~/ 10;
    final miolo = intervalos.sublist(corte, intervalos.length - corte);
    final medio = miolo.reduce((a, b) => a + b) / miolo.length;
    if (medio > 0.2 && medio < 2) bpm = 60 / medio;
  }
  // acordes por batida
  final states = <(int, String, List<int>, double, String)>[];
  for (var root = 0; root < 12; root++) {
    for (final t in _types) {
      states.add((root, t.$1, t.$2, t.$3, noteNames[root] + t.$1));
    }
  }
  final units = <(double, double)>[];
  for (var b = 0; b < beats.length; b++) {
    units.add((b == 0 ? 0.0 : beats[b],
        b + 1 < beats.length ? beats[b + 1] : duration));
  }
  final beatChroma = <Float64List>[], beatBass = <Float64List>[];
  for (var b = 0; b < units.length; b++) {
    final c = Float64List(12), bs = Float64List(12);
    final f0 = max(0, ((units[b].$1 + 0.04) / hopTime).floor());
    final f1 = min(frames, (units[b].$2 / hopTime).ceil());
    for (var f = f0; f < f1; f++) {
      for (var pc = 0; pc < 12; pc++) {
        c[pc] += chroma[f * 12 + pc];
        bs[pc] += bass[f * 12 + pc];
      }
    }
    beatChroma.add(c);
    beatBass.add(bs);
  }
  double emission(int b, (int, String, List<int>, double, String) st) {
    final c = Float64List(12);
    var cn = 0.0;
    for (var i = 0; i < 12; i++) {
      c[i] = beatChroma[b][i] * beatChroma[b][i];
      cn += c[i] * c[i];
    }
    cn = sqrt(cn);
    if (cn == 0) cn = 1;
    final tmpl = Float64List(12);
    for (var i = 0; i < st.$3.length; i++) {
      tmpl[(st.$1 + st.$3[i]) % 12] = i == 0 ? 1.2 : (i == 1 ? 1.0 : 0.75);
    }
    var tn = 0.0, dot = 0.0;
    for (var pc = 0; pc < 12; pc++) {
      tn += tmpl[pc] * tmpl[pc];
      dot += c[pc] * tmpl[pc];
    }
    tn = sqrt(tn);
    var bn = 0.0;
    final bs = Float64List(12);
    for (var i = 0; i < 12; i++) {
      bs[i] = beatBass[b][i] * beatBass[b][i];
      bn += bs[i];
    }
    if (bn == 0) bn = 1;
    return dot / (cn * tn) + 0.14 * (bs[st.$1] / bn) - st.$4;
  }

  final sCount = states.length, bCount = units.length;
  const change = 0.12;
  var dp = Float64List(sCount);
  for (var s = 0; s < sCount; s++) {
    dp[s] = emission(0, states[s]);
  }
  final back = <Int16List>[];
  for (var b = 1; b < bCount; b++) {
    final ndp = Float64List(sCount);
    final bk = Int16List(sCount);
    var bestPrev = 0;
    for (var s = 1; s < sCount; s++) {
      if (dp[s] > dp[bestPrev]) bestPrev = s;
    }
    for (var s = 0; s < sCount; s++) {
      final stay = dp[s], ch = dp[bestPrev] - change;
      if (stay >= ch) {
        ndp[s] = stay + emission(b, states[s]);
        bk[s] = s;
      } else {
        ndp[s] = ch + emission(b, states[s]);
        bk[s] = bestPrev;
      }
    }
    back.add(bk);
    dp = ndp;
  }
  var last = 0;
  for (var s = 1; s < sCount; s++) {
    if (dp[s] > dp[last]) last = s;
  }
  final chosen = List.filled(bCount, 0);
  chosen[bCount - 1] = last;
  for (var b = bCount - 1; b > 0; b--) {
    chosen[b - 1] = back[b - 1][chosen[b]];
  }
  final segments = <ChordSeg>[];
  final confSums = <double>[], beatCounts = <int>[], bassCountsList = <List<int>>[];
  for (var b = 0; b < bCount; b++) {
    final st = states[chosen[b]];
    var top = -9.0, second = -9.0;
    for (var s = 0; s < sCount; s++) {
      final e = emission(b, states[s]);
      if (e > top) {
        second = top;
        top = e;
      } else if (e > second) {
        second = e;
      }
    }
    final conf = max(0.0, min(1.0, (top - second) * 10));
    var bassPc = st.$1, bassBest = -1.0;
    for (var pc = 0; pc < 12; pc++) {
      if (beatBass[b][pc] > bassBest) {
        bassBest = beatBass[b][pc];
        bassPc = pc;
      }
    }
    if (segments.isNotEmpty && segments.last.chord == st.$5) {
      segments.last.end = units[b].$2;
      confSums[confSums.length - 1] += conf;
      beatCounts[beatCounts.length - 1]++;
      bassCountsList.last[bassPc]++;
    } else {
      segments.add(ChordSeg(units[b].$1, units[b].$2, st.$5, st.$1, st.$2, 0,
          st.$1, 0));
      confSums.add(conf);
      beatCounts.add(1);
      final bc = List.filled(12, 0);
      bc[bassPc] = 1;
      bassCountsList.add(bc);
    }
  }
  for (var i = 0; i < segments.length; i++) {
    segments[i].confidence = confSums[i] / beatCounts[i];
    var bp = segments[i].root, bc = -1;
    for (var pc = 0; pc < 12; pc++) {
      if (bassCountsList[i][pc] > bc) {
        bc = bassCountsList[i][pc];
        bp = pc;
      }
    }
    segments[i].bassPc = bp;
    segments[i].bassShare = bc / beatCounts[i];
  }
  // tom
  final total = Float64List(12);
  for (var f = 0; f < frames; f++) {
    for (var pc = 0; pc < 12; pc++) {
      total[pc] += chroma[f * 12 + pc];
    }
  }
  const maj = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88];
  const minP = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17];
  double corr(List<double> profile, int root) {
    var mt = 0.0, mp = 0.0;
    for (var i = 0; i < 12; i++) {
      mt += total[i];
      mp += profile[i];
    }
    mt /= 12;
    mp /= 12;
    var num = 0.0, dt = 0.0, dp2 = 0.0;
    for (var i = 0; i < 12; i++) {
      final a = total[(root + i) % 12] - mt, bb = profile[i] - mp;
      num += a * bb;
      dt += a * a;
      dp2 += bb * bb;
    }
    return num / sqrt(dt * dp2 == 0 ? 1 : dt * dp2);
  }

  final chordTime = <String, double>{};
  for (final seg in segments) {
    chordTime[seg.chord] = (chordTime[seg.chord] ?? 0) + (seg.end - seg.start);
  }
  var keyRoot = 0;
  var keyMode = 'maior';
  var keyScore = -9.0;
  for (var root = 0; root < 12; root++) {
    final first = segments.isEmpty ? '' : segments.first.chord;
    final lastCh = segments.isEmpty ? '' : segments.last.chord;
    final majScore = corr(maj, root) +
        0.15 * ((chordTime[noteNames[root]] ?? 0) / duration) +
        (first == noteNames[root] ? 0.04 : 0) +
        (lastCh == noteNames[root] ? 0.03 : 0);
    final minScore = corr(minP, root) +
        0.15 * ((chordTime['${noteNames[root]}m'] ?? 0) / duration) +
        (first == '${noteNames[root]}m' ? 0.04 : 0) +
        (lastCh == '${noteNames[root]}m' ? 0.03 : 0);
    if (majScore > keyScore) {
      keyScore = majScore;
      keyRoot = root;
      keyMode = 'maior';
    }
    if (minScore > keyScore) {
      keyScore = minScore;
      keyRoot = root;
      keyMode = 'menor';
    }
  }
  // tempo 1: deslocamento (0..3) com ataques mais fortes em media;
  // sem isso o acento caia numa batida qualquer e o clique parecia
  // fora do compasso mesmo com a grade certa
  var downbeat = 0;
  var melhorForca = -1.0;
  for (var d = 0; d < 4; d++) {
    var soma = 0.0;
    var conta = 0;
    for (var i = d; i < beats.length; i += 4) {
      final q = (beats[i] / onsetHopTime).round();
      if (q >= 0 && q < onsetEnv.length) {
        soma += onsetEnv[q];
        conta++;
      }
    }
    final forca = conta == 0 ? 0.0 : soma / conta;
    if (forca > melhorForca) {
      melhorForca = forca;
      downbeat = d;
    }
  }
  return Analysis(duration, bpm, beats, segments,
      '${notePt[keyRoot]} $keyMode',
      noteNames[keyRoot] + (keyMode == 'menor' ? 'm' : ''),
      downbeat: downbeat);
}
