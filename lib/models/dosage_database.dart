import 'package:flutter/foundation.dart';

String _normKey(String s) =>
    s.toLowerCase().replaceAll('ё', 'е').replaceAll('®', '').trim();

String _ruleAnimalKey(String animalName) {
  final s = animalName.toLowerCase().replaceAll('ё', 'е').trim();
  if (s.contains('собак') || s.contains('dog')) return 'Собаки';
  if (s.contains('кошк') || s.contains('cat')) return 'Кошки';
  if (s.contains('крс') || s.contains('cattle') || s.contains('коро')) return 'КРС';
  if (s.contains('свин') || s.contains('pig')) return 'Свиньи';
  if (s.contains('мрс') || s.contains('овц') || s.contains('коз') || s.contains('sheep')) return 'МРС';
  if (s.contains('лошад') || s.contains('horse')) return 'Лошади';
  if (s.contains('птиц') || s.contains('poultry') || s.contains('куриц')) return 'Птица';
  if (s.contains('кролик') || s.contains('rabbit')) return 'Кролики';
  if (s.contains('норк') || s.contains('mink') || s.contains('пушн')) return 'Пушные звери';
  if (s.contains('рыб') || s.contains('fish')) return 'Рыбы';
  return '';
}

/// Точечное правило дозирования для конкретного торгового названия.
///
/// VV-071: такие правила НЕ идут через общую ветку «мг/кг ÷ мг/мл» —
/// у доз в мл/л воды или г/т корма нет корректного перевода в мл по весу.
class ProductDoseRule {
  /// ml_per_l_water | iu_per_kg | g_per_t_feed | kg_per_t_feed
  final String kind;
  final String text;
  final double doseIuKg;
  final String frequency;
  final String courseDays;
  final String notes;

  const ProductDoseRule({
    this.kind = '',
    this.text = '',
    this.doseIuKg = 0,
    this.frequency = '',
    this.courseDays = '',
    this.notes = '',
  });

  factory ProductDoseRule.fromJson(Map<String, dynamic> json) {
    return ProductDoseRule(
      kind: json['kind'] as String? ?? '',
      text: json['text'] as String? ?? '',
      doseIuKg: (json['dose_iu_kg'] as num?)?.toDouble() ?? 0,
      frequency: json['frequency'] as String? ?? '',
      courseDays: json['course_days'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
    );
  }

  /// Правило задаёт дозу на среду (вода/корм), а не на вес — объём в мл
  /// из веса посчитать нельзя, карточку показываем текстом.
  bool get isMediumDose =>
      kind == 'ml_per_l_water' || kind == 'g_per_t_feed' || kind == 'kg_per_t_feed';
}

/// База дозировок активных веществ (МНН)
class DosageDatabase {
  final String version;
  final String description;
  final String lastUpdated;
  final Map<String, ActiveSubstanceDosage> dosages;

  /// Точечные правила по торговому названию (VV-071).
  /// Ключ — нормализованное trade_name, значения — правила по видам.
  final Map<String, Map<String, ProductDoseRule>> productRules;

  // ⚠ Фикс VV-033 (ревью 26.11.2026): сколько МНН-записей пропущено как
  // битые (per-item защита в fromJson). Проброс факта частичной неудачи
  // наверх (DrugLoaderService → LoadResult): раньше одна битая запись
  // обнуляла ВСЮ базу — compute()-обёртка подставляла null, findByInnList()
  // → null, реестровая ветка теряла все 671 МНН молча.
  final int skippedCount;

  const DosageDatabase({
    required this.version,
    required this.description,
    required this.lastUpdated,
    required this.dosages,
    this.productRules = const {},
    this.skippedCount = 0,
  });

  factory DosageDatabase.fromJson(Map<String, dynamic> json) {
    final meta = json['meta'] as Map<String, dynamic>? ?? {};
    final dosagesRaw = json['dosages'] as Map<String, dynamic>? ?? {};

    // ⚠ Фикс VV-033: per-item try/catch — битая запись МНН пропускается
    // с debugPrint, а не роняет всю базу (жёсткий каст каждого элемента
    // раньше превращал ОДНУ запись в null для всей DosageDatabase).
    final dosages = <String, ActiveSubstanceDosage>{};
    var skipped = 0;
    for (final entry in dosagesRaw.entries) {
      try {
        dosages[entry.key] =
            ActiveSubstanceDosage.fromJson(entry.value as Map<String, dynamic>);
      } catch (e) {
        skipped++;
        debugPrint(
            '⚠️ DosageDatabase: пропущена битая запись МНН «${entry.key}»: $e');
      }
    }

    // VV-071: точечные правила по торговым названиям. Одна битая запись
    // пропускается per-item, всю базу не роняет.
    final productRulesRaw = json['product_rules'] as Map<String, dynamic>? ?? {};
    final productRules = <String, Map<String, ProductDoseRule>>{};
    for (final entry in productRulesRaw.entries) {
      try {
        final animals = <String, ProductDoseRule>{};
        final raw = entry.value as Map<String, dynamic>;
        for (final a in raw.entries) {
          animals[a.key] = ProductDoseRule.fromJson(a.value as Map<String, dynamic>);
        }
        productRules[_normKey(entry.key)] = animals;
      } catch (e) {
        debugPrint('⚠️ DosageDatabase: пропущено правило «${entry.key}»: $e');
      }
    }

    return DosageDatabase(
      version: meta['version'] as String? ?? '1.0.0',
      description: meta['description'] as String? ?? '',
      lastUpdated: meta['last_updated'] as String? ?? '',
      dosages: dosages,
      productRules: productRules,
      skippedCount: skipped,
    );
  }

