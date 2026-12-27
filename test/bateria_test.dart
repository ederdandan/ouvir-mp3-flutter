// Mini bateria pedida pelo Eder (24/12): os pontos quebrados (ícone,
// tom, metrônomo) e os escondidos que a auditoria achou. Cada caso
// prova comportamento, não só contagem.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ouvir_mp3_separador/analise.dart';
import 'package:ouvir_mp3_separador/logica.dart';

void main() {
  testesMetronomo();
  // 1. Ícone: adaptive icon declarado e arte em todos os tamanhos.
  // (A conferência dentro do APK gerado é feita na entrega, com aapt.)
  test('1 icone adaptativo existe e nao e o do Flutter', () {
    const base = 'android/app/src/main/res';
    final xml = File('$base/mipmap-anydpi-v26/ic_launcher.xml');
    expect(xml.existsSync(), isTrue);
    expect(xml.readAsStringSync(), contains('adaptive-icon'));
    expect(xml.readAsStringSync(), contains('ic_launcher_foreground'));
    for (final pasta in [
      'mipmap-mdpi', 'mipmap-hdpi', 'mipmap-xhdpi',
      'mipmap-xxhdpi', 'mipmap-xxxhdpi',
    ]) {
      final f = File('$base/$pasta/ic_launcher.png');
      expect(f.existsSync(), isTrue, reason: pasta);
      expect(f.lengthSync(), greaterThan(200), reason: pasta);
    }
    final manifest =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('roundIcon'));
    expect(manifest, contains('android:label="Ouvir MP3"'));
  });

  // 2. Tom +1: Mi maior vira Fá maior, com o nome na descrição.
  test('2 tom +1 mostra o tom resultante', () {
    expect(nomeTomTransposto('Mi maior', 1), 'Fá maior');
    expect(descricaoTom('Mi maior', 1), 'Mi maior → Fá maior (+1 semitom)');
    expect(nomeTomTransposto('Lá menor', 3), 'Dó menor');
  });

  // 3. Tom -1 e volta ao original; limite de ±6 respeitado.
  test('3 tom -1, volta ao original e limite', () {
    expect(nomeTomTransposto('Mi maior', -1), 'Ré# maior');
    expect(descricaoTom('Mi maior', 0), 'Mi maior (original)');
    expect(clampTranspose(9), transposeMax);
    expect(clampTranspose(-9), -transposeMax);
    expect(descricaoTom('Sol maior', -2), 'Sol maior → Fá maior (-2 semitons)');
  });

  // 4. Metrônomo: clique só quando a posição cruza a batida, acento
  // no tempo 1, nada fora da grade.
  test('4 metronomo clica na grade, com acento no 1', () {
    final grade = GradeBatidas([0.37, 0.87, 1.37, 1.87, 2.37, 2.87]);
    // posição andando de 0,30 a 1,50: cruza 0,37 / 0,87 / 1,37
    final cliques = grade.cliquesEntre(0.30, 1.50, 1);
    expect(cliques.map((c) => c.batida), [0, 1, 2]);
    expect(cliques.first.acento, isTrue);
    expect(cliques[1].acento, isFalse);
    // entre batidas, silêncio
    expect(grade.cliquesEntre(0.40, 0.80, 1), isEmpty);
    // subdivisão 2x: meio tempo também clica, sem acento
    final sub = grade.cliquesEntre(0.30, 0.90, 2);
    expect(sub.map((c) => (c.batida, c.sub)), [(0, 0), (0, 1), (1, 0)]);
    expect(sub[1].acento, isFalse);
    // 0.5x: uma batida sim, outra não
    expect(grade.cliquesEntre(0, 3, 0.5).map((c) => c.batida), [0, 2, 4]);
  });

  // 5. Seek para trás / loop: a mesma batida clica de novo na repetição
  // (antes um id guardado impedia o segundo clique).
  test('5 loop e seek reclicam a mesma batida', () {
    final grade = GradeBatidas([1.0, 1.5, 2.0, 2.5]);
    final primeira = grade.cliquesEntre(0.9, 2.1, 1);
    final repeticao = grade.cliquesEntre(0.9, 2.1, 1); // loop voltou
    expect(primeira.map((c) => c.batida), [0, 1, 2]);
    expect(repeticao.map((c) => c.batida), [0, 1, 2]);
    // salto para trás não clica no caminho
    expect(grade.cliquesEntre(2.1, 0.9, 1), isEmpty);
  });

  // 6. Velocidade 0.5x: a posição anda metade; os cliques continuam
  // nos tempos de mídia das batidas (só demoram o dobro em relógio).
  test('6 velocidade nao tira o clique da batida', () {
    final grade = GradeBatidas([0.5, 1.0, 1.5, 2.0]);
    var pos = 0.0;
    final clicadas = <int>[];
    // 4 s de relógio a 0.5x = 2 s de música, checando a cada 20 ms
    for (var i = 0; i < 200; i++) {
      final nova = pos + 0.02 * 0.5;
      clicadas.addAll(grade.cliquesEntre(pos, nova, 1).map((c) => c.batida));
      pos = nova;
    }
    expect(pos, closeTo(2.0, 0.001));
    expect(clicadas, [0, 1, 2, 3]);
  });

  // 7. Análise em clique sintético de fase conhecida (120 BPM, primeira
  // batida em 0,37 s): BPM e fase têm de voltar certos.
  test('7 analise acha BPM e fase de batida sintetica', () {
    const sr = 22050;
    final s = Float32List(sr * 20);
    for (var b = 0; b < 40; b++) {
      final ini = ((0.37 + b * 0.5) * sr).round();
      for (var i = 0; i < 2000 && ini + i < s.length; i++) {
        s[ini + i] += sin(2 * pi * 180 * i / sr) * exp(-i / 300) * 0.9;
      }
      for (var i = 0; i < sr ~/ 2 && ini + i < s.length; i++) {
        s[ini + i] += 0.08 * sin(2 * pi * 164.8 * i / sr);
      }
    }
    final a = analyzeSamples(s, sr);
    expect(a.bpm, closeTo(120, 3), reason: 'bpm ${a.bpm}');
    var erro = 0.0;
    for (final t in a.beats) {
      final fase = (t - 0.37) % 0.5;
      erro += min(fase, 0.5 - fase);
    }
    erro = erro / a.beats.length * 1000;
    expect(erro, lessThan(60), reason: 'erro de fase ${erro}ms');
  });

  // 8. Link direto: arquivo sim, página de vídeo não (YouTube removido).
  test('8 link direto aceita arquivo e recusa pagina', () {
    expect(linkDiretoValido('https://exemplo.com/musica.mp3'), isTrue);
    expect(linkDiretoValido('https://exemplo.com/a/b.M4A?dl=1'), isTrue);
    expect(linkDiretoValido('https://youtu.be/IpcFQ0q7vnw'), isFalse);
    expect(linkDiretoValido('https://soundcloud.com/artista/faixa'), isFalse);
    expect(linkDiretoValido('musica.mp3'), isFalse);
    expect(nomeDoLink('https://exemplo.com/chora-viola.mp3'), 'chora viola');
  });

  // 9. Diagramas: forma gerada válida para todo acorde que a análise
  // pode emitir (6 cordas, um dígito ou x por corda).
  test('9 diagrama gerado valido para todos os acordes', () {
    for (final raiz in noteNames) {
      for (final sufixo in ['', 'm', '7', 'maj7', 'm7', 'sus4', 'dim']) {
        final forma = formaGerada('$raiz$sufixo');
        expect(forma, isNotNull, reason: '$raiz$sufixo');
        expect(forma!.length, 6, reason: '$raiz$sufixo -> $forma');
        expect(RegExp(r'^[x0-9]{6}$').hasMatch(forma), isTrue,
            reason: '$raiz$sufixo -> $forma');
      }
    }
  });

  // 10. Formatos de importação: a lista que a tela promete é a que o
  // seletor aceita, incluindo o projeto .ouvirmp3 à parte.
  test('10 formatos prometidos sao os aceitos', () {
    for (final ext in ['mp3', 'wav', 'flac', 'm4a', 'mp4', 'mov', 'wma',
        'ogg', 'aac']) {
      expect(extensaoSuportada('musica.$ext'), isTrue, reason: ext);
      expect(extensaoSuportada('MUSICA.${ext.toUpperCase()}'), isTrue,
          reason: ext);
    }
    expect(extensaoSuportada('documento.pdf'), isFalse);
    expect(extensaoSuportada('sem-extensao'), isFalse);
  });
}

