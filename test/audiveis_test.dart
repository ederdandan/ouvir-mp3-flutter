import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ouvir_mp3_separador/logica.dart';

// Seleção de players audíveis (correção do áudio picotando) +
// nomes de modo em linguagem de uso + demonstração sintetizada.
void main() {
  SelecaoAudivel sel({
    List<bool> prontas = const [true, true, true],
    List<bool> mutadas = const [false, false, false],
    List<bool> solo = const [false, false, false],
    List<double> volumes = const [0.8, 0.8, 0.8],
    List<bool> extrasProntos = const [true, true],
    List<bool> extrasMutados = const [false, false],
    List<double> extrasVolumes = const [0.0, 0.5],
    bool originalPronto = true,
    bool ouvirOriginal = false,
    bool metro = false,
    bool cliquePronto = false,
  }) =>
      selecionarAudiveis(
        trilhasProntas: prontas,
        trilhasMutadas: mutadas,
        trilhasSolo: solo,
        trilhasVolumes: volumes,
        extrasProntos: extrasProntos,
        extrasMutados: extrasMutados,
        extrasVolumes: extrasVolumes,
        originalPronto: originalPronto,
        ouvirOriginal: ouvirOriginal,
        metronomoLigado: metro,
        cliquePronto: cliquePronto,
      );

  test('mutada, volume zero e nao pronta nao tocam', () {
    final s = sel(
      prontas: const [true, true, false],
      mutadas: const [true, false, false],
      volumes: const [0.8, 0.0, 0.8],
    );
    expect(s.trilhas, [false, false, false]);
  });

  test('solo deixa so o solo (extras calam junto)', () {
    final s = sel(solo: const [false, true, false]);
    expect(s.trilhas, [false, true, false]);
    expect(s.extras, [false, false]);
  });

  test('extra com volume zero nao toca; subiu o volume, toca', () {
    expect(sel().extras, [false, true]);
    expect(sel(extrasVolumes: const [0.4, 0.5]).extras, [true, true]);
    expect(sel(extrasMutados: const [false, true]).extras, [false, false]);
  });

  test('original toca antes da 1a trilha e pausa depois dela', () {
    expect(
        sel(prontas: const [false, false, false]).original, isTrue);
    expect(sel().original, isFalse);
    expect(sel(originalPronto: false).original, isFalse);
  });

  test('ouvir original cala trilhas e extras', () {
    final s = sel(ouvirOriginal: true);
    expect(s.original, isTrue);
    expect(s.trilhas.every((b) => !b), isTrue);
    expect(s.extras.every((b) => !b), isTrue);
  });

  test('clique so com metronomo ligado E clique pronto', () {
    expect(sel(metro: true, cliquePronto: true).clique, isTrue);
    expect(sel(metro: true).clique, isFalse);
    expect(sel(cliquePronto: true).clique, isFalse);
  });

  test('caso tipico voz-cordas: 3 decodificadores, nao 19', () {
    // voz+cordas+resto prontas, 8 extras gerados com volume 0,
    // metronomo desligado: so as 3 trilhas tocam
    final s = selecionarAudiveis(
      trilhasProntas: const [
        true, false, false, false, false, false, true, false, true
      ],
      trilhasMutadas: List.filled(9, false),
      trilhasSolo: List.filled(9, false),
      trilhasVolumes: List.filled(9, 0.8),
      extrasProntos: List.filled(8, true),
      extrasMutados: List.filled(8, false),
      extrasVolumes: List.filled(8, 0.0),
      originalPronto: true,
      ouvirOriginal: false,
      metronomoLigado: false,
      cliquePronto: true,
    );
    expect(s.total, 3);
  });

  test('karaoke: voz mutada sai, resto continua', () {
    final s = sel(mutadas: const [true, false, false]);
    expect(s.trilhas, [false, true, true]);
    expect(s.total, 3); // 2 trilhas + 1 extra audivel
  });

  test('chave muda so quando a selecao muda', () {
    expect(sel().chave, sel(volumes: const [0.5, 0.9, 0.2]).chave);
    expect(sel().chave,
        isNot(sel(mutadas: const [true, false, false]).chave));
  });

  test('modos em linguagem de uso', () {
    expect(nomeModoSeparacao('voz-violao'),
        'Pra cantar junto (karaokê)');
    expect(nomeModoSeparacao('voz-cordas'),
        'Pra tocar viola/violão junto');
    expect(nomeModoSeparacao('banda'), 'Banda completa');
    expect(descricaoModoSeparacao('banda'), contains('cada instrumento'));
  });

  test('demo: WAV valido, duracao certa e trilhas com som', () {
    for (final parte in ['original', 'voz', 'cordas', 'resto']) {
      final wav = gerarWavDemo(parte);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      final dados = ByteData.sublistView(wav);
      expect(dados.getUint32(24, Endian.little), 22050);
      final frames = (wav.length - 44) ~/ 2;
      expect(frames / 22050, closeTo(demoDuracao, 0.01));
      var pico = 0;
      for (var i = 44; i + 1 < wav.length; i += 2) {
        final v = dados.getInt16(i, Endian.little).abs();
        if (v > pico) pico = v;
      }
      expect(pico, greaterThan(3000), reason: '$parte sem som');
      expect(pico, lessThanOrEqualTo(30000));
    }
    final segs = segmentosDemo();
    expect(segs.map((s) => s.chord).toList(),
        ['Am', 'F', 'C', 'G', 'Am', 'F', 'C', 'G']);
    expect(batidasDemo().length, 32);
    expect(batidasDemo().last, 15.5);
  });
}