  /// Найти дозировку по МНН (регистронезависимый поиск)
  ActiveSubstanceDosage? findByInn(String inn) {
    final lowerInn = inn.toLowerCase().trim();

    // Прямой поиск
    if (dosages.containsKey(lowerInn)) {
      return dosages[lowerInn];
    }

    // Поиск по частичному совпадению
    for (final entry in dosages.entries) {
      if (entry.key.toLowerCase() == lowerInn) {
        return entry.value;
      }
      // Проверяем, входит ли МНН препарата в ключ базы
      if (entry.key.toLowerCase().contains(lowerInn) ||
          lowerInn.contains(entry.key.toLowerCase())) {
        return entry.value;
      }
    }

    return null;
  }

  /// Найти дозировку по нескольким активным веществам
  /// Возвращает первую найденную
  ActiveSubstanceDosage? findByInnList(List<String> innList) {
    for (final inn in innList) {
      final found = findByInn(inn);
      if (found != null) return found;
    }
    return null;
  }

  /// Точечное правило для торгового названия и вида (VV-071).
  /// Возвращает null, если для этой пары правил нет.
  ProductDoseRule? findProductRule(String tradeName, String animalName) {
    if (productRules.isEmpty) return null;
    final needle = _normKey(tradeName);
    Map<String, ProductDoseRule>? animals;
    if (productRules.containsKey(needle)) {
      animals = productRules[needle];
    } else {
      for (final entry in productRules.entries) {
        if (entry.key.contains(needle) || needle.contains(entry.key)) {
          animals = entry.value;
          break;
        }
      }
    }
    if (animals == null) return null;
    final animalKey = _ruleAnimalKey(animalName);
    return animals[animalKey] ?? animals[animalName];
  }

  /// Получить список всех МНН
  List<String> get allInn => dosages.keys.toList();
}

/// Дозировка активного вещества для разных животных
class ActiveSubstanceDosage {
  final AnimalDosage? dogs;
  final AnimalDosage? cats;
  final AnimalDosage? cattle;
  final AnimalDosage? pigs;
  final AnimalDosage? sheep;
  final AnimalDosage? horses;
  final AnimalDosage? poultry;
  // Task 184: ключи есть в dosage_database.json (12/2/17 МНН-записей),
  // но не парсились — для Кроликов/Пушных/Рыб ветка всегда «не найдена».
  final AnimalDosage? rabbits;
  final AnimalDosage? fish;
  final AnimalDosage? minks;

  const ActiveSubstanceDosage({
    this.dogs,
    this.cats,
    this.cattle,
    this.pigs,
    this.sheep,
    this.horses,
    this.poultry,
    this.rabbits,
    this.fish,
    this.minks,
  });

  factory ActiveSubstanceDosage.fromJson(Map<String, dynamic> json) {
    return ActiveSubstanceDosage(
      dogs: json['dogs'] != null
          ? AnimalDosage.fromJson(json['dogs'] as Map<String, dynamic>)
          : null,
      cats: json['cats'] != null
          ? AnimalDosage.fromJson(json['cats'] as Map<String, dynamic>)
          : null,
      cattle: json['cattle'] != null
          ? AnimalDosage.fromJson(json['cattle'] as Map<String, dynamic>)
          : null,
      pigs: json['pigs'] != null
          ? AnimalDosage.fromJson(json['pigs'] as Map<String, dynamic>)
          : null,
      sheep: json['sheep'] != null
          ? AnimalDosage.fromJson(json['sheep'] as Map<String, dynamic>)
          : null,
      horses: json['horses'] != null
          ? AnimalDosage.fromJson(json['horses'] as Map<String, dynamic>)
          : null,
      poultry: json['poultry'] != null
          ? AnimalDosage.fromJson(json['poultry'] as Map<String, dynamic>)
          : null,
      rabbits: json['rabbits'] != null
          ? AnimalDosage.fromJson(json['rabbits'] as Map<String, dynamic>)
          : null,
      fish: json['fish'] != null
          ? AnimalDosage.fromJson(json['fish'] as Map<String, dynamic>)
          : null,
      minks: json['minks'] != null
          ? AnimalDosage.fromJson(json['minks'] as Map<String, dynamic>)
          : null,
    );
  }

