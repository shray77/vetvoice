import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/services/speech_service.dart';

/// Task 276: GigaAM диктует числа словами («четыреста килограмм»), а
/// парсеры веса/возраста/поголовья ждали цифры. Числительные
/// нормализуются до разбора.
void main() {
  group('Числительные словами', () {
    test('вес: «крс самка четыреста килограмм»', () {
      final r = VoiceInputParser.parse('крс самка четыреста килограмм амоксициллин');
      expect(r.weight, 400);
    });

    test('вес: «свинья сто килограмм»', () {
      expect(VoiceInputParser.parse('свинья сто килограмм').weight, 100);
    });

    test('вес: «двадцать пять килограмм»', () {
      expect(VoiceInputParser.parse('собака двадцать пять килограмм').weight, 25);
    });

    test('поголовье: «на три тысячи голов»', () {
      expect(VoiceInputParser.parse('крс триста килограмм на три тысячи голов').herdCount, 3000);
    });

    test('поголовье: «две тысячи пятьсот голов»', () {
      expect(VoiceInputParser.parse('стадо две тысячи пятьсот голов').herdCount, 2500);
    });

    test('смешанное: «двадцать килограмм» и цифры не ломаются', () {
      expect(VoiceInputParser.parse('кошка два килограмма').weight, 2);
      expect(VoiceInputParser.parse('кошка 2 кг').weight, 2);
    });

    test('обычный текст без числительных не меняется', () {
      final r = VoiceInputParser.parse('собака амоксициллин');
      expect(r.weight, isNull);
      expect(r.drugMatch, isNotNull);
    });
  });
}
