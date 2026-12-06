/// Утилита для парсинга концентрации из состава препарата
class ConcentrationParser {
  /// Парсит концентрацию из текста состава
  /// Возвращает Map с названием вещества и концентрацией в мг/мл
  static Map<String, double> parseFromComposition(String composition) {
    final result = <String, double>{};
    if (composition.isEmpty) return result;

    final lower = composition.toLowerCase();

    // Паттерны для поиска концентрации
    // "в 1 мл ... содержит 100 мг ..."
    // "в качестве действующего вещества ... - 100 мг"
    // "... 100 мг/мл ..."
    // "... 100 мг в 1 мл"

    final patterns = [
      // "в 1 мл ... содержит X мг"
      RegExp(r'в\s*1\s*мл[^.]*?(\d+(?:[.,]\d+)?)\s*мг'),
      // "X мг/мл"
      RegExp(r'(\d+(?:[.,]\d+)?)\s*мг\s*[/\\]\s*мл'),
      // "X мг в 1 мл"
      RegExp(r'(\d+(?:[.,]\d+)?)\s*мг[^.]*?в\s*1\s*мл'),
      // "содержит ... X мг"
      RegExp(r'содержит[^.]*?(\d+(?:[.,]\d+)?)\s*мг'),
      // "... - X мг/мл"
      RegExp(r'[—–-]\s*(\d+(?:[.,]\d+)?)\s*мг\s*[/\\]\s*мл'),
    ];

    for (final pattern in patterns) {
      final match = pattern.firstMatch(lower);
      if (match != null) {
        final value = double.tryParse(match.group(1)!.replaceAll(',', '.'));
        if (value != null && value > 0) {
          // Пытаемся определить вещество
          final substance = _extractSubstance(composition);
          if (substance.isNotEmpty) {
            result[substance] = value;
          } else {
            result['main'] = value;
          }
          break;
        }
      }
    }

    return result;
  }

  /// Извлекает название активного вещества из состава
  static String _extractSubstance(String composition) {
    // Ищем паттерны типа "флорфеникола", "амоксициллин" и т.д.
    final substancePattern = RegExp(
      r'(?:действующ(?:его|ее|им)\s*(?:веществ(?:а|о)|веществом)[^.]*)?'
      r'(\b[a-zа-яё]{4,}(?:ин|ол|ил|ид|ан|он|ат|ит)?\b)'
      r'\s*[—–-]?\s*(\d+(?:[.,]\d+)?)\s*мг',
      caseSensitive: false,
    );

    final match = substancePattern.firstMatch(composition);
    if (match != null) {
      return match.group(1)!.toLowerCase().trim();
    }

    return '';
  }

  /// Парсит концентрацию из поля дозировки
  static double parseFromDosageField(String dosage) {
    if (dosage.isEmpty) return 0;

    // "100 мг" -> 100 мг/мл (предполагаем)
    // "100 мг/мл" -> 100
    // "10%" -> 100 мг/мл (10% = 100 мг/мл для многих веществ)

    final lower = dosage.toLowerCase();

    // "X мг/мл"
    final mgPerMl = RegExp(r'(\d+(?:[.,]\d+)?)\s*мг\s*[/\\]\s*мл');
    var match = mgPerMl.firstMatch(lower);
    if (match != null) {
      return double.tryParse(match.group(1)!.replaceAll(',', '.')) ?? 0;
    }

    // "X%" - конвертируем в мг/мл (примерно)
    final percent = RegExp(r'(\d+(?:[.,]\d+)?)\s*%');
    match = percent.firstMatch(lower);
    if (match != null) {
      final pct = double.tryParse(match.group(1)!.replaceAll(',', '.')) ?? 0;
      // 1% ≈ 10 мг/мл (приблизительно)
      return pct * 10;
    }

    // "X мг" без указания объёма
    final mgOnly = RegExp(r'(\d+(?:[.,]\d+)?)\s*мг');
    match = mgOnly.firstMatch(lower);
    if (match != null) {
      final value = double.tryParse(match.group(1)!.replaceAll(',', '.'));
      if (value != null) {
        // Если указано "100 мг" без объёма, предполагаем что это в 1 мл
        // Но это может быть и в таблетке
        return value;
      }
    }

    return 0;
  }

