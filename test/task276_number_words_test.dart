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

    test('дроби: точка/запятая/целых', () {
      expect(
          VoiceInputParser.parse('собака пятнадцать точка пять килограмм').weight,
          15.5);
      expect(VoiceInputParser.parse('собака 15 запятая 5 кг').weight, 15.5);
      expect(VoiceInputParser.parse('собака 15 целых 5 кг').weight, 15.5);
    });

    test('дроби: половина и четверть', () {
      expect(
          VoiceInputParser.parse('кошка двенадцать с половиной килограмм').weight,
          12.5);
      expect(VoiceInputParser.parse('кошка пять с четвертью кг').weight, 5.25);
      expect(VoiceInputParser.parse('кошка 5 и четверть кг').weight, 5.25);
    });

    test('дроби: «N и M» и «N M»', () {
      expect(VoiceInputParser.parse('собака семнадцать и один').weight, 17.1);
      expect(VoiceInputParser.parse('собака 15 5 кг').weight, 15.5);
      expect(VoiceInputParser.parse('собака 15 5').weight, 15.5);
    });

    test('дроби: десятые и сотые', () {
      expect(VoiceInputParser.parse('собака 15 и 5 десятых кг').weight, 15.5);
      expect(VoiceInputParser.parse('собака 15 и 25 сотых кг').weight, 15.25);
    });

    test('счётные слова не склеиваются в дробь', () {
      final r = VoiceInputParser.parse('триста килограмм на 10 и 5 голов');
      expect(r.weight, 300);
      expect(r.herdCount, 5);
    });

    test('обычный текст без числительных не меняется', () {
      final r = VoiceInputParser.parse('собака амоксициллин');
      expect(r.weight, isNull);
      expect(r.drugMatch, isNotNull);
    });
  });
}
