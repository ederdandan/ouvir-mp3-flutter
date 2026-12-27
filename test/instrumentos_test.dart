import 'package:flutter_test/flutter_test.dart';
import 'package:ouvir_mp3_separador/main.dart';

void main() {
  test('basica 4 faixas e voz+instrumental', () {
    expect(separacaoBasica['Vocais, Bateria, Baixo, Outros'],
        ['voz', 'bateria', 'baixo', 'outros']);
    expect(separacaoBasica['Vocais + Instrumental'],
        ['voz', 'acompanhamento']);
  });
  test('toda escolha so usa ids validos de trilha', () {
    for (final inst in separacaoBasica.values) {
      expect(inst.every(stemFiles.contains), isTrue);
      expect(inst.toSet().length, inst.length);
    }
    expect(instrumentosPersonalizados.keys.every(stemFiles.contains),
        isTrue);
    expect(instrumentosPersonalizados.keys, contains('cordas'));
  });
}
