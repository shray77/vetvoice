import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/models/calc_drug.dart';
import 'package:vetvoice_ai/utils/concentration_parser.dart';

/// Task 265: доводка МЕ-обработки.
///
/// 1. Числа в реестре содержат неразрывные пробелы и точки-разделители
///    тысяч («1\u00a0200 000 МЕ» у Димоксана WS, «2.500 МЕ»). Раньше
///    нормализовался только обычный пробел, и значение молча терялось.
/// 2. `unitDeclaresMe` был подстрочным матчем: «мембрана»/«единица»
///    объявляли МЕ обычной единице. Теперь нужен отдельный токен.
void main() {
  group('Task 265: МЕ-числа с NBSP и точками тысяч', () {
    test('NBSP между разрядами не теряет МЕ-концентрацию', () {
      expect(
        ConcentrationParser.parseMeConcentrationForSubstance(
          'колистина сульфат – 1\u00a0200 000 МЕ',
          'колистин',
        ),
        1200000,
      );
    });

    test('одна точка по три цифры читается как тысячи, а не дробь', () {
      expect(
        ConcentrationParser.parseMeConcentrationForSubstance(
          'витамин Е 2.500 МЕ',
          'витамин е',
        ),
        2500,
      );
    });

    test('МЕ-число не выдаётся за мг-концентрацию', () {
      expect(
        ConcentrationParser.parseConcentrationForSubstance(
          'колистина сульфат – 1\u00a0200 000 МЕ',
          'колистин',
        ),
        0,
      );
    });
  });

  group('Task 265: unitDeclaresMe по границам токена', () {
    test('настоящие МЕ-единицы распознаются', () {
      expect(CalcDrug.unitDeclaresMe('МЕ/кг'), isTrue);
      expect(CalcDrug.unitDeclaresMe('ME/мл'), isTrue);
      expect(CalcDrug.unitDeclaresMe('IU/kg'), isTrue);
      expect(CalcDrug.unitDeclaresMe('ЕД/мл'), isTrue);
    });

    test('мг/мкг и слова с «ме» внутри не считаются МЕ', () {
      expect(CalcDrug.unitDeclaresMe('мг/кг'), isFalse);
      expect(CalcDrug.unitDeclaresMe('мкг/кг'), isFalse);
      expect(CalcDrug.unitDeclaresMe('мембрана'), isFalse);
      expect(CalcDrug.unitDeclaresMe('единица'), isFalse);
    });
  });

  group('Task 266 (доводка Task 265): ведущий ноль — десятичная, не тысячи', () {
    // «0.125» формально подпадает под паттерн тысяч (точка + 3 цифры) —
    // без страховки превратился бы в 125 (передоз ×1000). В базе таких
    // записей сейчас нет — защита от будущих данных (инсулины пишут
    // именно «0,125» / «0.03»).
    test('«0.125» и «0,125» остаются 0.125, а не 125', () {
      expect(
        ConcentrationParser.parseMeConcentrationForSubstance(
          'инсулин 0.125 МЕ',
          'инсулин',
        ),
        0.125,
      );
      expect(
        ConcentrationParser.parseMeConcentrationForSubstance(
          'инсулин 0,125 МЕ',
          'инсулин',
        ),
        0.125,
      );
    });

    test('«2.500 МЕ» по-прежнему читается как 2500', () {
      expect(
        ConcentrationParser.parseMeConcentrationForSubstance(
          'витамин Е 2.500 МЕ',
          'витамин е',
        ),
        2500,
      );
    });
  });
}
