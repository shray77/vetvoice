import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/utils/dose_rounding.dart';

/// Task 282: «реальный инструмент» — перевод дозы в шприц/таблетки.
void main() {
  group('DoseRounding', () {
    test('жидкость: шприц подбирается по объёму', () {
      expect(DoseRounding.hint(2.4, 'мл'), contains('3 мл'));
      expect(DoseRounding.hint(0.15, 'мл'), contains('0.3–0.5'));
      expect(DoseRounding.hint(12, 'мл'), contains('20 мл'));
    });

    test('таблетки: четверти и смешанные числа', () {
      expect(DoseRounding.hint(0.5, 'шт'), contains('½'));
      expect(DoseRounding.hint(1.5, 'шт'), contains('1½'));
      expect(DoseRounding.hint(0.1, 'шт'), contains('меньше'));
    });

    test('ноль, NaN и бесконечность → нет подсказки', () {
      expect(DoseRounding.hint(0, 'мл'), isNull);
      expect(DoseRounding.hint(double.nan, 'мл'), isNull);
      expect(DoseRounding.hint(double.infinity, 'мл'), isNull);
    });
  });
}
