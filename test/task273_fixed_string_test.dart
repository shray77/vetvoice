import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/models/calc_drug.dart';

/// Task 273: `fixed_dose` в реестре бывает строкой («0.5 мл/кг»).
/// Жёсткий каст `as Map` бросал исключение, per-item catch в
/// CalcDrugDatabase.fromJson глотал запись целиком — 19 препаратов из
/// ветки mIbkola молча не доходили до калькулятора (4113 вместо 4132).
void main() {
  group('Task 273: fixed_dose строкой', () {
    test('строка привязывается к видам животного', () {
      final drug = CalcDrug.fromJson(<String, dynamic>{
        'id': 1,
        'name': 'Тест',
        'inn': 'тест',
        'form': 'раствор',
        'animals': ['Собаки'],
        'fixed_dose': '0.5 мл/кг',
        'contraindications': <String, dynamic>{},
      });
      expect(drug.fixedDose, {'Собаки': '0.5 мл/кг'});
      final calc = drug.calculateDose(10, 'Собаки');
      expect(calc.type, DoseType.fixed);
      expect(calc.displayText, '0.5 мл/кг');
    });

    test('без видов строка живёт под ключом «все» и применяется', () {
      final drug = CalcDrug.fromJson(<String, dynamic>{
        'id': 2,
        'name': 'Тест2',
        'inn': 'тест',
        'form': 'раствор',
        'fixed_dose': '1 таблетка',
        'contraindications': <String, dynamic>{},
      });
      expect(drug.fixedDose, {'все': '1 таблетка'});
      expect(drug.calculateDose(5, 'Кошки').displayText, '1 таблетка');
    });

    test('Map-форма парсится как раньше', () {
      final drug = CalcDrug.fromJson(<String, dynamic>{
        'id': 3,
        'name': 'Тест3',
        'inn': 'тест',
        'form': 'раствор',
        'fixed_dose': {'Собаки': '2 мл'},
        'contraindications': <String, dynamic>{},
      });
      expect(drug.fixedDose, {'Собаки': '2 мл'});
    });
  });
}
