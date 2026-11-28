import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/models/calc_drug.dart';
import 'package:vetvoice_ai/models/drug_registry.dart';
import 'package:vetvoice_ai/models/dosage_database.dart';
import 'package:vetvoice_ai/providers/vet_provider.dart';
import 'package:vetvoice_ai/utils/concentration_parser.dart';

/// Task 264 (ревью 28.11.2026): находки ревью расчётного пути доз.
///
/// п.1 (VV-068) — fallback-парсер состава не подсовывает мг чужого
/// вспомогательного вещества, когда собственная единица целевого вещества
/// не мг (Сурфагон Ультра: гонадорелин 50,0 мкг + нипагин 0,5 мг — недоза
/// ×10; Спировет: спирамицин 600 000 МЕ + бензиловый спирт 41,6 мг).
/// п.6 — fixed_dose с НЕ-видовыми ключами (доза_в_корм и т.п., 1437
/// препаратов «Галена») доезжает в карточку текстом «по инструкции».
/// п.7 — setCustomDose не считает мусорный объём для fixed-записей.
/// п.8 — единый предикат МЕ (CalcDrug.unitDeclaresMe) во всех ветках,
/// включая латиницу «ME/кг».
/// п.9 — getConcentrationUnit: явные мг/мл и МЕ/мл (и МЕ/г) раньше «%».
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late CalcDrugDatabase calcDb;
  late DrugRegistry registry;
  late DosageDatabase dosageDb;
  late List<Map<String, dynamic>> registryRaw;

  setUpAll(() {
    final raw = File('assets/data/drugs_registry.json').readAsStringSync();
    calcDb = CalcDrugDatabase.fromJson(
        jsonDecode(File('assets/data/drugs_calc.json').readAsStringSync())
            as Map<String, dynamic>);
    registry =
        DrugRegistry.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    dosageDb = DosageDatabase.fromJson(
        jsonDecode(File('assets/data/dosage_database.json').readAsStringSync())
            as Map<String, dynamic>);
    registryRaw = ((jsonDecode(raw) as Map<String, dynamic>)['drugs']
            as List<dynamic>)
        .whereType<Map<String, dynamic>>()
        .toList();
  });

  CalcDrug byId(int id) => calcDb.drugs.firstWhere((d) => d.id == id);

  Map<String, dynamic> regByName(String name) =>
      registryRaw.firstWhere((d) => d['trade_name'] == name);

  // VetProvider — синглтон: между тестами состояние живёт, поэтому reset.
  VetProvider provider() {
    final p = VetProvider();
    p.debugSetCore(
        calcDatabase: calcDb,
        registry: registry,
        dosageDatabase: dosageDb);
    p.reset();
    return p;
  }

  group('п.1 (VV-068): fallback-парсер не берёт чужие мг', () {
    test('Сурфагон Ультра: первая единица гонадорелина — мкг, fallback запрещён',
        () {
      final comp = regByName('Сурфагон Ультра')['composition'] as String;
      // Собственный парсер уже честный (VV-060): единица мкг → 0.
      expect(
          ConcentrationParser.parseConcentrationForSubstance(
              comp, 'гонадорелин'),
          0);
      // Ловушка: первое «N мг» в составе — нипагин 0,5 мг.
      expect(
          ConcentrationParser.parseFromComposition(comp).values.first, 0.5,
          reason: 'fallback без гварда брал именно это число — чужой консервант');
      // Гвард п.1: первая единица вещества ≠ мг → fallback запрещён.
      expect(
          ConcentrationParser.firstUnitForSubstance(comp, 'гонадорелин'),
          'мкг');
    });

    test('Сурфагон Ультра, КРС 10 кг: честная карточка, не 0,08 мл (недоза ×10)',
        () {
      final p = provider();
      p.selectAnimal(calcDb.animals.firstWhere((a) => a.name == 'КРС').id);
      p.setWeight(10);
      p.selectRegistryDrug(registry.drugs
          .firstWhere((d) => d.tradeName == 'Сурфагон Ультра'));
      final r = p.result;
      expect(r.hasDosage, isFalse,
          reason: 'раньше 0,004 мг/кг × 10 кг ÷ 0,5 «мг/мл» нипагина = '
              '0,08 мл вместо 0,8 (недоза ×10)');
      expect(r.volume, 0);
      expect(r.note, contains('0.004'),
          reason: 'доза из реестра обязана доезжать в карточку текстом');
    });

    test('Спировет: первая единица спирамицина — МЕ, fallback запрещён', () {
      final comp = regByName('Спировет')['composition'] as String;
      expect(
          ConcentrationParser.parseConcentrationForSubstance(
              comp, 'спирамицин'),
          0);
      expect(
          ConcentrationParser.parseMeConcentrationForSubstance(
              comp, 'спирамицин'),
          600000);
      expect(
          ConcentrationParser.firstUnitForSubstance(comp, 'спирамицин'), 'ме',
          reason: 'МЕ-число забирает МЕ-парсер, мг-концентрации у вещества нет');
    });

    test('Спировет, КРС 10 кг: мг-доза не делится на 41,6 мг консерванта', () {
      final p = provider();
      p.selectAnimal(calcDb.animals.firstWhere((a) => a.name == 'КРС').id);
      p.setWeight(10);
      p.selectRegistryDrug(
          registry.drugs.firstWhere((d) => d.tradeName == 'Спировет'));
      final r = p.result;
      expect(r.hasDosage, isFalse,
          reason: 'раньше 20 мг/кг × 10 кг ÷ 41,6 «мг/мл» бензилового спирта '
              '≈ 4,8 «мл» мусора');
      expect(r.volume, 0);
    });

    test('fallback разрешён, когда собственная единица вещества — мг', () {
      // Единственный класс, где fallback легален: единица мг, но число
      // не распарсилось («0,0 мг» — значение не >0). Гвард пускает, а сам
      // fallback честно игнорирует нулевые значения.
      const comp =
          'в 1 мл содержит ивермектин 0,0 мг и вспомогательный нипагин 5 мг';
      expect(
          ConcentrationParser.parseConcentrationForSubstance(
              comp, 'ивермектин'),
          0);
      expect(ConcentrationParser.firstUnitForSubstance(comp, 'ивермектин'),
          'мг');
      expect(ConcentrationParser.parseFromComposition(comp), isEmpty);
    });

    test('регрессия: мг-вещество с честным числом по-прежнему даёт объём', () {
      // Паттерн VV-066 (дарбэпоэтин): число мг при своём веществе — гвард
      // п.1 не должен глушить прямой путь парсера.
      final p = provider();
      p.selectAnimal(calcDb.animals.firstWhere((a) => a.name == 'Собаки').id);
      p.setWeight(10);
      p.selectRegistryDrug(RegistryDrug.fromJson({
        'trade_name': 'Эпо-тест (регрессия Task 264 п.1)',
        'inn': 'дарбэпоэтин',
        'composition': 'в 1 мл дарбэпоэтина альфа - 0,05 мг',
      }));
      expect(p.result.hasDosage, isTrue);
      expect(p.result.volume, closeTo(0.2, 0.01),
          reason: '(1 мкг/кг / 1000) × 10 кг ÷ 0,05 мг/мл = 0,2 мл');
    });

    test('полный прогон реальной базы — без исключений (паттерн VV-038)', () {
      var checked = 0;
      for (final drug in registryRaw) {
        final inn = drug['inn'] as String? ?? '';
        final composition = drug['composition'] as String? ?? '';
        if (inn.isEmpty || composition.isEmpty) continue;
        final fi = inn.split(RegExp('[,;]')).first.trim();
        if (fi.isEmpty) continue;
        checked++;
        ConcentrationParser.firstUnitForSubstance(composition, fi);
      }
      expect(checked, greaterThan(2000),
          reason: 'гейт обязан прогонять ВСЮ базу, а не подвыборку');
    });
  });

  group('п.6: fixed_dose без видового ключа — честная карточка', () {
    test('синтетика доза_в_корм: дозировка видна, объём не считается', () {
      final drug = CalcDrug.fromJson({
        'id': 990001,
        'name': 'Тест Task 264 п.6',
        'inn': 'тест',
        'form': 'премикс',
        'dose_unit': 'fixed',
        'fixed_dose': {'доза_в_корм': '500 г/т корма'},
      });
      final p = provider();
      p.selectAnimal(calcDb.animals.firstWhere((a) => a.name == 'Птица').id);
      p.setWeight(1);
      p.selectDrug(drug);
      final r = p.result;
      expect(r.hasResult, isTrue);
      expect(r.hasDosage, isFalse,
          reason: 'не-видовые ключи (корм/вода/на голову) к массе тела не '
              'сводятся — объём не считаем (fail closed)');
      expect(r.volume, 0);
      expect(r.note, contains('доза_в_корм: 500 г/т корма'),
          reason: 'дозировка обязана быть видна пользователю в карточке');
    });

    test('реальная запись «Галена» (АВЗмонензин 20, 40 #2402): все пары в карточке',
        () {
      final p = provider();
      p.selectAnimal(calcDb.animals.firstWhere((a) => a.name == 'Птица').id);
      p.setWeight(1);
      p.selectDrug(byId(2402));
      final r = p.result;
      expect(r.hasDosage, isFalse);
      expect(r.volume, 0);
      expect(r.note, contains('доза_в_корм: 0,45-0,50 кг/т корма'));
      expect(r.note, contains('дозы_по_видам_животных'),
          reason: 'в карточку едет ВЕСЬ fixed_dose, все пары');
    });

    test('вакцина #53 без вида: пара «доза_на_голову» доезжает текстом', () {
      final p = provider();
      p.setWeight(10);
      p.selectDrug(byId(53));
      final r = p.result;
      expect(r.hasDosage, isFalse);
      // Task 264, п.6-гейт (данные): ключ «по схеме вакцинации» приведён к
      // белому списку семантических ключей → «доза_на_голову».
      expect(r.note, contains('доза_на_голову: 0.01 мл'));
    });

    test('регрессия: видовой ключ fixed_dose по-прежнему даёт fixed-текст', () {
      final p = provider();
      p.selectAnimal(calcDb.animals.firstWhere((a) => a.name == 'Свиньи').id);
      p.setWeight(10);
      p.selectDrug(byId(1465));
      final r = p.result;
      expect(r.isFixedDose, isTrue);
      expect(r.fixedDoseText, 'наружно');
      expect(r.note, '');
      expect(r.volume, 0);
    });

    test('регрессия: расчёт вида не глушится не-видовым fixed_dose (#53)', () {
      final p = provider();
      p.selectAnimal(calcDb.animals.firstWhere((a) => a.name == 'Птица').id);
      p.setWeight(10);
      p.selectDrug(byId(53));
      final r = p.result;
      expect(r.hasDosage, isTrue,
          reason: 'animal_specific Птицы (1 мг/кг, conc 5 мг/мл) — честный '
              'расчёт живёт своей веткой, unknown-добавка его не трогает');
      expect(r.volume, closeTo(2.0, 0.01));
    });
  });

  group('п.7: setCustomDose на fixed-записи — расчёта нет', () {
    test('Чистотел #1465 (Свиньи): слайдер не превращает «наружно» в 25 «мл»',
        () {
      final p = provider();
      p.selectAnimal(calcDb.animals.firstWhere((a) => a.name == 'Свиньи').id);
      p.selectDrug(byId(1465));
      p.setWeight(10);
      expect(p.result.isFixedDose, isTrue);
      p.setCustomDose(10);
      expect(p.result.volume, 0,
          reason: 'раньше остаточный dose_per_kg=10 давал '
              '10 × 10 ÷ 4 мг/мл = 25 «мл» мусора при unit fixed');
      expect(p.result.isFixedDose, isTrue,
          reason: 'слайдер не перезаписывает честную fixed-карточку');
      expect(p.result.fixedDoseText, 'наружно');
    });

    test('Чистотел #1465 без вида: «по инструкции» переживает слайдер', () {
      final p = provider();
      p.selectDrug(byId(1465));
      p.setWeight(10);
      expect(p.result.hasDosage, isFalse);
      p.setCustomDose(10);
      expect(p.result.volume, 0);
      expect(p.result.hasDosage, isFalse,
          reason: 'результат не перезаписывается — объём для fixed-записи '
              'не существует');
      // п.6 в связке: пары fixed_dose доезжают в карточку текстом.
      expect(p.result.note, contains('наружно'));
    });
  });

  group('п.8 (VV-068): единый предикат МЕ во всех ветках', () {
    test('helper: ме/me/iu/ед в любом регистре; мг/мкг/мл/корма/fixed — нет',
        () {
      expect(CalcDrug.unitDeclaresMe('МЕ/кг'), isTrue);
      expect(CalcDrug.unitDeclaresMe('ме/кг'), isTrue);
      expect(CalcDrug.unitDeclaresMe('ME/кг'), isTrue, reason: 'латиница');
      expect(CalcDrug.unitDeclaresMe('ME/мл'), isTrue);
      expect(CalcDrug.unitDeclaresMe('IU/ml'), isTrue);
      expect(CalcDrug.unitDeclaresMe('ЕД/мл'), isTrue);
      expect(CalcDrug.unitDeclaresMe('мг/кг'), isFalse);
      expect(CalcDrug.unitDeclaresMe('мкг/кг'), isFalse);
      expect(CalcDrug.unitDeclaresMe('мл/кг'), isFalse);
      expect(CalcDrug.unitDeclaresMe('мг/кг корма'), isFalse);
      expect(CalcDrug.unitDeclaresMe('fixed'), isFalse);
    });

    CalcDrug latinMeDrug() => CalcDrug.fromJson({
          'id': 990002,
          'name': 'Тест Task 264 п.8',
          'inn': 'тест',
          'form': 'раствор',
          'concentration': 127,
          'concentration_unit': 'мг/мл',
          'concentration_me': 5000,
          'dose_per_kg': 500,
          'dose_unit': 'ME/кг', // латиница — ловушка toUpperCase().contains('МЕ')
        });

    test('расчётная ветка: латинская «ME/кг» идёт в МЕ-ветку, не в массовую',
        () {
      final r = latinMeDrug().calculateDose(10, 'Собаки');
      expect(r.type, DoseType.calculated);
      expect(r.volumeMl, closeTo(1.0, 0.001),
          reason: '500 МЕ/кг × 10 кг ÷ 5000 МЕ/мл = 1 мл. Раньше латиницу '
              'не видел toUpperCase().contains(«МЕ»): массовая ветка делила '
              'на 127 мг/мл → 39,4 «мл»');
    });

    test('fromJson: латинская концентрация «ME/мл» — B-4 перенос в МЕ', () {
      final drug = CalcDrug.fromJson({
        'id': 990003,
        'name': 'Тест Task 264 п.8 fromJson',
        'inn': 'тест',
        'form': 'раствор',
        'concentration': 100,
        'concentration_unit': 'ME/мл',
        'dose_per_kg': 10,
        'dose_unit': 'МЕ/кг',
      });
      expect(drug.concentration, 0,
          reason: 'единица объявила МЕ — массовой концентрации нет');
      expect(drug.concentrationMe, 100);
      expect(drug.calculateDose(10, 'Собаки').type, DoseType.calculated);
    });

    test('setCustomDose: латинская «ME/кг» — МЕ-ветка слайдера', () {
      final p = provider();
      p.selectDrug(latinMeDrug());
      p.setWeight(10);
      p.setCustomDose(500);
      expect(p.result.volume, closeTo(1.0, 0.001),
          reason: 'раньше латиница проваливалась в массовую ветку: '
              '500 × 10 ÷ 127 ≈ 39,4 «мл»');
    });
  });

  group('п.9: getConcentrationUnit — явные единицы раньше «%»', () {
    test('«мг/мл + %» → мг/мл (Кормедан-S: % — это стевиозид, не вещество)',
        () {
      expect(
          ConcentrationParser.getConcentrationUnit(
              'содержит пимобендана 1,25 мг/мл и стевиозид 90%'),
          'мг/мл');
      expect(
          ConcentrationParser.getConcentrationUnit(
              regByName('Кормедан-S')['composition'] as String),
          'мг/мл');
    });

    test('состав только с % → %', () {
      expect(ConcentrationParser.getConcentrationUnit('суспензия 2,5%'),
          '%');
    });

    test('«МЕ/мл + %» → МЕ/мл (раньше %: адъювант забивал анатоксины)', () {
      expect(
          ConcentrationParser.getConcentrationUnit(
              'анатоксин - ≥2,0 МЕ/мл, адъювант - 0,5%'),
          'МЕ/мл');
      for (final name in ['ВЕРРЕС-КЛОСТ-СВ', 'КОГЛАМУН', 'КОГЛАВАКС']) {
        expect(
            ConcentrationParser.getConcentrationUnit(
                regByName(name)['composition'] as String),
            'МЕ/мл',
            reason: '$name: МЕ/мл-анатоксины + % адъюванта — раньше ярлык «%» '
                'и примечание «÷ 2,0 %»');
      }
    });

    test('МЕ/г — явная МЕ-запись премиксов', () {
      expect(
          ConcentrationParser.getConcentrationUnit('витамин А 60000 МЕ/г'),
          'МЕ/г');
    });

    test('«мг/табл + %» → мг/таб (% — последний fallback)', () {
      expect(
          ConcentrationParser.getConcentrationUnit(
              '1 таблетка содержит 250 мг/табл вещества и ароматизатор 2%'),
          'мг/таб');
    });
  });
}