  /// Парсит концентрацию из состава для конкретного вещества
  ///
  /// ⚠ Фикс VV-038 (ревью 26.11.2026): МНН раньше интерполировался в RegExp
  /// как есть. В реестре есть составы с метасимволами — «инсулин двухфазный
  /// [человеческий генно-инженерный]» (ВИНСУВЕТ микс 30/70), «бензилдиметил
  /// [3-(миристоиламино)пропил]аммония…» (МИСТИН®/Аргумистин®), «3-(2,2,2-
  /// триметилгидразиний)…» (Эмидонол) — скобки и диапазоны ломали компиляцию
  /// паттерна (FormatException прямо в расчёте дозы реестровой ветки) или
  /// матчили не то. Теперь МНН экранируется (RegExp.escape) и получает левую
  /// границу слова.
  ///
  /// Граница — НЕ `\b`: в Dart `\w` покрывает только ASCII (см. комментарий
  /// к _tokenize в symptom_search_service), кириллица под него не попадает —
  /// `\b` вообще не сматчил бы русское МНН. Поэтому явная проверка «слева не
  /// буква/цифра». Правая граница НЕ ставится: составы склоняют МНН
  /// («…эмидонолА 50 мг»), хвостовые буквы легальны.
  /// Единица сразу после числа в составе. Короткие токены (мг/мкг/МЕ/ME/
  /// IU/ЕД) требуют справа НЕ-букву («2 месяца» — не МЕ), развёрнутое
  /// «международн(ых единиц)» матчится префиксом.
  static const String _unitToken =
      r'(?:мг|мкг|ме|me|iu|ед)(?![а-яёa-z])|международн';

  static double parseConcentrationForSubstance(String composition, String inn) {
    if (composition.isEmpty || inn.isEmpty) return 0;

    final lower = composition.toLowerCase();
    final innLower = inn.toLowerCase().trim();

    // Экранированное МНН + левая граница слова (не \b — см. докблок выше).
    final escapedInn = RegExp.escape(innLower);
    const wordStart = r'(?:^|[^a-zа-яё0-9])';

    // ⚠ Фикс VV-060 (ревью 27.11.2026): считываем ПЕРВОЕ «число +
    // единица» ПОСЛЕ названия вещества — единица решает, существует ли
    // вообще мг-концентрация. Раньше парсер сканировал состав до первого
    // «N мг» ЛЮБОГО следующего вещества: если собственная концентрация
    // записана в МЕ («30000 ME», «100000 международных единиц»), парсер её
    // игнорировал и подсовывал чужие мг (Тривит: ретинол «30000 ME»
    // получал «20 мг» витамина Е как «свою» концентрацию). Теперь:
    // единица МЕ/мкг/… → мг-концентрации нет, честный 0; МЕ-число при
    // этом забирает parseMeConcentrationForSubstance.
    final afterInn = RegExp(
        '$wordStart$escapedInn[^.]*?(\\d[\\d\\s.,]*?)\\s*($_unitToken)');
    final m = afterInn.firstMatch(lower);
    if (m != null) {
      if (m.group(2) != 'мг') return 0;
      final value = _parseLooseNumber(m.group(1)!);
      if (value != null && value > 0) return value;
    }

    // «X мг ... вещество» — число ПЕРЕД названием вещества (как раньше).
    final beforeInn =
        RegExp('(\\d+(?:[.,]\\d+)?)\\s*мг[^.]*?$wordStart$escapedInn');
    final m2 = beforeInn.firstMatch(lower);
    if (m2 != null) {
      return double.tryParse(m2.group(1)!.replaceAll(',', '.')) ?? 0;
    }

    return 0;
  }