  /// Получить дозировку по имени животного
  // VV-044 (ревью 26.11.2026): «МРС» не находил овец/коз (ключ в базе —
  // sheep; getForAnimal('МРС') → null → «дозировка не найдена»).
  // ё→е — «Пчёлы»/«Пчелы» и склонения.
  AnimalDosage? getForAnimal(String animalName) {
    final lower =
        animalName.toLowerCase().replaceAll('ё', 'е').trim();
    if (lower.contains('собак') || lower.contains('dog')) return dogs;
    if (lower.contains('кошк') || lower.contains('cat')) return cats;
    if (lower.contains('крс') || lower.contains('cattle') || lower.contains('коро')) return cattle;
    if (lower.contains('свин') || lower.contains('pig')) return pigs;
    if (lower.contains('мрс') || lower.contains('овц') || lower.contains('коз') || lower.contains('sheep')) return sheep;
    if (lower.contains('лошад') || lower.contains('horse')) return horses;
    if (lower.contains('птиц') || lower.contains('poultry') || lower.contains('куриц')) return poultry;
    if (lower.contains('кролик') || lower.contains('rabbit')) return rabbits;
    if (lower.contains('норк') || lower.contains('mink') || lower.contains('пушн')) return minks;
    if (lower.contains('рыб') || lower.contains('fish')) return fish;
    return null;
  }

  /// Список животных, для которых есть дозировка
  List<String> get availableAnimals {
    final list = <String>[];
    if (dogs != null) list.add('Собаки');
    if (cats != null) list.add('Кошки');
    if (cattle != null) list.add('КРС');
    if (pigs != null) list.add('Свиньи');
    if (sheep != null) list.add('Овцы');
    if (horses != null) list.add('Лошади');
    if (poultry != null) list.add('Птица');
    if (rabbits != null) list.add('Кролики');
    if (minks != null) list.add('Пушные звери');
    if (fish != null) list.add('Рыбы');
    return list;
  }
}

/// Дозировка для конкретного животного
class AnimalDosage {
  final double doseMgKg;       // мг/кг
  final double doseMlKg;       // мл/кг (для наружных)
  final double doseIuKg;       // МЕ/кг (для инсулина и др.)
  final double doseMcgKg;      // мкг/кг
  final String frequency;
  final String route;
  final String notes;

  const AnimalDosage({
    this.doseMgKg = 0,
    this.doseMlKg = 0,
    this.doseIuKg = 0,
    this.doseMcgKg = 0,
    this.frequency = '',
    this.route = '',
    this.notes = '',
  });

  factory AnimalDosage.fromJson(Map<String, dynamic> json) {
    return AnimalDosage(
      doseMgKg: (json['dose_mg_kg'] as num?)?.toDouble() ?? 0,
      doseMlKg: (json['dose_ml_kg'] as num?)?.toDouble() ?? 0,
      doseIuKg: (json['dose_iu_kg'] as num?)?.toDouble() ?? 0,
      doseMcgKg: (json['dose_mcg_kg'] as num?)?.toDouble() ?? 0,
      frequency: json['frequency'] as String? ?? '',
      route: json['route'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
    );
  }

  /// Есть ли дозировка
  bool get hasDosage => doseMgKg > 0 || doseMlKg > 0 || doseIuKg > 0 || doseMcgKg > 0;

  /// Тип дозировки
  String get doseType {
    if (doseMgKg > 0) return 'мг/кг';
    if (doseMlKg > 0) return 'мл/кг';
    if (doseIuKg > 0) return 'МЕ/кг';
    if (doseMcgKg > 0) return 'мкг/кг';
    return '';
  }

  /// Значение дозировки
  double get doseValue {
    if (doseMgKg > 0) return doseMgKg;
    if (doseMlKg > 0) return doseMlKg;
    if (doseIuKg > 0) return doseIuKg;
    if (doseMcgKg > 0) return doseMcgKg;
    return 0;
  }

  /// Форматированная дозировка
  String get formattedDose {
    if (!hasDosage) return '';
    final value = doseValue;
    if (value >= 1) return '${value.toStringAsFixed(1)} $doseType';
    return '${value.toStringAsFixed(3)} $doseType';
  }
}
