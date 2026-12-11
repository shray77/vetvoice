import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/models/drug.dart';
import 'package:vetvoice_ai/services/speech_service.dart';

/// Task 280: голосовой контекст.
///  - беременность/лактация из фразы;
///  - fuzzy-подбор препарата не выбирает по общему короткому слову
///    («гранула макс» → «Энростин макс», «амоксицилин» → вакцина).
void main() {
  group('Период беременности и лактация', () {
    test('беременна / стельная → беременность', () {
      expect(VoiceInputParser.parse('свинья беременна сто килограмм').pregnancy,
          PregnancyPeriod.mid);
      expect(VoiceInputParser.parse('корова стельная').pregnancy,
          PregnancyPeriod.mid);
    });

    test('лактирующая → лактация', () {
      expect(VoiceInputParser.parse('кошка лактирующая').pregnancy,
          PregnancyPeriod.lactating);
    });

    test('отрицание → не беременна', () {
      expect(VoiceInputParser.parse('собака не беременна').pregnancy,
          PregnancyPeriod.notPregnant);
    });

    test('третья треть → поздний срок', () {
      expect(VoiceInputParser.parse('кобыла жеребая третья треть').pregnancy,
          PregnancyPeriod.late);
    });

    test('без слов о периоде → null', () {
      expect(VoiceInputParser.parse('собака десять килограмм').pregnancy, isNull);
    });

    test('«кот на приёме» не считается беременностью', () {
      expect(VoiceInputParser.parse('кот на приеме').pregnancy, isNull);
    });
  });

  group('Fuzzy-подбор препарата по длинному совпадению', () {
    test('общее короткое слово не перебивает длинное совпадение', () {
      final match = VoiceInputParser.findDrug(
        'гранула макс',
        availableDrugs: ['Энростин макс', 'Грануламакс'],
      );
      expect(match?.inn, 'Грануламакс');
    });

    test('искажённый амоксициллин не превращается в вакцину', () {
      final match = VoiceInputParser.findDrug(
        'амоксицилин',
        availableDrugs: ['Вакцина против болезни Ауески', 'Амоксициллин 15%'],
      );
      expect(match?.inn, 'Амоксициллин 15%');
    });
  });
}
