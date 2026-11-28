// SymptomSearchScreen — поиск препаратов по симптомам/показаниям.
//
// Killer feature для диагностики: ветврач вводит «рвота у собаки» —
// получает список препаратов с противорвотным действием.
//
// Логика:
//   - Строит обратный индекс по drug.indications + name + inn + category
//   - При вводе — пересекает множества, сортирует по релевантности
//   - Показывает топ-20 результатов с цветными карточками
//   - Подсказки популярных запросов
//
// Зависимости:
//   - SymptomSearchService (lib/services/symptom_search_service.dart)
//   - AppTheme (lib/utils/app_theme.dart)
//   - CalcDrug (lib/models/calc_drug.dart)

import 'dart:async';

import 'package:flutter/material.dart';
import '../models/calc_drug.dart';
import '../services/symptom_search_service.dart';
import '../utils/app_theme.dart';
import '../widgets/common/app_scaffold.dart';
import '../widgets/common/haptics.dart';
import '../widgets/common/skeleton.dart';

class SymptomSearchScreen extends StatefulWidget {
  final void Function(CalcDrug)? onDrugSelected;

  const SymptomSearchScreen({super.key, this.onDrugSelected});

  @override
  State<SymptomSearchScreen> createState() => _SymptomSearchScreenState();
}

class _SymptomSearchScreenState extends State<SymptomSearchScreen> {
  final SymptomSearchService _searchService = SymptomSearchService();
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  List<SearchResult> _results = [];
  bool _isLoading = true;
  bool _hasSearched = false;

  /// B2 (аудит 26.11.2026): при ошибке init() скелетон висел вечно
  /// (флаг сбрасывался только после успешного await), а поле ввода
  /// оставалось недоступным. Теперь — error-state с «Повторить».
  bool _initFailed = false;

  /// Task 264, ревью п.10: отменяемый debounce-таймер. Раньше тут был
  /// голый Future.delayed(300мс): без отмены он стрелял _performSearch
  /// уже после dispose экрана (setState на мёртвом State).
  Timer? _debounceTimer;

  @override
  void initState() {
    super.initState();
    _initSearch();
  }

