import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/services/speech_service.dart';

/// Task 283: CTC-декодер GigaAM выдавал мусорные символы («@» вместо слова).
/// Натив теперь их не эмитит, а Dart подчищает перед разбором.
void main() {
  group('cleanRecognizedText', () {
    test('выкидывает токены без букв и цифр', () {
      expect(SpeechService.cleanRecognizedText('собака @ 15 кг'),
          'собака 15 кг');
      expect(SpeechService.cleanRecognizedText('@'), '');
      expect(SpeechService.cleanRecognizedText('# амоксициллин §'),
          'амоксициллин');
    });

    test('числа, единицы и десятичные разделители целы', () {
      expect(SpeechService.cleanRecognizedText('15.5 кг'), '15.5 кг');
      expect(SpeechService.cleanRecognizedText('15,5 кг'), '15,5 кг');
      expect(SpeechService.cleanRecognizedText('мг/кг'), 'мг/кг');
    });
  });
}