  /// ⚠ Task 264, ревью п.1 (VV-068): первая единица «число + единица»,
  /// относящаяся к целевому веществу — число ПОСЛЕ названия (приоритет,
  /// как в мг-ветке VV-060), иначе число ПЕРЕД ним («4.000.000 ME
  /// колистина сульфата»). '' — вещество или его число в составе не
  /// найдены.
  ///
  /// Легальность fallback-парсера (см. VetProvider._calculateFromRegistry):
  /// parseFromComposition() берёт ПЕРВОЕ «N мг» из состава БЕЗОТНОСИТЕЛЬНО
  /// вещества, поэтому он допустим только когда собственная концентрация
  /// вещества реально записана в мг. Если первая единица вещества мкг/МЕ/
  /// ЕД/IU («Сурфагон Ультра»: гонадорелин 50,0 мкг + нипагин 0,5 мг —
  /// fallback хватал 0,5 мг консерванта, недоза ×10; «Спировет»:
  /// спирамицин 600 000 МЕ + бензиловый спирт 41,6 мг) — fallback
  /// запрещён, fail closed. «международн» (развёрнутые международные
  /// единицы) — тоже не мг.
  static String firstUnitForSubstance(String composition, String inn) {
    if (composition.isEmpty || inn.isEmpty) return '';

    final lower = composition.toLowerCase();
    final innLower = inn.toLowerCase().trim();
    final escapedInn = RegExp.escape(innLower);
    const wordStart = r'(?:^|[^a-zа-яё0-9])';

    // Число + единица ПОСЛЕ названия вещества (тот же паттерн, что в
    // parseConcentrationForSubstance — единица решает всё).
    final afterInn = RegExp(
      '$wordStart$escapedInn[^.]*?(\\d[\\d\\s.,]*?)\\s*($_unitToken)',
    );
    final m = afterInn.firstMatch(lower);
    if (m != null) return m.group(2)!;

    // Число + единица ПЕРЕД названием вещества — в отличие от мг-ветки
    // здесь ЛЮБАЯ единица (мг/мкг/МЕ/…): решаем, чей это число, а не
    // ищем только мг.
    final beforeInn =
        RegExp('(\\d[\\d\\s.,]*?)\\s*($_unitToken)[^.]*?$wordStart$escapedInn');
    final m2 = beforeInn.firstMatch(lower);
    if (m2 != null) return m2.group(2)!;

    return '';
  }

  /// Число из «сырого» фрагмента состава: пробелы и точки-разделители
  /// тысяч («1 200 000 МЕ», «4.000.000 ME»), запятая — десятичный
  /// разделитель («200,0 мг»).
  static double? _parseLooseNumber(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    // Task 265: \s в ECMAScript-RegExp покрывает NBSP/NNBSP, которые
    // реально встречаются в реестре («1\u00a0200 000 МЕ» у Димоксана WS) —
    // простой replaceAll(' ') их не убирал и число терялось.
    s = s.replaceAll(RegExp(r'\s'), '');
    // Task 266 (доводка Task 265): «0.125»/«0,125» — ДЕСЯТИЧНЫЕ с ведущим
    // нулём, а не «125 тысячных». Группа из 3 цифр после точки у числа с
    // ВЕДУЩИМ НУЛЁМ не может быть разделителем тысяч — иначе запись
    // потеряла бы смысл. Проверяем ДО паттерна тысяч: «0.125» под него
    // формально подпадает (одна точка, три цифры) и превратился бы в 125
    // (передоз ×1000). В базе таких записей сейчас нет — страховка от
    // будущих данных реестра (инсулины/пенициллины пишут именно так).
    if (RegExp(r'^0[.,]\d{1,}$').hasMatch(s)) {
      return double.tryParse(s.replaceAll(',', '.'));
    }
    if (RegExp(r'^\d{1,3}(?:\.\d{3})+$').hasMatch(s)) {
      // Одна-две точки по три цифры — это разделители тысяч («2.500» = 2500),
      // а не десятичная точка.
      s = s.replaceAll('.', '');
    } else if ('.'.allMatches(s).length > 1) {
      s = s.replaceAll('.', '');
    }
    s = s.replaceAll(',', '.');
    return double.tryParse(s);
  }

