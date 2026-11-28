// SymptomSearchService — поиск препаратов по показаниям/симптомам.
//
// Использует обратный индекс: для каждого ключевого слова из indications
// хранится список drug_id. При поиске — пересекаем множества.
//
// Источник данных: drugs_calc.json → drug.indications
//
// Использование:
//   final svc = SymptomSearchService();
//   await svc.init();
//   final results = svc.search('рвота у собаки');
//   // results: [{ drug: CalcDrug, score: 3, matched_terms: ['рвота', 'собак'] }]
//
// Алгоритм поиска:
//   1. Нормализуем запрос: lower-case, удаление пунктуации
//   2. Токенизация: разбиваем на слова, убираем стоп-слова
//   3. Для каждого токена ищем в обратном индексе
//   4. Сортируем по количеству совпадений (score)
//   5. Возвращаем top-N результатов

import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../models/calc_drug.dart';
import 'drug_loader_service.dart';

class SearchResult {
  final CalcDrug drug;
  final int score;             // количество совпавших токенов
  final List<String> matchedTerms;

  const SearchResult({
    required this.drug,
    required this.score,
    required this.matchedTerms,
  });
}

class SymptomSearchService {
  // v1.16.1: синглтон. Раньше индекс строился заново при каждом открытии
  // экрана (парсинг 7 МБ drugs_calc.json на главном изоляте) — экран
  // «висел» на спиннере и казался сломанным.
  SymptomSearchService._internal();
  static final SymptomSearchService _instance = SymptomSearchService._internal();
  factory SymptomSearchService() => _instance;

  static const String _assetPath = 'assets/data/drugs_calc.json';

  // Стоп-слова — не индексируем
  static const Set<String> _stopWords = {
    'и', 'или', 'не', 'на', 'в', 'с', 'по', 'для', 'при', 'к', 'от',
    'до', 'из', 'у', 'о', 'об', 'за', 'что', 'это', 'как', 'так',
    'the', 'a', 'an', 'of', 'for', 'and', 'or', 'to', 'in', 'on',
    'at', 'by', 'with', 'from', 'as',
  };

  final Map<String, Set<int>> _index = {};  // token -> {drug_id, ...}
  final Map<int, CalcDrug> _drugs = {};     // drug_id -> CalcDrug
  bool _isLoaded = false;
  bool _isLoading = false;

  // Task 264, ревью п.16: текст последней ошибки init(). Раньше пустой
  // getRawJson (null) молча считался «успехом» — UI показывал «Ничего
  // не найдено», хотя база даже не открывалась. Теперь сервис честно
  // сообщает «не загрузилось», а экран рисует error-state, не пустой
  // результат.
  @visibleForTesting
  String? lastError;

  // Task 264, ревью п.16: мемоизация in-flight Future (паттерн
  // FavoritesService/VetProvider) — параллельные init() делят одну
  // загрузку. Без этого второй экран, открытый пока индекс строится,
  // получал мгновенный «пустой» ответ и рисовал ложный error-state.
  Future<void>? _initFuture;

  bool get isLoaded => _isLoaded;
  bool get isLoading => _isLoading;
  int get indexedDrugs => _drugs.length;

  /// Загрузить базу и построить индекс.
  ///
  /// Сырой JSON берётся из кеша DrugLoaderService (уже прочитан при старте),
  /// тяжёлый jsonDecode уходит в background-isolate.
  ///
  /// ⚠ Фикс VV-042 (ревью 26.11.2026): раньше в compute() уходил ТОЛЬКО
  /// jsonDecode — цикл по ~7 МБ / тысячам CalcDrug.fromJson и _tokenize()
  /// (с новым RegExp на каждый вызов) оставался на главном изоляте и
  /// морозил UI на секунды. Теперь в изолят уходит ВСЯ работа: decode +
  /// fromJson + построение обратного индекса — назад прилетает готовый
  /// индекс (_SymptomIndex). Публичный API сервиса не изменился.
  Future<void> init() {
    if (_isLoaded) return Future<void>.value();
    final inFlight = _initFuture;
    if (inFlight != null) return inFlight; // параллельный вызов ждёт ту же загрузку
    final future = _init();
    _initFuture = future;
    return future;
  }

