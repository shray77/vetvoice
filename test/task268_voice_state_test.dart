import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/services/history_service.dart';
import 'package:vetvoice_ai/services/speech_service.dart';

/// Task 268: карта слов для голоса, поколения SpeakGuard и единица истории.
void main() {
  group('SpeakGuard: поколения озвучек', () {
    test('запоздалый finally старой озвучки не снимает защиту новой', () {
      final guard = SpeakGuard();
      final first = guard.begin(); // A
      guard.reset(); // ручная остановка
      final second = guard.begin(); // B
      expect(guard.end(first), isFalse, reason: 'A уже не живая');
      expect(guard.isSpeaking, isTrue, reason: 'B ещё говорит');
      expect(guard.end(second), isTrue);
      expect(guard.isSpeaking, isFalse);
    });

    test('обычное завершение последней озвучки снимает защиту', () {
      final guard = SpeakGuard();
      final a = guard.begin();
      final b = guard.begin();
      expect(guard.end(a), isFalse);
      expect(guard.end(b), isTrue);
      expect(guard.end(b), isFalse, reason: 'двойной finally не уходит в минус');
    });
  });

  group('VoiceCommandParser: сленг и границы слов', () {
    test('разговорные синонимы распознаются', () {
      expect(VoiceCommandParser.parse('тормози')?.type, VoiceCommandType.stop);
      expect(VoiceCommandParser.parse('дубль')?.type, VoiceCommandType.repeat);
      expect(VoiceCommandParser.parse('с нуля')?.type, VoiceCommandType.reset);
      expect(VoiceCommandParser.parse('хелп')?.type, VoiceCommandType.help);
      expect(VoiceCommandParser.parse('хендс фри')?.type, VoiceCommandType.continuous);
      expect(VoiceCommandParser.parse('сколько колоть')?.type, VoiceCommandType.speakResult);
    });

    test('«еще раз» без ё работает', () {
      expect(VoiceCommandParser.parse('еще раз')?.type, VoiceCommandType.repeat);
    });

    test('«уход» не считается «ухом»', () {
      expect(VoiceCommandParser.parse('уход за животным'), isNull);
      expect(VoiceCommandParser.parse('ухо')?.type, VoiceCommandType.earMode);
    });
  });

  group('VoiceInputParser: пол и поголовье', () {
    test('пол по названию животного', () {
      expect(VoiceInputParser.findGender('корова')?.gender, VoiceGender.female);
      expect(VoiceInputParser.findGender('бык')?.gender, VoiceGender.male);
      expect(VoiceInputParser.findGender('кобыла')?.gender, VoiceGender.female);
      expect(VoiceInputParser.findGender('жеребец')?.gender, VoiceGender.male);
    });

    test('Task 269: алиасы пола — по границам слов, не подстрокой', () {
      // «рогатый скот» — про КРС, а не «кот»: подстрочный матч
      // ловил «кот» внутри «скот» и ставил мужской пол.
      expect(VoiceInputParser.findGender('рогатый скот'), isNull);
      expect(VoiceInputParser.findGender('котлета'), isNull);
      // Но настоящие слова работают — в т.ч. с падежами.
      expect(VoiceInputParser.findGender('кот том')?.gender, VoiceGender.male);
      expect(
          VoiceInputParser.findGender('прививка кота')?.gender, VoiceGender.male);
      expect(
          VoiceInputParser.findGender('дойная корова')?.gender, VoiceGender.female);
    });

    test('поголовье из фразы', () {
      expect(VoiceInputParser.parseHerdCount('стадо 50'), 50);
      expect(VoiceInputParser.parseHerdCount('3 головы'), 3);
      expect(VoiceInputParser.parseHerdCount('на 120 животных'), 120);
      expect(VoiceInputParser.parseHerdCount('вес 400 кг'), isNull);
    });
  });

  group('HistoryEntry: единица результата', () {
    test('«шт» переживает сериализацию и показывается честно', () {
      const entry = HistoryEntry(
        timestamp: 0,
        drugId: 9,
        drugName: 'Фунгин',
        animal: 'Собаки',
        weightKg: 10,
        volumeMl: 0.25,
        unit: 'шт',
      );
      final restored = HistoryEntry.fromJson(entry.toJson());
      expect(restored.unit, 'шт');
      expect(restored.formattedResult, '0.25 шт');
    });

    test('старые записи без unit читаются как мл', () {
      final entry = HistoryEntry.fromJson({'volume_ml': 2.5});
      expect(entry.unit, 'мл');
      expect(entry.formattedResult, '2.50 мл');
    });
  });
}
