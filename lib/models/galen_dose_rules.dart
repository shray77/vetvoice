/// Нормализованные дозовые правила для карточек, добавленных из реестра Галена.
///
/// Источник `assets/data/galen_dose_rules.json`. Здесь сохранены дословные
/// фрагменты инструкций; числовой калькулятор их не использует напрямую —
/// это honest-слой для карточки и для будущего расчёта по единицам.
class GalenDoseRules {
  final int count;
  final String source;
  final Map<String, GalenDoseEntry> _byName;

  const GalenDoseRules({
    this.count = 0,
    this.source = '',
    Map<String, GalenDoseEntry> byName = const {},
  }) : _byName = byName;

  static const empty = GalenDoseRules();

  factory GalenDoseRules.fromJson(Map<String, dynamic> json) {
    final raw = json['rules'] as List<dynamic>? ?? const [];
    final map = <String, GalenDoseEntry>{};
    for (final e in raw) {
      if (e is! Map) continue;
      final entry = GalenDoseEntry.fromJson(Map<String, dynamic>.from(e));
      map[_norm(entry.name)] = entry;
    }
    return GalenDoseRules(
      count: (json['count'] as num?)?.toInt() ?? map.length,
      source: json['source'] as String? ?? '',
      byName: map,
    );
  }

  GalenDoseEntry? find(String name) => _byName[_norm(name)];

  static String _norm(String s) =>
      s.toLowerCase().replaceAll('ё', 'е').replaceAll('®', '').trim();
}

class GalenDoseEntry {
  final int id;
  final String name;
  final String inn;
  final List<String> animals;
  final String form;
  final String formType;
  final String doseUnit;
  final bool calculatorApplicable;
  final Map<String, dynamic> sourceFixedDose;
  final List<GalenDoseRule> rules;

  const GalenDoseEntry({
    this.id = 0,
    this.name = '',
    this.inn = '',
    this.animals = const [],
    this.form = '',
    this.formType = '',
    this.doseUnit = '',
    this.calculatorApplicable = false,
    this.sourceFixedDose = const {},
    this.rules = const [],
  });

  factory GalenDoseEntry.fromJson(Map<String, dynamic> json) {
    final rulesRaw = json['rules'] as List<dynamic>? ?? const [];
    return GalenDoseEntry(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: json['name'] as String? ?? '',
      inn: json['inn'] as String? ?? '',
      animals: (json['animals'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      form: json['form'] as String? ?? '',
      formType: json['form_type'] as String? ?? '',
      doseUnit: json['dose_unit'] as String? ?? '',
      calculatorApplicable: json['calculator_applicable'] as bool? ?? false,
      sourceFixedDose:
          Map<String, dynamic>.from(json['source_fixed_dose'] as Map? ?? {}),
      rules: rulesRaw
          .whereType<Map>()
          .map((e) => GalenDoseRule.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

class GalenDoseRule {
  /// g_per_t_feed | kg_per_t_feed | mg_per_t_feed | ml_per_l_water |
  /// g_per_l_water | ml_per_kg | ml_per_100kg | ml_per_animal |
  /// mg_per_kg | g_per_kg | mcg_per_kg | iu_per_kg |
  /// iu_per_ml_concentration | iu_per_animal | per_animal | fixed_text
  final String kind;
  final String sourceKey;
  final String text;

  const GalenDoseRule({this.kind = '', this.sourceKey = '', this.text = ''});

  factory GalenDoseRule.fromJson(Map<String, dynamic> json) => GalenDoseRule(
        kind: json['kind'] as String? ?? '',
        sourceKey: json['source_key'] as String? ?? '',
        text: json['text'] as String? ?? '',
      );
}