  Future<void> _init() async {
    _isLoading = true;
    lastError = null;
    try {
      final jsonString = await DrugLoaderService.getRawJson(_assetPath);
      if (jsonString == null) {
        // Task 264, ревью п.16: не молчим — это ошибка загрузки, а не
        // «пустой результат поиска».
        lastError = 'Нет доступа к базе поиска ($_assetPath)';
        debugPrint('SymptomSearch: нет доступа к $_assetPath');
        return;
      }
      final built = await compute(_buildSymptomIndex, jsonString);
      _index
        ..clear()
        ..addAll(built.index);
      _drugs
        ..clear()
        ..addAll(built.drugs);
      _isLoaded = true;
      final skippedNote =
          built.skipped > 0 ? ' (пропущено записей: ${built.skipped})' : '';
      debugPrint('SymptomSearch: ${_drugs.length} drugs, '
          '${_index.length} unique tokens$skippedNote');
    } catch (e) {
      debugPrint('SymptomSearch init error: $e');
      lastError = 'Ошибка загрузки базы поиска: $e';
    } finally {
      _isLoading = false;
      _initFuture = null; // неудача не мемоизируется — «Повторить» реально ретраит
    }
  }

  // VV-042: статические финальные RegExp — раньше _tokenize создавал
  // НОВЫЕ RegExp на каждый вызов (тысячи раз при индексации базы и потом
  // на каждый поиск).
  static final RegExp _punctuationRegExp =
      RegExp(r'[^\p{L}\p{N}\s\-]', unicode: true);
  static final RegExp _whitespaceRegExp = RegExp(r'\s+');

  /// Токенизация текста: lower-case, удаление пунктуации, фильтр стоп-слов.
  ///
  /// v1.16.2 КРИТИЧЕСКИЙ ФИКС: раньше был RegExp(r'[^\w\s\-]') — в Dart
  /// `\w` это ТОЛЬКО ASCII [A-Za-z0-9_], русские буквы под класс НЕ подходят,
  /// поэтому вся кириллица заменялась пробелами: и индекс, и запрос
  /// превращались в пустоту → поиск всегда возвращал 0 результатов.
  /// Теперь юникодный класс \p{L}\p{N} (unicode: true) — буквы всех
  /// алфавитов, включая кириллицу, остаются в токенах.
  ///
  /// VV-042: метод статический — используется и в background-isolate
  /// (_buildSymptomIndex), и в search().
  static List<String> _tokenize(String text) {
    final lower = text.toLowerCase();
    // Удаляем пунктуацию, оставляем буквы/цифры/пробелы/дефис
    final cleaned = lower.replaceAll(_punctuationRegExp, ' ');
    final tokens = cleaned.split(_whitespaceRegExp).where((t) => t.isNotEmpty);
    // Фильтр стоп-слов и слишком коротких
    return tokens
        .where((t) => t.length >= 3 && !_stopWords.contains(t))
        .toList();
  }

