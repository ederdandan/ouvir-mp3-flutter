import 'package:flutter_test/flutter_test.dart';
import 'package:ouvir_mp3_separador/main.dart';

void main() {
  test('presets entregam trilhas conhecidas, voz sempre primeiro', () {
    for (final e in modosSeparacao.entries) {
      expect(e.value.first, 'voz', reason: e.key);
      for (final nome in e.value) {
        expect(stemFiles, contains(nome), reason: '${e.key}: $nome');
      }
    }
    expect(modosSeparacao['voz-violao']!.length, 2);
    expect(modosSeparacao['voz-cordas'], contains('cordas'));
    expect(modosSeparacao['banda']!.length, 6);
  });
}
