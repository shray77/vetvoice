// HomeGridScreen — вкладка «Главная»: сетка инструментов 2×3 (Фаза 2, v1.18.0).
//
// Структура (сверху вниз):
//   - Шапка: бренд + статус-чипы (версия базы, сеть) — StatusChip из Фазы 1;
//   - «Безопасность» — safety-кластер: Совместимость + Каренция. Самое
//     критичное на приёме (не убить животное несовместимой смесью / не
//     продать молоко с антибиотиком) вынесено первой секцией;
//   - «Инструменты» — Поиск / Протоколы / Инфузии / Болезни (второй ряд 2×2)
//     + отдельная плитка «Калькулятор инфузий» (VV-028: раньше экран жил
//     только в golden-тестах);
//   - Подсказка голосового сценария.
//
// Инфузии и Болезни зависят от вторичных баз (extendedReady): пока грузятся —
// плитки в disabled-состоянии с подписью «Загрузка…» (как раньше чипы
// просто не появлялись — теперь пользователь видит, что функционал есть).
//
// КОНТРАКТЫ: VetProvider не трогается — только чтение готовых геттеров.
// Выбор препарата из протокола/поиска подставляет животное и препарат в
// калькулятор и переключает вкладку (onOpenCalculator), повторяя логику
// home v1.16.4 (selectAnimalFromSpecies ДО selectDrug).
import 'dart:async'; // unawaited

import 'package:flutter/material.dart';
import '../models/disease.dart';
import '../models/fluid_therapy.dart';
import '../providers/vet_provider.dart';
import '../services/drug_loader_service.dart';
import '../services/theme_service.dart';
import '../utils/app_theme.dart';
import '../widgets/common/haptics.dart';
import '../widgets/common/skeleton.dart';
import '../widgets/common/status_chip.dart';
import '../widgets/compatibility_checker.dart';
import 'diseases_screen.dart';
import 'fluid_therapy_screen.dart';
import 'infusion_calculator_screen.dart';
import 'symptom_search_screen.dart';
import 'treatment_protocols_screen.dart';
import 'withdrawal_calculator_screen.dart';
import '../theme/ds.dart';

class HomeGridScreen extends StatefulWidget {
  /// Переключить shell на вкладку «Калькулятор» (после выбора препарата).
  final VoidCallback? onOpenCalculator;

  const HomeGridScreen({super.key, this.onOpenCalculator});

  @override
  State<HomeGridScreen> createState() => _HomeGridScreenState();
}

class _HomeGridScreenState extends State<HomeGridScreen> {
  final VetProvider _vetProvider = VetProvider();
  final ThemeService _themeService = ThemeService();

  /// Честный статус сети (DNS-lookup), а не источник загрузки баз.
  /// null = проверка ещё идёт.
  bool? _online;

  /// Task 264, ревью п.15: фоновая загрузка СТАДИИ 2 завершена. Если после
  /// этого базы нет — это ПРОВАЛ, а не «ещё грузится»: раньше плитки
  /// «Инфузии»/«Болезни» держали вечный скелетон и были недоступны.
  bool _extendedDone = false;

  /// Task 264, ревью п.15: локальные копии для «Повторить» (паттерн B6 из
  /// more_screen): у singleton-провайдера СТАДИЯ 2 выполняется один раз,
  /// поэтому ретрай перечитывает базы напрямую из DrugLoaderService.
  FluidTherapyDatabase? _fluidDb;
  DiseaseDatabase? _diseaseDb;
  bool _retrying = false;

  FluidTherapyDatabase? get _fluidTherapy =>
      _fluidDb ?? _vetProvider.fluidTherapyDatabase;

  DiseaseDatabase? get _diseases =>
      _diseaseDb ?? _vetProvider.diseaseDatabase;