  /// Поиск препаратов по запросу.
  ///
  /// Возвращает список, отсортированный по убыванию score.
  /// [limit] — максимальное число результатов (по умолчанию 20).
  List<SearchResult> search(String query, {int limit = 20}) {
    if (!_isLoaded || query.trim().isEmpty) return [];

    final tokens = _tokenize(query);
    if (tokens.isEmpty) return [];

    // Подсчёт совпадений для каждого препарата
    final Map<int, int> scores = {};        // drug_id -> score
    final Map<int, Set<String>> matched = {}; // drug_id -> matched terms

    void addScore(int id, int points, String term) {
      scores[id] = (scores[id] ?? 0) + points;
      matched.putIfAbsent(id, () => {}).add(term);
    }

    for (final token in tokens) {
      // За один проход по токену препарат получает максимум одну оценку
      // за этот токен (точное совпадение сильнее префиксного).
      final exact = _index[token];
      if (exact != null) {
        for (final id in exact) {
          addScore(id, 2, token); // точное = 2 очка
        }
      }
      // Префиксные совпадения: токены индекса, начинающиеся с запроса,
      // и наоборот (префиксная морфология: «кошки» найдёт «кошк*»).
      final queryPrefix = token.length >= 5 ? token.substring(0, 4) : token;
      _index.forEach((key, ids) {
        if (key == token) return;
        final keyMatches =
            key.startsWith(token) ||
            (queryPrefix.length >= 4 && key.startsWith(queryPrefix));
        if (keyMatches) {
          for (final id in ids) {
            // Если уже есть точное совпадение этого токена — не дублируем
            if (exact != null && exact.contains(id)) continue;
            addScore(id, 1, token); // частичное/морфологическое = 1 очко
          }
        }
      });
    }

    // Сортируем по score (убывание)
    final sortedIds = scores.keys.toList()
      ..sort((a, b) => scores[b]!.compareTo(scores[a]!));

    return sortedIds.take(limit).map((id) {
      return SearchResult(
        drug: _drugs[id]!,
        score: scores[id]!,
        matchedTerms: matched[id]!.toList(),
      );
    }).toList();
  }

  /// Получить популярные поисковые запросы (для подсказок).
  List<String> get popularQueries => [
    'рвота у собаки',
    'понос у кошки',
    'глисты у кота',
    'блохи у собаки',
    'кашель у собаки',
    'ушная инфекция',
    'глазные капли',
    'обезболивающее',
    'антибиотик широкого спектра',
    'противовоспалительное',
    'температура у коровы',
    'мастит у коровы',
    'копытная гниль',
    'вакцина от бешенства',
    'дегельминтизация',
  ];
}

/// Готовый обратный индекс симптомов: строится ЦЕЛИКОМ в background-isolate
/// (VV-042) и одним сообщением возвращается на главный изолят.
class _SymptomIndex {
  final Map<String, Set<int>> index; // token -> {drug_id, ...}
  final Map<int, CalcDrug> drugs;   // drug_id -> CalcDrug
  final int skipped;                // записи, которые не удалось распарсить

  const _SymptomIndex({
    required this.index,
    required this.drugs,
    required this.skipped,
  });
}

/// Top-level функция для compute(): jsonDecode + CalcDrug.fromJson +
/// построение обратного индекса — всё целиком в background-isolate (VV-042),
/// главный изолят получает готовую структуру и не морозится.
_SymptomIndex _buildSymptomIndex(String jsonString) {
  final data = jsonDecode(jsonString) as Map<String, dynamic>;
  final drugsList = data['drugs_calc'] as List<dynamic>? ?? [];

  final index = <String, Set<int>>{};
  final drugs = <int, CalcDrug>{};
  var skipped = 0;

  for (final drugJson in drugsList) {
    try {
      final drug = CalcDrug.fromJson(drugJson as Map<String, dynamic>);
      drugs[drug.id] = drug;

      // Индексируем indications + name + inn + category
      final text =
          '${drug.indications} ${drug.name} ${drug.inn} ${drug.category}';
      for (final token in SymptomSearchService._tokenize(text)) {
        index.putIfAbsent(token, () => {}).add(drug.id);
        // Префиксная форма (первые 4 буквы) — покрывает русскую
        // морфологию: «кошка»/«кошки»/«кошке» → общий префикс «кошк».
        if (token.length >= 5) {
          index.putIfAbsent(token.substring(0, 4), () => {}).add(drug.id);
        }
      }
    } catch (e) {
      skipped++;
      debugPrint('SymptomSearch: skip drug: $e');
    }
  }

  return _SymptomIndex(index: index, drugs: drugs, skipped: skipped);
}
