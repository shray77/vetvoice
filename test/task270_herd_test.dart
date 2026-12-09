import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/providers/vet_provider.dart';

/// Task 270: расчёт на стадо.
///
/// Голосовая команда «стадо 50» раньше сохраняла поголовье, но не включала
/// режим стада, поэтому первый запрос ничего не менял («в молоко»), а
/// второй уже считал. Реестровый путь, кроме того, терял herdCount при
/// каждом пересчёте. Здесь проверяется чистая часть: форматирование и
/// поведение DoseResult.
void main() {
  group('DoseResult: поголовье', () {
    test('одиночное животное не считается стадом', () {
      const result = DoseResult(volume: 2, unit: 'мл');
      expect(result.isHerd, isFalse);
      expect(result.herdCount, 1);
    });

    test('суммарный объём на стадо в разных единицах', () {
      expect(const DoseResult(volume: 2.5, unit: 'мл', herdCount: 10).formattedHerdVolume, '25.0 мл');
      expect(const DoseResult(volume: 0.25, unit: 'шт', herdCount: 4).formattedHerdVolume, '1.00 шт');
      expect(const DoseResult(volume: 0.4, unit: 'г', herdCount: 2).formattedHerdVolume, '0.800 г');
      expect(const DoseResult(volume: 120, unit: 'мл', herdCount: 3).formattedHerdVolume, '360 мл');
    });

    test('copyWith сохраняет поголовье, если не передан', () {
      const result = DoseResult(volume: 1, herdCount: 25);
      expect(result.copyWith(volume: 2).herdCount, 25);
      expect(result.copyWith(herdCount: 1).herdCount, 1);
    });
  });
}
