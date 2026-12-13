import 'package:flutter/foundation.dart';

/// Модель препарата из реестра зарегистрированных ветеринарных препаратов РФ
class RegistryDrug {
  final int id;
  final String tradeName;
  final String inn;
  final String form;
  final String dosage;
  final List<String> animals;
  final String pharmacologicalGroup;
  final String indications;
  final String contraindications;
  final String sideEffects;
  final String shelfLife;
  final String storageConditions;
  final String releaseConditions;
  final String manufacturer;
  final String registrationNumber;
  final String registrationDate;
  final String composition;
  final String packaging;

  const RegistryDrug({
    required this.id,
    required this.tradeName,
    required this.inn,
    required this.form,
    required this.dosage,
    required this.animals,
    required this.pharmacologicalGroup,
    required this.indications,
    required this.contraindications,
    required this.sideEffects,
    required this.shelfLife,
    required this.storageConditions,
    required this.releaseConditions,
    required this.manufacturer,
    required this.registrationNumber,
    required this.registrationDate,
    required this.composition,
    required this.packaging,
  });

  factory RegistryDrug.fromJson(Map<String, dynamic> json) {
    // ⚠️ Фикс B-13: null-safe парсинг.
    return RegistryDrug(
      id: (json['id'] as num?)?.toInt() ?? 0,
      tradeName: json['trade_name'] as String? ?? '',
      inn: json['inn'] as String? ?? '',
      form: json['form'] as String? ?? '',
      dosage: json['dosage'] as String? ?? '',
      // Task 281: реестр иногда отдаёт вложенные списки и пустые строки
      // (animals: [[""]]). Собираем плоский список непустых строк.
      animals: _flattenSpecies(json['animals']),
      pharmacologicalGroup: json['pharmacological_group'] as String? ?? '',
      indications: json['indications'] as String? ?? '',
      contraindications: json['contraindications'] as String? ?? '',
      sideEffects: json['side_effects'] as String? ?? '',
      shelfLife: json['shelf_life'] as String? ?? '',
      storageConditions: json['storage_conditions'] as String? ?? '',
      releaseConditions: json['release_conditions'] as String? ?? '',
      manufacturer: json['manufacturer'] as String? ?? '',
      registrationNumber: json['registration_number'] as String? ?? '',
      registrationDate: json['registration_date'] as String? ?? '',
      composition: json['composition'] as String? ?? '',
      packaging: json['packaging'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'trade_name': tradeName,
      'inn': inn,
      'form': form,
      'dosage': dosage,
      'animals': animals,
      'pharmacological_group': pharmacologicalGroup,
      'indications': indications,
      'contraindications': contraindications,
      'side_effects': sideEffects,
      'shelf_life': shelfLife,
      'storage_conditions': storageConditions,
      'release_conditions': releaseConditions,
      'manufacturer': manufacturer,
      'registration_number': registrationNumber,
      'registration_date': registrationDate,
      'composition': composition,
      'packaging': packaging,
    };
  }

  /// Проверяет, подходит ли препарат для указанного животного.
  // VV-031 (ревью 26.11.2026): ё→е-нормализация + алиасы-префиксы —
  // «Пчелы»/«Пчёлы» и «Пушные»/«Пушные звери» больше не роняют записи.
  static String _norm(String s) =>
      s.toLowerCase().replaceAll('ё', 'е').trim();

  bool isForAnimal(String animalName) {
    final n = _norm(animalName);
    return animals.any((a) {
      final x = _norm(a);
      // «Все виды» из реестра подходит любому животному.
      if (x == 'все виды' || x == 'все') return true;
      return x == n || x.startsWith(n) || n.startsWith(x);
    });
  }

  /// Синонимы видов к каноническим названиям базы (тот же словарь, что в
  /// `CalcDrug._speciesAliases`; модели независимы).
  static const Map<String, String> _speciesAliases = {
    'птица': 'Птица',
    'птицы': 'Птица',
    'пчела': 'Пчёлы',
    'пчелы': 'Пчёлы',
    'пчёлы': 'Пчёлы',
    'пушные': 'Пушные звери',
    'пушной зверь': 'Пушные звери',
    'собака': 'Собаки',
    'собаки': 'Собаки',
    'кошка': 'Кошки',
    'кошки': 'Кошки',
    'свинья': 'Свиньи',
    'свиньи': 'Свиньи',
    'лошадь': 'Лошади',
    'лошади': 'Лошади',
    'кролик': 'Кролики',
    'кролики': 'Кролики',
    'крупный рогатый скот': 'КРС',
    'мелкий рогатый скот': 'МРС',
    'овцы': 'МРС',
    'козы': 'МРС',
  };

  /// Плоский список непустых названий видов из произвольного JSON
  /// (строка, список строк или вложенные списки) с приведением синонимов к
  /// каноническим названиям.
  static List<String> _flattenSpecies(dynamic raw) {
    final out = <String>[];
    void walk(dynamic value) {
      if (value is String) {
        final s = value.trim();
        if (s.isEmpty || s.toLowerCase() == 'не указано') return;
        out.add(_speciesAliases[s.toLowerCase()] ?? s);
      } else if (value is List) {
        for (final item in value) {
          walk(item);
        }
      }
    }

    walk(raw);
    return out;
  }

  /// Короткое название для отображения
  String get displayName => tradeName.replaceAll('®', '').trim();

  /// Форма выпуска (коротко)
  String get shortForm {
    if (form.contains('раствор для инъекций')) return 'р-р д/инъекц.';
    if (form.contains('таблетки')) return 'таб.';
    if (form.contains('порошок')) return 'пор.';
    if (form.contains('суспензия')) return 'сусп.';
    if (form.contains('вакцина')) return 'вакцина';
    return form.length > 30 ? '${form.substring(0, 30)}...' : form;
  }

  /// Это рецептурный препарат?
  bool get isPrescription {
    return releaseConditions.toLowerCase().contains('рецепт');
  }

  /// Это вакцина?
  bool get isVaccine {
    return pharmacologicalGroup.toLowerCase().contains('вакцин');
  }

  @override
  String toString() {
    return 'RegistryDrug(id: $id, tradeName: $tradeName, inn: $inn)';
  }
}

/// База данных реестра препаратов
class DrugRegistry {
  final String version;
  final String source;
  final String lastUpdated;
  final int totalDrugs;
  final List<RegistryDrug> drugs;