  Future<void> _initSearch() async {
    // Повторный запуск (кнопка «Повторить») возвращает скелетон;
    // первый — из initState, он уже на экране.
    if (mounted && !_isLoading) setState(() => _isLoading = true);
    try {
      await _searchService.init();
    } catch (e) {
      // init() сервиса ошибок не бросает, но на всякий случай ловим —
      // error-state ниже по isLoaded закрывает и этот путь.
      debugPrint('SymptomSearch init error: $e');
    } finally {
      // B2: _isLoading сбрасывается ВСЕГДА — и при ошибке тоже
      // (плюс mounted-гвард: setState после dispose).
      // Task 264, ревью п.16: раньше пустой getRawJson (null) молча
      // считался «успехом» — экран рисовал «Ничего не найдено», хотя
      // база даже не открылась. Теперь честный error-state: сервис
      // выставляет lastError, экран смотрит isLoaded.
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _initFailed = !_searchService.isLoaded;
      });
    }
  }

  @override
  void dispose() {
    // Task 264, ревью п.10: отложенный поиск отменяется вместе с экраном
    _debounceTimer?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _performSearch(String query) {
    if (query.trim().isEmpty) {
      setState(() {
        _results = [];
        _hasSearched = false;
      });
      return;
    }
    setState(() {
      _results = _searchService.search(query, limit: 30);
      _hasSearched = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AppScaffold(
      title: 'Поиск по симптомам',
      // Фаза 3: вместо спиннера — каркас списка результатов (видна форма
      // будущего контента, а не «подвисание»).
      body: _isLoading
          ? const SkeletonList()
          : _initFailed
              ? _buildInitError()
              : Column(
                  children: [
                    // Поле поиска
                    Container(
                      padding: const EdgeInsets.all(AppTheme.paddingMedium),
                      child: TextField(
                        controller: _controller,
                        focusNode: _focusNode,
                        autofocus: true,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                        decoration: InputDecoration(
                          // C10: labelText — после ввода видно, что это
                          // за поле (hint при вводе исчезает).
                          labelText: 'Симптом, диагноз или МНН',
                          hintText: 'Что у пациента? Например: рвота у собаки',
                          hintStyle: TextStyle(
                              color: AppTheme.textTertiary, fontSize: 14),
                          prefixIcon:
                                Icon(Icons.search, color: AppTheme.safeGreen),
                          suffixIcon: _controller.text.isNotEmpty
                              ? IconButton(
                                  // D3: подпись для иконки-крестика.
                                  tooltip: 'Очистить поиск',
                                  icon: Icon(Icons.clear,
                                      color: AppTheme.textSecondary),
                                  onPressed: () {
                                    _controller.clear();
                                    _performSearch('');
                                  },
                                )
                              : null,
                          // v1.16: filled/fillColor убраны — наследуют theme-aware inputDecorationTheme
                          border: OutlineInputBorder(
                            borderRadius:
                                BorderRadius.circular(AppTheme.radiusLarge),
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius:
                                BorderRadius.circular(AppTheme.radiusLarge),
                            borderSide:   BorderSide(
                                color: AppTheme.safeGreen, width: 2),
                          ),
                        ),
                        onSubmitted: _performSearch,
                        onChanged: (value) {
                          // Триггерим rebuild для suffixIcon
                          setState(() {});
                          // Дебаунс 300мс.
                          // Task 264, ревью п.10: отменяемый Timer
                          // (был Future.delayed без отмены — колбэк мог
                          // выстрелить после dispose экрана).
                          _debounceTimer?.cancel();
                          _debounceTimer =
                              Timer(const Duration(milliseconds: 300), () {
                            if (!mounted) return;
                            if (_controller.text == value) {
                              _performSearch(value);
                            }
                          });
                        },
                      ),
                    ),

                    // Результаты или подсказки
                    Expanded(
                      child: !_hasSearched
                          ? _buildSuggestions()
                          : _results.isEmpty
                              ? _buildNoResults()
                              : _buildResultsList(),
                    ),
                  ],
                ),
    );
  }

  /// B2: честный error-state — база поиска не инициализировалась,
  /// поле недоступно осознанно, с кнопкой «Повторить».
  Widget _buildInitError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.paddingLarge),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.search_off, size: 64, color: AppTheme.textTertiary),
            const SizedBox(height: 16),
            Text(
              'Не удалось загрузить базу поиска',
              style: Theme.of(context).textTheme.headlineMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Поиск по симптомам недоступен. Повторите попытку.',
              style: TextStyle(color: AppTheme.textSecondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _initSearch,
              icon: const Icon(Icons.refresh),
              label: const Text('Повторить'),
            ),
          ],
        ),
      ),
    );
  }

  /// Популярные запросы как подсказки
  Widget _buildSuggestions() {
    final popular = _searchService.popularQueries;
    // Task 264, ревью п.23: safeGreenDark — константа СВЕТЛОЙ темы,
    // на графите ≈2.7:1. Текст чипов — theme-aware акцент.
    // Task 264, ревью п.24: Colors.blue в инфобоксе — colorScheme.primary.
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accentTextColor =
        isDark ? AppTheme.safeGreenLight : AppTheme.safeGreenDark;
    final infoColor = Theme.of(context).colorScheme.primary;
    return ListView(
      padding: const EdgeInsets.all(AppTheme.paddingMedium),
      children: [
        Text(
          'Популярные запросы',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: AppTheme.textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: popular.map((q) {
            return ActionChip(
              label: Text(q),
              onPressed: () {
                _controller.text = q;
                _performSearch(q);
              },
              backgroundColor: AppTheme.safeGreen.withOpacity(0.1),
              side: BorderSide(
                  color: AppTheme.safeGreen.withOpacity(0.3), width: 1),
              labelStyle: TextStyle(color: accentTextColor),
            );
          }).toList(),
        ),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(AppTheme.paddingMedium),
          decoration: BoxDecoration(
            color: infoColor.withOpacity(0.05),
            borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
            border: Border.all(
                color: infoColor.withOpacity(0.2), width: 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.lightbulb_outline, color: infoColor, size: 20),
                  SizedBox(width: 8),
                  Text(
                    'Как это работает?',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              SizedBox(height: 8),
              Text(
                '• Поиск идёт по показаниям, МНН, названию и категории\n'
                '• Можно вводить симптомы («рвота»), диагнозы («пиодермия»)\n'
                '• Или действующие вещества («маропитант»)\n'
                '• Результаты отсортированы по релевантности',
                style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNoResults() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.search_off, size: 64, color: AppTheme.textTertiary),
          const SizedBox(height: 16),
          Text(
            'Ничего не найдено',
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 8),
          Text(
            'Попробуйте другие ключевые слова',
            // v1.19.0: Colors.grey[600] слеп в тёмной теме (тот же класс,
            // что чинили в избранном/истории в v1.17.0) — теперь токен.
            style: TextStyle(color: AppTheme.textTertiary),
          ),
        ],
      ),
    );
  }

  Widget _buildResultsList() {
    return ListView.builder(
      padding: const EdgeInsets.symmetric(
          horizontal: AppTheme.paddingMedium, vertical: 8),
      itemCount: _results.length,
      itemBuilder: (context, index) {
        final r = _results[index];
        return _SearchResultCard(
          result: r,
          rank: index + 1,
          onTap: () {
            if (widget.onDrugSelected != null) {
              // Фаза 3: подтверждение выбора препарата хаптиком.
              AppHaptics.confirm();
              widget.onDrugSelected!(r.drug);
              Navigator.pop(context);
            }
          },
        );
      },
    );
  }
}

