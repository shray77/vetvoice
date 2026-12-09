import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/models/calc_drug.dart';
import 'package:vetvoice_ai/models/drug_registry.dart';
import 'package:vetvoice_ai/models/dosage_database.dart';
import 'package:vetvoice_ai/providers/vet_provider.dart';

/// Task 272: реестровый МЕ-путь на РЕАЛЬНЫХ записях базы.
///
/// #226 Утеротон Форте (conc ме=30), #587 Витамин А (100000), #710
/// Спировет (600000): у всех единица концентрации «МЕ/мл», а доза в
/// мг/кг. До VV-067 массовая ветка делила мг-дозу на МЕ-число как на
/// мг/мл и печатала мусорный объём. Инвариант: мг-доза НИКОГДА не
/// делится на МЕ-концентрацию.
void main() {
  late CalcDrugDatabase calcDb;
  late DrugRegistry registry;
  late DosageDatabase dosageDb;

  setUpAll(() {
    calcDb = CalcDrugDatabase.fromJson(
        jsonDecode(File('assets/data/drugs_calc.json').readAsStringSync())
            as Map<String, dynamic>);
    registry = DrugRegistry.fromJson(jsonDecode(
        File('assets/data/drugs_registry.json').readAsStringSync()) as Map<String, dynamic>);
    dosageDb = DosageDatabase.fromJson(
        jsonDecode(File('assets/data/dosage_database.json').readAsStringSync())
            as Map<String, dynamic>);
  });

  CalcDrug byId(int id) => calcDb.drugs.firstWhere((d) => d.id == id);

  VetProvider provider() {
    final p = VetProvider();
    p.debugSetCore(
        calcDatabase: calcDb, registry: registry, dosageDatabase: dosageDb);
    p.reset();
    return p;
  }

  group('Task 272: МЕ-лейбл гасит мг-концентрацию (модель)', () {
    test('у #226/#587/#710 нет массовой концентрации, только МЕ', () {
      for (final id in [226, 587, 710]) {
        final drug = byId(id);
        expect(drug.concentration, 0,
            reason: '#$id: unit объявляет МЕ — мг-числа быть не должно');
        expect(drug.concentrationMe, greaterThan(0),
            reason: '#$id: МЕ-концентрация сохраняется');
      }
      expect(byId(226).concentrationMe, 30);
      expect(byId(587).concentrationMe, 100000);
      expect(byId(710).concentrationMe, 600000);
    });
  });

  group('Task 272: мг-доза не делится на МЕ-концентрацию (провайдер)', () {
    for (final id in [226, 587, 710]) {
      test('#$id: объём не равен старому «мг × вес ÷ МЕ»', () {
        final drug = byId(id);
        final p = provider();
        p.selectAnimal(calcDb.animals.firstWhere((a) => a.name == 'Собаки').id);
        p.setWeight(10);
        p.selectDrug(drug);
        final r = p.result;

        final poisoned = drug.dosePerKg * 10 / drug.concentrationMe;
        // Только относительный допуск: у #587 «отравленное» значение ~2e-5,
        // абсолютный пол 1e-4 ошибочно принимал честный 0 за совпадение.
        expect(
            r.volume,
            isNot(moreOrLessEquals(poisoned, epsilon: poisoned * 0.05)),
            reason: '#$id: $poisoned мл — это мг-доза, поделённая на МЕ '
                '(старый баг); сейчас ${r.volume}');
        expect(r.volume, lessThan(100),
            reason: '#$id: объём должен быть правдоподобным');
      });
    }
  });
}