  const DrugRegistry({
    required this.version,
    required this.source,
    required this.lastUpdated,
    required this.totalDrugs,
    required this.drugs,
  });

  factory DrugRegistry.fromJson(Map<String, dynamic> json) {
    // ⚠️ Фикс B-13: null-safe парсинг + per-item try/catch.
    final list = <RegistryDrug>[];
    final raw = json['drugs'] as List<dynamic>?;
    if (raw != null) {
      for (int i = 0; i < raw.length; i++) {
        try {
          list.add(RegistryDrug.fromJson(raw[i] as Map<String, dynamic>));
        } catch (e) {
          debugPrint('⚠️ Ошибка парсинга препарата реестра #$i: $e');
        }
      }
    }
    final total = (json['total_drugs'] as num?)?.toInt() ?? list.length;
    return DrugRegistry(
      version: json['version'] as String? ?? '1.0',
      source: json['source'] as String? ?? 'unknown',
      lastUpdated: json['last_updated'] as String? ?? '',
      totalDrugs: total,
      drugs: list,
    );
  }

  /// Получить препараты для конкретного животного
  List<RegistryDrug> getDrugsForAnimal(String animalName) {
    return drugs.where((d) => d.isForAnimal(animalName)).toList();
  }

  /// Поиск по названию
  List<RegistryDrug> searchByName(String query) {
    if (query.isEmpty) return [];
    final lowerQuery = query.toLowerCase();
    return drugs
        .where((d) =>
            d.tradeName.toLowerCase().contains(lowerQuery) ||
            d.inn.toLowerCase().contains(lowerQuery))
        .toList();
  }

  /// Получить препараты по фармгруппе
  List<RegistryDrug> getByPharmacologicalGroup(String group) {
    return drugs
        .where((d) => d.pharmacologicalGroup.toLowerCase().contains(group.toLowerCase()))
        .toList();
  }

  /// Получить все вакцины
  List<RegistryDrug> get vaccines => drugs.where((d) => d.isVaccine).toList();

  /// Получить все рецептурные препараты
  List<RegistryDrug> get prescriptionDrugs =>
      drugs.where((d) => d.isPrescription).toList();

  /// Статистика по животным
  Map<String, int> get animalStats {
    final stats = <String, int>{};
    for (final drug in drugs) {
      for (final animal in drug.animals) {
        stats[animal] = (stats[animal] ?? 0) + 1;
      }
    }
    return stats;
  }
}