class _SearchResultCard extends StatelessWidget {
  final SearchResult result;
  final int rank;
  final VoidCallback onTap;

  const _SearchResultCard({
    required this.result,
    required this.rank,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final drug = result.drug;
    final catColor = AppTheme.getCategoryColor(drug.category);
    final catIcon = AppTheme.getCategoryIcon(drug.category);
    // Task 264, ревью п.23: константа safeGreenDark светлой темы (≈2.7:1
    // на графите) — theme-aware акцент. Task 264, ревью п.24: чипы
    // совпавших терминов — Colors.blue в 11px (≈3.6:1) — primary-тема.
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scoreColor =
        isDark ? AppTheme.safeGreenLight : AppTheme.safeGreenDark;
    final termColor = Theme.of(context).colorScheme.primary;

    return Card(
      margin: const EdgeInsets.only(bottom: AppTheme.paddingSmall),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.paddingMedium),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Ранг
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: rank <= 3
                      ? AppTheme.warningOrange.withOpacity(0.2)
                      : AppTheme.backgroundGray,
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: Text(
                    '$rank',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: rank <= 3
                          ? AppTheme.warningOrange
                          : AppTheme.textSecondary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              // Цветовая полоска
              Container(
                width: 4,
                constraints: const BoxConstraints(minHeight: 60),
                decoration: BoxDecoration(
                  color: catColor,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 12),
              // Иконка
              Icon(catIcon, size: 22, color: catColor),
              const SizedBox(width: 8),
              // Контент
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            drug.name,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        // Score badge
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppTheme.safeGreen.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '★ ${result.score}',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: scoreColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (drug.inn.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          drug.inn,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.textTertiary,
                            fontStyle: FontStyle.italic,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    const SizedBox(height: 6),
                    // Бейдж категории + совпавшие термины
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        // C15: 9 → 11px (категория — критичные данные).
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: catColor.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            drug.category,
                            style: TextStyle(
                              fontSize: 11,
                              color: catColor,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        // Совпавшие термины
                        // C15: 9 → 11px (совпавшие симптомы — критичные данные).
                        ...result.matchedTerms.map((t) => Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 1),
                              decoration: BoxDecoration(
                                color: termColor.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(3),
                                border: Border.all(
                                    color: termColor.withOpacity(0.3),
                                    width: 0.5),
                              ),
                              child: Text(
                                t,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: termColor,
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            )),
                      ],
                    ),
                    // Доза (если есть)
                    if (drug.dosePerKg > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Row(
                          children: [
                              Icon(Icons.medication,
                                size: 14, color: AppTheme.safeGreen),
                            const SizedBox(width: 4),
                            // C13: текст дозы в Expanded — длинный способ
                            // введения переполнял Row на узких экранах.
                            Expanded(
                              child: Text(
                                '${drug.dosePerKg} ${drug.doseUnit} '
                                '${drug.method.isNotEmpty ? "· ${drug.method}" : ""}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppTheme.safeGreenDark,
                                  fontWeight: FontWeight.w500,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
