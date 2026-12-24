// Cifra do motor BTC (nuvem) + scroll sincronizado: mapeamento de
// rótulos Harte, encaixe nas batidas, dupla conferência local e a
// decisão pura de rolar. Tudo lógica pura, sem aparelho.
import 'package:flutter_test/flutter_test.dart';
import 'package:ouvir_mp3_separador/analise.dart';
import 'package:ouvir_mp3_separador/logica.dart';

ChordSeg seg(double ini, double fim, String acorde, int raiz, String sufixo) =>
    ChordSeg(ini, fim, acorde, raiz, sufixo, 0.5, raiz, 0);

void main() {
  test('mapeia todas as qualidades do BTC pro sufixo brasileiro', () {
    const esperado = {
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
    for (final e in esperado.entries) {
      expect(rotuloBtc('A:${e.key}'), (9, e.value), reason: e.key);
    }
    // raiz sozinha é maior; sustenido e bemol caem no pitch class
    expect(rotuloBtc('E'), (4, ''));
    expect(rotuloBtc('B:min7'), (11, 'm7'));
    expect(rotuloBtc('C#'), (1, ''));
    expect(rotuloBtc('Bb:min'), (10, 'm'));
    expect(rotuloBtc('Eb:maj7'), (3, 'maj7'));
    expect(rotuloBtc('F#:hdim7'), (6, 'm7b5'));
  });

  test('N/X e rotulo invalido viram sem acorde', () {
    expect(rotuloBtc('N'), isNull);
    expect(rotuloBtc('X'), isNull);
    expect(rotuloBtc(''), isNull);
    expect(rotuloBtc('H'), isNull);
    expect(rotuloBtc('A:desconhecida'), isNull);
  });

  test('encaixa o inicio de cada segmento na batida mais proxima', () {
    final segmentos = encaixarSegmentosBtc(
      [
        SegmentoBtcBruto(0, 1.1, 'E'),
        SegmentoBtcBruto(1.1, 2.6, 'B:min7'),
        SegmentoBtcBruto(2.6, 4, 'A'),
      ],
      duracao: 4,
      beats: [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4],
    );
    expect(segmentos.map((s) => s.chord), ['E', 'Bm7', 'A']);
    expect(segmentos.map((s) => s.start), [0, 1, 2.5]);
    expect(segmentos.map((s) => s.end), [1, 2.5, 4]);
    // confiança alta e baixo = raiz sem inversão inventada
    expect(segmentos.first.confidence, 0.9);
    expect(segmentos.first.bassPc, segmentos.first.root);
    expect(segmentos.first.bassShare, 0);
  });

  test('segmento curtissimo funde no vizinho', () {
    // 0,3 s no meio: o anterior estica por cima dele
    final meio = encaixarSegmentosBtc(
      [
        SegmentoBtcBruto(0, 2, 'E'),
        SegmentoBtcBruto(2, 2.3, 'F#'),
        SegmentoBtcBruto(2.3, 4, 'A'),
      ],
      duracao: 4,
    );
    expect(meio.map((s) => (s.chord, s.start, s.end)),
        [('E', 0.0, 2.3), ('A', 2.3, 4.0)]);
    // curtíssimo no começo: o próximo estica pra trás até o zero
    final comeco = encaixarSegmentosBtc(
      [
        SegmentoBtcBruto(0, 0.3, 'F#'),
        SegmentoBtcBruto(0.3, 4, 'E'),
      ],
      duracao: 4,
    );
    expect(comeco.map((s) => (s.chord, s.start, s.end)),
        [('E', 0.0, 4.0)]);
  });

  test('curto por meia batida tambem funde, mesmo acima de 0,4s', () {
    // batida de 1,2 s: meia batida = 0,6 s; o Bm final de 0,5 s some
    final segmentos = encaixarSegmentosBtc(
      [
        SegmentoBtcBruto(0, 2.4, 'E'),
        SegmentoBtcBruto(2.4, 2.9, 'B:min'),
      ],
      duracao: 2.9,
      beats: [0, 1.2, 2.4],
    );
    expect(segmentos.map((s) => (s.chord, s.start, s.end)),
        [('E', 0.0, 2.9)]);
  });

  test('N/X vira continuacao e iguais adjacentes fundem', () {
    final segmentos = encaixarSegmentosBtc(
      [
        SegmentoBtcBruto(0, 1, 'N'),
        SegmentoBtcBruto(1, 2, 'E'),
        SegmentoBtcBruto(2, 3, 'X'),
        SegmentoBtcBruto(3, 4, 'E:maj'),
        SegmentoBtcBruto(4, 5, 'A'),
      ],
      duracao: 5,
    );
    // N do começo herda do próximo; X herda do anterior; E+E funde
    expect(segmentos.map((s) => (s.chord, s.start, s.end)),
        [('E', 0.0, 4.0), ('A', 4.0, 5.0)]);
  });

  test('cobertura de 0 ate a duracao, sem buracos', () {
    final segmentos = encaixarSegmentosBtc(
      [
        SegmentoBtcBruto(0.5, 1, 'E'),
        SegmentoBtcBruto(3, 3.5, 'A'),
      ],
      duracao: 4,
    );
    expect(segmentos.first.start, 0);
    expect(segmentos.last.end, 4);
    for (var i = 0; i + 1 < segmentos.length; i++) {
      expect(segmentos[i].end, segmentos[i + 1].start);
    }
    // só N/X: nada reconhecível, quem chama mantém a cifra local
    expect(
      encaixarSegmentosBtc([SegmentoBtcBruto(0, 4, 'N')], duracao: 4),
      isEmpty,
    );
  });

  test('le o cifra.json do contrato', () {
    final segmentos = segmentosBtcDeJson(
      {
        'motor': 'btc',
        'versao': 1,
        'tempo_s': 4.0,
        'segmentos': [
          {'inicio': 0.0, 'fim': 1.1, 'acorde': 'E'},
          {'acorde': 'B:min7'},
        ],
      },
      beats: [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4],
    );
    expect(segmentos.map((s) => s.chord), ['E', 'Bm7']);
    expect(segmentos.first.start, 0);
    expect(segmentos.last.end, 4);
  });

  test('conferencia concorda por raiz e familia, discorda do resto', () {
    final exibidos = [
      seg(0, 2, 'E', 4, ''),
      seg(2, 4, 'Bm7', 11, 'm7'),
      seg(4, 6, 'A', 9, ''),
    ];
    final locais = [
      seg(0, 2, 'E7', 4, '7'), // mesma raiz, família maior: concorda
      seg(2, 4, 'B', 11, ''), // mesma raiz, família trocada: discorda
      seg(4, 6, 'C', 0, ''), // raiz diferente: discorda
    ];
    final conf = conferirSegmentos(exibidos, locais);
    expect(conf[0]!['concorda'], isTrue);
    expect(conf[0]!['local'], 'E7');
    expect(conf[1]!['concorda'], isFalse);
    expect(conf[2]!['concorda'], isFalse);
  });

  test('conferencia usa o local que mais sobrepoe', () {
    final conf = conferirSegmentos(
      [seg(0, 4, 'E', 4, '')],
      [seg(0, 1, 'A', 9, ''), seg(1, 4, 'Emaj7', 4, 'maj7')],
    );
    expect(conf[0]!['concorda'], isTrue);
    expect(conf[0]!['local'], 'Emaj7');
    // famílias: sus/6 são maior; dim/m7b5 são menor
    expect(familiaAcorde('sus4'), 'maior');
    expect(familiaAcorde('6'), 'maior');
    expect(familiaAcorde('dim'), 'menor');
    expect(familiaAcorde('m7b5'), 'menor');
    // sem local guardado, nada pra conferir
    expect(conferirSegmentos([seg(0, 4, 'E', 4, '')], []), isEmpty);
  });

  test('deveRolar so fora da area confortavel, sem dedo na tela', () {
    bool rolar({
      bool auto = true,
      bool arrastando = false,
      double topoItem = 300,
      double alturaItem = 50,
    }) =>
        deveRolar(
          autoScroll: auto,
          arrastando: arrastando,
          topoItem: topoItem,
          alturaItem: alturaItem,
          topoViewport: 100,
          alturaViewport: 600,
        );
    // área confortável: 190..550; item bem visível não gera salto
    expect(rolar(), isFalse);
    expect(rolar(topoItem: 600), isTrue); // abaixo da área
    expect(rolar(topoItem: 120), isTrue); // acima da área
    expect(rolar(topoItem: 520), isTrue); // estoura o fim confortável
    expect(rolar(auto: false, topoItem: 600), isFalse);
    expect(rolar(arrastando: true, topoItem: 600), isFalse);
  });

  test('diagrama gerado pros sufixos novos do motor novo', () {
    for (final raiz in noteNames) {
      for (final sufixo in ['sus2', 'm7b5', 'aug', 'm6', '6', 'mMaj7']) {
        final forma = formaGerada('$raiz$sufixo');
        expect(forma, isNotNull, reason: '$raiz$sufixo');
        expect(forma!.length, 6, reason: '$raiz$sufixo -> $forma');
        expect(RegExp(r'^[x0-9]{6}$').hasMatch(forma), isTrue,
            reason: '$raiz$sufixo -> $forma');
      }
    }
  });
}