void testesMetronomo() {
  test('trilha de clique: picos exatamente nas batidas', () {
    final beats = [0.5, 1.1, 1.7, 2.3, 2.9];
    final wav = renderTrilhaClique(beats, 3.5, downbeat: 1);
    final pcm = Int16List.view(wav.buffer, 44);
    int picoEm(double t) {
      var m = 0;
      final c = (t * 44100).round();
      for (var i = c; i < c + 2205; i++) {
        if (pcm[i * 2].abs() > m) m = pcm[i * 2].abs();
      }
      return m;
    }

    for (final b in beats) {
      expect(picoEm(b), greaterThan(10000), reason: 'clique em $b');
    }
    // silencio entre batidas
    expect(picoEm(0.8), lessThan(100));
    // acento (tempo 1 = batida 1) mais forte que as outras
    expect(picoEm(1.1), greaterThan(picoEm(0.5)));
  });

  test('subdivisao 2 clica no meio tempo; 0,5 pula batida sim nao', () {
    final beats = [0.0, 1.0, 2.0, 3.0];
    final grade = GradeBatidas(beats, downbeat: 0);
    expect(grade.cliquesEntre(-1, 4, 2).length, 8);
    expect(grade.cliquesEntre(-1, 4, 0.5).map((c) => c.batida), [0, 2]);
    expect(
        grade.cliquesEntre(-1, 4, 1).where((c) => c.acento).single.batida, 0);
  });
}