  /// ⚠ Фикс VV-060 (ревью 27.11.2026): МЕ-концентрация вещества из
  /// состава. Реестровые составы пишут её кто как горазд: латиницей
  /// («30000 ME»), кириллицей («10000 МЕ»), развёрнуто («100000
  /// международных единиц (ME)») и с разделителями тысяч («4.000.000 ME
  /// колистина сульфата», «1 200 000 МЕ»). Как и в мг-ветке, единица
  /// ПЕРВОГО числа после (или перед) названием вещества решает всё:
  /// мг-числа чужих веществ сюда не попадают. 0 — МЕ-концентрации нет.
  static double parseMeConcentrationForSubstance(
      String composition, String inn) {
    if (composition.isEmpty || inn.isEmpty) return 0;

    final lower = composition.toLowerCase();
    final innLower = inn.toLowerCase().trim();

    // Экранированное МНН + левая граница слова (не \b — см. докблок выше).
    final escapedInn = RegExp.escape(innLower);
    const wordStart = r'(?:^|[^a-zа-яё0-9])';

    final patterns = [
      // «ретинола ацетат (витамин А) - 30000 ME» — число после вещества
      RegExp(
          '$wordStart$escapedInn[^.]*?(\\d[\\d\\s.,]*?)\\s*($_unitToken)'),
      // «4.000.000 ME колистина сульфата» — число перед веществом
      RegExp(
          '(\\d[\\d\\s.,]*?)\\s*($_unitToken)[^.]*?$wordStart$escapedInn'),
    ];

    for (final pattern in patterns) {
      final match = pattern.firstMatch(lower);
      if (match != null) {
        // Первое число несёт МГ/МКГ — МЕ-концентрации у вещества нет:
        // «пропранолол - 50 мг, окситоцин - 30 ME» — для пропранолола
        // 50 мг не является МЕ-концентрацией.
        final unit = match.group(2)!;
        if (unit == 'мг' || unit == 'мкг') continue;
        final value = _parseLooseNumber(match.group(1)!);
        if (value != null && value > 0) return value;
      }
    }

    return 0;
  }

  /// Определяет единицу измерения концентрации
  ///
  /// ⚠ Task 264, ревью п.9: ЯВНЫЕ единицы (мг/мл, мкг/мл, МЕ/мл, МЕ/г)
  /// проверяются первыми, '%' — последний fallback. Раньше '%' стоял
  /// раньше МЕ/мл: 3 реестровых состава «МЕ/мл + %» (ВЕРРЕС-КЛОСТ-СВ,
  /// КОГЛАМУН, КОГЛАВАКС — МЕ-анатоксины + адъювант 0,4-0,6 %) получали
  /// ярлык «%», и примечание рисовало «÷ 2,0 %» вместо «÷ 2,0 МЕ/мл».
  /// Составы «мг/мл + %» (14 записей: Кормедан-S, Пропалин® — процент
  /// вспомогательного компонента) и так матчились первыми — порядок
  /// закреплён тестом.
  static String getConcentrationUnit(String composition) {
    final lower = composition.toLowerCase();

    if (lower.contains('мг/мл') || lower.contains('мг в 1 мл')) {
      return 'мг/мл';
    }
    if (lower.contains('мкг/мл')) {
      return 'мкг/мл';
    }
    // ⚠ Фикс VV-061 (ревью 27.11.2026): МЕ пишут и латиницей, и с
    // пробелами — «ME/мл», «IU/ml», «ЕД/мл», «ME в 1 мл». Раньше
    // матчились только кириллические «ме/мл»/«ме в 1 мл» — латиница
    // давала пустой ярлык (в реестре составы витаминов сплошь «ME»).
    if (lower.contains('ме/мл') ||
        lower.contains('ме в 1 мл') ||
        RegExp(r'(?:ме|me|iu|ед)\s*[/\\]\s*(?:мл|ml)').hasMatch(lower) ||
        RegExp(r'(?:ме|me|iu|ед)\s+в\s+1\s+мл').hasMatch(lower)) {
      return 'МЕ/мл';
    }
    // Task 264, ревью п.9: МЕ/г — явная МЕ-запись премиксов («витамин А
    // 60000 МЕ/г», 148 реестровых составов) — тоже раньше «%».
    if (RegExp(r'(?:ме|me|iu|ед)\s*[/\\]\s*(?:г|g)(?![а-яёa-z])')
        .hasMatch(lower)) {
      return 'МЕ/г';
    }
    if (lower.contains('мг/табл') || lower.contains('мг в таблетке')) {
      return 'мг/таб';
    }
    if (lower.contains('%')) {
      return '%';
    }

    // Не удаётся определить единицу — возвращаем пустую строку
    return '';
  }
}