  @override
  void initState() {
    super.initState();
    // Вторичные базы (инфузии/болезни) парсятся фоном — дорисовать плитки.
    unawaited(_vetProvider.extendedReady.then((_) {
      if (mounted) setState(() => _extendedDone = true);
    }));
    // v1.18.1: чип сети больше не привязан к «откуда загружены базы».
    // Старт из дискового кеша — норма офлайн-first (мгновенный старт),
    // а не «приложение считает, что оно офлайн» (полевой отчёт v1.18.0:
    // пользователь с работающим Wi-Fi видел «Оффлайн» и подозревал багу).
    unawaited(DrugLoaderService.isNetworkAvailable().then((v) {
      if (mounted) setState(() => _online = v);
    }));
  }

  /// Task 264, ревью п.15: «Повторить» для вторичных баз — тем же путём,
  /// которым их грузит провайдер (DrugLoaderService.parseExtended для
  /// инфузий; болезни — отдельный raw+parseInIsolate, как в
  /// _loadExtendedDatabases), результат держим локально.
  Future<void> _retryExtendedLoad() async {
    if (_retrying) return;
    setState(() => _retrying = true);
    try {
      await _vetProvider.initialize();
      final ext = await DrugLoaderService.parseExtended();
      if (ext?.fluidTherapyDatabase != null) {
        _fluidDb = ext!.fluidTherapyDatabase;
      }
      final diseaseRaw =
          await DrugLoaderService.getRawJson('assets/data/diseases.json');
      if (diseaseRaw != null) {
        _diseaseDb = await DrugLoaderService.parseInIsolate(
          diseaseRaw,
          DiseaseDatabase.fromJson,
        );
      }
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  // -------------------------------------------------------------------
  // Переходы (дублируют проверенные маршруты из home v1.16.x)
  // -------------------------------------------------------------------

  void _openCompatibility() {
    final db = _vetProvider.interactionDatabase;
    if (db == null) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.85,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        expand: false,
        builder: (context, scrollController) => Container(
          padding: const EdgeInsets.only(top: 12),
          decoration: BoxDecoration(
            color: AppTheme.white,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: ListView(
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: AppTheme.dividerGray,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              CompatibilityChecker(
                interactionDb: db,
                allDrugs: _vetProvider.allDrugs,
                onClose: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openProtocols() {
    Navigator.push(
      context,
      DsRoute(
        builder: (_) => TreatmentProtocolsScreen(
          vetProvider: _vetProvider,
          // v1.16.4-контракт: вид подставляем ДО препарата
          // (selectAnimalFromSpecies не сбрасывает препарат, selectAnimal —
          // сбрасывает). После выбора — pop протоколов и вкладка калькулятора.
          onDrugSelected: (drug, species) {
            _vetProvider.selectAnimalFromSpecies(species);
            _vetProvider.selectDrug(drug);
            // v1.18.1: БЕЗ pop здесь — протоколы делают свой единственный pop
            // ПОСЛЕ колбэка (см. комментарий в _ProtocolCard). Второй pop
            // отсюда выталкивал MainShell (единственный маршрут под
            // протоколами) → пустой стек → чёрный экран. Тот же класс бага,
            // что v1.16.1, только через колбэк (полевой отчёт v1.18.0).
            widget.onOpenCalculator?.call();
          },
        ),
      ),
    );
  }

  void _openSymptomSearch() {
    Navigator.push(
      context,
      DsRoute(
        builder: (_) => SymptomSearchScreen(
          onDrugSelected: (drug) {
            _vetProvider.selectDrug(drug);
            // v1.18.1: pop делает сам SymptomSearchScreen после колбэка
            // (onTap → onDrugSelected → Navigator.pop). Второй pop отсюда
            // выталкивал MainShell → чёрный экран (полевой отчёт v1.18.0).
            widget.onOpenCalculator?.call();
          },
        ),
      ),
    );
  }

  void _openDiseases() {
    final db = _diseases; // Task 264, ревью п.15: локальная копия после ретрая
    if (db == null) return;
    Navigator.push(
      context,
      DsRoute(
        builder: (_) => DiseasesScreen(
          database: db,
          treatmentDatabase: _vetProvider.treatmentProtocolDatabase,
          selectedAnimal: _vetProvider.selectedAnimal?.name,
        ),
      ),
    );
  }

  void _openWithdrawal() {
    Navigator.push(
      context,
      DsRoute(
        builder: (_) =>
            WithdrawalCalculatorScreen(vetProvider: _vetProvider),
      ),
    );
  }

  void _openFluidTherapy() {
    final db = _fluidTherapy; // Task 264, ревью п.15: локальная копия после ретрая
    if (db == null) return;
    Navigator.push(
      context,
      DsRoute(builder: (_) => FluidTherapyScreen(db: db)),
    );
  }

  // VV-028 (ревью 26.11.2026): экран был доступен только из golden-тестов —
  // из UI вёл только справочник растворов (FluidTherapyScreen).
  void _openInfusionCalculator() {
    Navigator.push(
      context,
      DsRoute(builder: (_) => const InfusionCalculatorScreen()),
    );
  }

  // -------------------------------------------------------------------
  // UI
  // -------------------------------------------------------------------

  Widget _sectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.only(
        left: 4,
        top: AppTheme.paddingMedium,
        bottom: AppTheme.paddingSmall,
      ),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
          color: AppTheme.textTertiary,
        ),
      ),
    );
  }

  /// Пара плиток. B10 (аудит 26.11.2026): на широких экранах — две колонки
  /// (как раньше), на узких (<380dp) — одна колонка: в половину 320dp-экрана
  /// заголовки «Совместимость»/«Каренция» не влезали и резались в «Совм…»,
  /// «Карен…» даже в две строки.
  Widget _tileRow(Widget left, Widget right, {required bool twoColumns}) {
    if (twoColumns) {
      // B10-фикс: stretch в Row внутри SingleChildScrollView (небаунд-высота)
      // ронял layout («BoxConstraints forces an infinite height» — 4 голдена).
      // Раскладку ширины делает Expanded; плитки выравниваются по верху.
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: left),
          const SizedBox(width: 12),
          Expanded(child: right),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        left,
        const SizedBox(height: 12),
        right,
      ],
    );
  }

  /// Плитка инструмента. [outlined] — safety-вариант с контуром цвета риска.
  /// [loading] — база ещё парсится: вместо подписи — скелетон-полоска
  /// (Фаза 3: disabled-плитка с «Загрузка…» не показывала форму будущего
  /// контента; скелетон читается как «здесь скоро будет живое»).
  /// [compact] — B10: узкий экран — иконка компактнее, высота под 2 строки.
  /// [onRetry] — Task 264, ревью п.15: база не загрузилась (СТАДИЯ 2
  /// завершилась, а данных нет) — вместо вечного скелетона честная
  /// подпись «Не удалось загрузить» и кнопка «Повторить» (паттерн B6).
  Widget _tile({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
    bool enabled = true,
    bool outlined = false,
    bool loading = false,
    bool compact = false,
    VoidCallback? onRetry,
  }) {
    final disabled = !enabled || onTap == null;
    final effectiveColor = disabled ? AppTheme.textTertiary : color;
    final failed = disabled && !loading && onRetry != null;

    return Opacity(
      opacity: disabled ? 0.5 : 1.0,
      child: Material(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        child: InkWell(
          // Фаза 3: хаптик на плитках (одна точка входа — AppHaptics).
          // disabled - отдельный bool, promotion через него не работает:
          // внутри замыкания onTap всё ещё VoidCallback?.
          onTap: disabled ? null : () { AppHaptics.tap(); onTap!(); },
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          child: Container(
            // B10: высота не фиксирована — растёт под две строки подписи.
            constraints: BoxConstraints(minHeight: compact ? 88 : 76),
            padding: const EdgeInsets.symmetric(
              horizontal: AppTheme.paddingSmall + 4,
              vertical: AppTheme.paddingSmall,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
              border: outlined
                  ? Border.all(color: effectiveColor.withAlpha(90), width: 1.2)
                  : null,
            ),
            child: Row(
              children: [
                Container(
                  // B10: на узких экранах иконка компактнее.
                  width: compact ? 32 : 40,
                  height: compact ? 32 : 40,
                  decoration: BoxDecoration(
                    color: effectiveColor.withAlpha(28),
                    borderRadius:
                        BorderRadius.circular(AppTheme.radiusSmall),
                  ),
                  child: Icon(
                      icon, size: compact ? 20 : 22, color: effectiveColor),
                ),
                SizedBox(width: compact ? 8 : 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        title,
                        // B10: 2 строки вместо обрезки «Совм…»/«Проверк…».
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      loading
                          ? const SkeletonBox(width: 92, height: 11)
                          : Text(
                              subtitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: failed
                                    ? AppTheme.errorRed
                                    : AppTheme.textTertiary,
                              ),
                            ),
                    ],
                  ),
                ),
                // Task 264, ревью п.15: у мёртвой плитки — «Повторить»,
                // иначе вечный скелетон выглядит зависанием.
                if (failed)
                  Padding(
                    padding: const EdgeInsets.only(left: AppTheme.paddingXS),
                    child: TextButton.icon(
                      onPressed: onRetry,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('Повторить'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // v1.18.1: зависимость от Theme — при смене темы вкладка перестраивается
    // (весь контент на статических AppTheme-геттерах, см. MainShell).
    Theme.of(context);
    final dbInfo = _themeService.databaseInfo;
    // Task 264, ревью п.15: готовность считается с учётом локальных копий
    // после «Повторить» (ретрай перечитывает базы напрямую, минуя
    // singleton-провайдер, СТАДИЯ 2 у которого выполняется один раз).
    final infusionsReady = _fluidTherapy != null;
    final diseasesReady = (_diseases?.diseases.length ?? _vetProvider.diseasesCount) > 0;
    final infusionsFailed = !infusionsReady && _extendedDone;
    final diseasesFailed = !diseasesReady && _extendedDone;

    return Scaffold(
      backgroundColor: AppTheme.background,
      body: SafeArea(
        // B10: адаптив по доступной ширине — на узких экранах пары плиток
        // складываются в одну колонку, иконки компактнее.
        child: LayoutBuilder(builder: (context, constraints) {
          final twoColumns = constraints.maxWidth >= 380;
          final compact = !twoColumns;
          return SingleChildScrollView(
            padding: const EdgeInsets.all(AppTheme.paddingMedium),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
              // --- Шапка ---
              // Task 194: заголовок вкладки «Главная» — Prata (дисплей DS,
              // как на всех AppBar); раньше жил на Inter w800 и выбивался
              // из serif-периодики приложения.
              Text(
                'VetVoice',
                style: TextStyle(
                  fontFamily: AppTheme.fontDisplay,
                  fontSize: AppTheme.fontSizeTitle,
                  fontWeight: FontWeight.w400,
                  letterSpacing: -0.2,
                  color: AppTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Инструменты ветврача на приёме',
                style: TextStyle(
                  fontSize: AppTheme.fontSizeSmall,
                  color: AppTheme.textTertiary,
                ),
              ),
              const SizedBox(height: AppTheme.paddingSmall),
              Row(
                children: [
                  Expanded(
                    child: StatusChip(
                      label: dbInfo ?? 'База загружается…',
                      icon: Icons.storage_outlined,
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Оффлайн — neutral, а не warning: офлайн-first по дизайну,
                  // базы всегда под рукой из кеша/assets.
                  StatusChip(
                    label: _online == null
                        ? 'Сеть…'
                        : (_online! ? 'Онлайн' : 'Оффлайн'),
                    severity: _online == true
                        ? StatusSeverity.success
                        : StatusSeverity.neutral,
                    icon: _online == false
                        ? Icons.wifi_off_rounded
                        : Icons.wifi_rounded,
                  ),
                ],
              ),

              // --- Safety-кластер ---
              _sectionLabel('Безопасность'),
              _tileRow(
                _tile(
                  icon: Icons.compare_arrows_rounded,
                  color: AppTheme.warningOrange,
                  title: 'Совместимость',
                  subtitle: 'Проверка сочетаний',
                  onTap: _openCompatibility,
                  outlined: true,
                  compact: compact,
                ),
                _tile(
                  icon: Icons.schedule_rounded,
                  color: AppTheme.errorRed,
                  title: 'Каренция',
                  subtitle: 'Молоко / мясо / яйца',
                  onTap: _openWithdrawal,
                  outlined: true,
                  compact: compact,
                ),
                twoColumns: twoColumns,
              ),

              // --- Инструменты (2×2) ---
              _sectionLabel('Инструменты'),
              _tileRow(
                _tile(
                  icon: Icons.search_rounded,
                  color: AppTheme.safeGreen,
                  title: 'Поиск',
                  subtitle: 'Симптомы → препараты',
                  onTap: _openSymptomSearch,
                  compact: compact,
                ),
                _tile(
                  icon: Icons.medical_information_outlined,
                  color: AppTheme.maleBlue,
                  title: 'Протоколы',
                  subtitle: '124 схемы лечения',
                  onTap: _openProtocols,
                  compact: compact,
                ),
                twoColumns: twoColumns,
              ),
              const SizedBox(height: 12),
              _tileRow(
                _tile(
                  icon: Icons.water_drop_rounded,
                  color: AppTheme.maleBlue,
                  title: 'Инфузии',
                  // Task 264, ревью п.15: провал СТАДИИ 2 — честная
                  // подпись и «Повторить» вместо вечного скелетона.
                  subtitle: infusionsReady
                      ? 'Растворы и скорости'
                      : (infusionsFailed ? 'Не удалось загрузить' : 'Загрузка…'),
                  loading: !infusionsReady && (!infusionsFailed || _retrying),
                  onTap: infusionsReady ? _openFluidTherapy : null,
                  enabled: infusionsReady,
                  onRetry: infusionsFailed ? _retryExtendedLoad : null,
                  compact: compact,
                ),
                _tile(
                  icon: Icons.coronavirus_rounded,
                  color: AppTheme.safeGreen,
                  title: 'Болезни',
                  subtitle: diseasesReady
                      ? '${_diseases?.diseases.length ?? _vetProvider.diseasesCount} в справочнике'
                      : (diseasesFailed ? 'Не удалось загрузить' : 'Загрузка…'),
                  loading: !diseasesReady && (!diseasesFailed || _retrying),
                  onTap: diseasesReady ? _openDiseases : null,
                  enabled: diseasesReady,
                  onRetry: diseasesFailed ? _retryExtendedLoad : null,
                  compact: compact,
                ),
                twoColumns: twoColumns,
              ),
              const SizedBox(height: 12),
              // VV-028 (ревью 26.11.2026): отдельная плитка калькулятора
              // инфузий — раньше экран открывался только из golden-тестов,
              // «Инфузии» ведёт в справочник растворов, не в калькулятор.
              _tile(
                icon: Icons.calculate_outlined,
                color: AppTheme.maleBlue,
                title: 'Калькулятор инфузий',
                subtitle: 'Скорость инфузии, мл/ч и капли/мин',
                onTap: _openInfusionCalculator,
                compact: compact,
              ),

              // --- Голосовая подсказка ---
              const SizedBox(height: AppTheme.paddingMedium),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(AppTheme.paddingSmall + 6),
                decoration: BoxDecoration(
                  color: AppTheme.white,
                  borderRadius:
                      BorderRadius.circular(AppTheme.radiusMedium),
                  border:
                      Border.all(color: AppTheme.safeGreen.withAlpha(60)),
                ),
                child: Row(
                  children: [
                      Icon(Icons.mic_rounded,
                        size: 20, color: AppTheme.safeGreen),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Голосом на калькуляторе: «собака 15 килограмм энрофлоксацин»',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.textSecondary,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
        }),
      ),
    );
  }
}
