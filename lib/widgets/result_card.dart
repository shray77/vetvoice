import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import '../providers/vet_provider.dart';
import '../utils/app_theme.dart';
import '../utils/dose_rounding.dart';
import '../theme/ds.dart';
import 'interaction_warning.dart';
import '../services/favorites_service.dart';  // 🆕
import '../services/history_service.dart';    // 🆕
import '../services/reminders.dart';
import '../services/system_share.dart';
import 'vaccine_card.dart';  // 🆕
import 'mia_plaque.dart';

/// Карточка результата с возможностью корректировки дозы
class ResultCard extends StatefulWidget {
  final DoseResult result;
  final VoidCallback? onSpeak;
  final Function(double)? onDoseChanged;
  final String? animalName;       // 🆕 для истории
  final double? weightKg;         // 🆕 для истории
  // Task 294: версия и дата базы -- подпись источника в карточке.
  final String? dbVersion;
  final String? dbUpdatedAt;

  const ResultCard({
    super.key,
    required this.result,
    this.onSpeak,
    this.onDoseChanged,
    this.animalName,
    this.weightKg,
    this.dbVersion,
    this.dbUpdatedAt,
  });

  @override
  State<ResultCard> createState() => _ResultCardState();
}

class _ResultCardState extends State<ResultCard> {
  late double _selectedDose;
  bool _showSideEffects = false;
  final FavoritesService _favService = FavoritesService();  // 🆕
  final HistoryService _histService = HistoryService();     // 🆕
  bool _savedToHistory = false;  // 🆕

  // Task 288: блок курса свёрнут по умолчанию — карточка не громоздкая,
  // поля появляются по тапу на заголовок.
  bool _courseOpen = false;

  // Task 287: «колхозный» калькулятор курса -- дни, кратность и объём
  // флакона (его вводит сам пользователь: в базе объёма упаковки нет).
  late final TextEditingController _courseDaysCtrl;
  late final TextEditingController _courseTimesCtrl;
  late final TextEditingController _vialCtrl;

  @override
  void initState() {
    super.initState();
    _selectedDose = widget.result.dosePerKg;
    // Task 264, ревью п.3: init() остаётся без await — гонку «поздний
    // _init затирает свежие мутации» закрывает _dirty-флаг внутри
    // favorites_service/history_service (дожатие VV-018): локальные
    // мутации не дают позднему _load перезаписать себя.
    _favService.init();   // 🆕
    _histService.init();  // 🆕
    _courseDaysCtrl =
        TextEditingController(text: _maxDaysFrom(widget.result.courseDays).toString());
    _courseTimesCtrl =
        TextEditingController(text: _timesPerDayFrom(widget.result.frequency).toString());
    _vialCtrl = TextEditingController();
    for (final c in [_courseDaysCtrl, _courseTimesCtrl, _vialCtrl]) {
      c.addListener(() {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _courseDaysCtrl.dispose();
    _courseTimesCtrl.dispose();
    _vialCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ResultCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.result.dosePerKg != widget.result.dosePerKg) {
      _selectedDose = widget.result.dosePerKg;
    }
    // D14 (ревью 26.11.2026): _savedToHistory сбрасывался только в initState
    // — после смены препарата кнопка «В историю» показывала «Сохранено»
    // и была мертва для нового расчёта. Сброс при смене результата.
    if (oldWidget.result != widget.result) {
      _savedToHistory = false;
      // Курс пересчитан под новый препарат.
      _courseDaysCtrl.text = _maxDaysFrom(widget.result.courseDays).toString();
      _courseTimesCtrl.text = _timesPerDayFrom(widget.result.frequency).toString();
    }
  }

  /// Task 282: «Ошибка в данных?» — без серверов: собираем контекст,
  /// копируем в буфер, врач вставляет его в issue на GitHub.
  void _reportDataError() {
    final result = widget.result;
    final drug = result.calcDrug;
    final details = <String>[
      'Препарат: ${drug?.name ?? result.drugName}'
          '${drug != null ? ' (id ${drug.id})' : ''}',
      if (drug != null && drug.inn.isNotEmpty) 'МНН: ${drug.inn}',
      'Животное: ${widget.animalName ?? '—'}',
      'Вес: ${widget.weightKg?.toStringAsFixed(2) ?? '—'} кг',
      'Доза в карточке: ${result.formattedVolume}',
      if (drug != null && drug.concentration > 0)
        'Концентрация: ${drug.concentration} ${drug.concentrationUnit}',
      if (drug != null && drug.doseUnit.isNotEmpty) 'Единица дозы: ${drug.doseUnit}',
      'Версия приложения: 1.30.x (см. Настройки → О приложении)',
    ].join('\n');

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ошибка в данных?'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                  'Скопируйте описание и приложите его к issue на GitHub '
                  '(shray77/vetvoice): так данные можно сверить с инструкцией.'),
              const SizedBox(height: 12),
              SelectableText(details,
                  style: const TextStyle(fontSize: 12, fontFamily: 'monospace')),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: details));
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text('Скопировать'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  static const ButtonStyle _actionStyle = ButtonStyle(
    padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)),
    minimumSize: WidgetStatePropertyAll(Size(0, 32)),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  /// Дата, с которой продукция безопасна (каренция от сегодня).
  DateTime get _withdrawalDate =>
      DateTime.now().add(Duration(days: widget.result.withdrawalDays));

  String get _withdrawalDateText {
    final d = _withdrawalDate;
    return '${d.day.toString().padLeft(2, '0')}.'
        '${d.month.toString().padLeft(2, '0')}.${d.year}';
  }

  /// Светофор риска: 0 — зелёный, до недели — оранжевый, дольше — красный.
  Color get _withdrawalColor {
    final days = widget.result.withdrawalDays;
    if (days <= 0) return AppTheme.safeGreen;
    if (days <= 7) return AppTheme.warningOrange;
    return AppTheme.errorRed;
  }

  /// Памятка владельцу: доза, кратность, курс, запрет на продукцию.
  String _memoText() {
    final r = widget.result;
    final lines = <String>[
      'Памятка владельцу',
      'Препарат: ${r.drugName}',
      if (r.isFixedDose && r.fixedDoseText.isNotEmpty)
        'Доза: ${r.fixedDoseText}'
      else if (r.volume > 0)
        'Доза: ${r.formattedVolume}',
      if (r.method.isNotEmpty) 'Способ: ${r.method}',
      if (r.frequency.isNotEmpty) 'Кратность: ${r.frequency}',
      if (r.courseDays.isNotEmpty) 'Курс: ${r.courseDays}',
      if (r.withdrawalDays > 0)
        'Не использовать мясо/молоко до $_withdrawalDateText',
      if (r.hasWithdrawalText) 'Ограничения: ${r.withdrawalText}',
    ];
    return lines.join('\n');
  }

  /// Стандартизированная строка для вставки в медкарту любой МИС.
  String _cardText() {
    final r = widget.result;
    final now = DateTime.now();
    final date = '${now.day.toString().padLeft(2, '0')}.'
        '${now.month.toString().padLeft(2, '0')}.${now.year}';
    return [
      date,
      if (widget.animalName != null) widget.animalName!,
      if ((widget.weightKg ?? 0) > 0) '${widget.weightKg} кг',
      r.drugName,
      if (r.calcDrug != null && r.calcDrug!.inn.isNotEmpty)
        'ДВ: ${r.calcDrug!.inn}',
      r.isFixedDose && r.fixedDoseText.isNotEmpty
          ? r.fixedDoseText
          : r.formattedVolume,
      if (r.method.isNotEmpty) r.method,
      if (r.frequency.isNotEmpty) r.frequency,
      if (r.withdrawalDays > 0) 'Каренция ${r.withdrawalDays} дн',
    ].join(' | ');
  }

  Future<void> _copyCardText() async {
    await Clipboard.setData(ClipboardData(text: _cardText()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Скопировано для медкарты')));
  }

  Future<void> _shareMemo() async {
    final shared = await SystemShare.shareText(_memoText());
    if (!mounted) return;
    if (!shared) {
      // Канал недоступен (тест/десктоп) — хотя бы в буфер.
      await Clipboard.setData(ClipboardData(text: _memoText()));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Памятка скопирована')));
    }
  }

  Future<void> _addWithdrawalToCalendar() async {
    final ok = await SystemShare.addCalendarEvent(
      title: 'ВетВойс: окончание каренции',
      description: _memoText(),
      date: _withdrawalDate,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok ? 'Открыт календарь' : 'Календарь недоступен')));
  }

  /// Task 286: локальный пуш на утро даты окончания каренции.
  Future<void> _scheduleReminder() async {
    await Reminders.requestPermission();
    final at = DateTime(
        _withdrawalDate.year, _withdrawalDate.month, _withdrawalDate.day, 9);
    final ok = await Reminders.schedule(
      // Стабильный id на препарат: повтор заменяет прежнее напоминание.
      id: (widget.result.calcDrug?.id ?? 0) * 100 + 7,
      title: 'ВетВойс: каренция закончилась',
      body: _memoText(),
      at: at,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? 'Напомним $_withdrawalDateText в 9:00'
            : 'Напоминание недоступно')));
  }

  /* ---------- курс и флакон (Task 287) ---------- */

  static int _maxDaysFrom(String text) {
    final numbers = RegExp(r'\d+')
        .allMatches(text)
        .map((m) => int.tryParse(m.group(0)!) ?? 0)
        .toList();
    if (numbers.isEmpty) return 1;
    var best = numbers.first;
    for (final n in numbers) {
      if (n > best) best = n;
    }
    return best < 1 ? 1 : best;
  }

  static int _timesPerDayFrom(String text) {
    final m = RegExp(r'(\d+)\s*(?:раз|раза|р\.)', caseSensitive: false)
        .firstMatch(text);
    final n = m != null ? int.tryParse(m.group(1)!) : null;
    return (n == null || n < 1) ? 1 : n;
  }

  double get _courseTotalMl {
    final days = int.tryParse(_courseDaysCtrl.text) ?? 0;
    final times = int.tryParse(_courseTimesCtrl.text) ?? 0;
    return widget.result.volume * days * times;
  }

  String get _courseSummary {
    final total = _courseTotalMl;
    if (total <= 0) return 'Укажите дни и кратность';
    final totalText =
        'Всего ${total >= 10 ? total.toStringAsFixed(1) : total.toStringAsFixed(2)} мл';
    final vial = double.tryParse(_vialCtrl.text.replaceAll(',', '.'));
    if (vial == null || vial <= 0) return totalText;
    return '$totalText · флаконов: ${(total / vial).ceil()}';
  }

  Widget _miniField(TextEditingController controller, String hint,
      {required double width}) {
    return SizedBox(
      width: width,
      child: TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        style: TextStyle(fontSize: 13, color: AppTheme.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          hintText: hint,
          hintStyle: TextStyle(fontSize: 10, color: AppTheme.textTertiary),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.result.hasError) return _buildError();
    if (!widget.result.hasResult) return _buildPlaceholder();

    // 🆕 Если препарат — вакцина, показываем VaccineCard
    final drug = widget.result.calcDrug;
    if (drug != null &&
        drug.isVaccine &&
        drug.vaccineSpecific != null &&
        drug.vaccineSpecific!.hasData) {
      return Column(
        children: [
          _buildFavoriteButton(drug.id),
          const SizedBox(height: 8),
          VaccineCard(
            drugName: drug.name,
            drugInn: drug.inn,
            vaccine: drug.vaccineSpecific!,
            category: drug.category,
          ),
        ],
      );
    }

    if (widget.result.hasDosage) return _buildCalculated();
    return _buildInfo();
  }

  /// 🆕 Кнопка избранного — ⭐ над карточкой
  Widget _buildFavoriteButton(int drugId) {
    return AnimatedBuilder(
      animation: _favService,
      builder: (context, _) {
        final isFav = _favService.isFavorite(drugId);
        return Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () async {
              await _favService.toggleFavorite(drugId);
              if (mounted) setState(() {});
            },
            icon: Icon(
              isFav ? Icons.star : Icons.star_border,
              color: isFav ? AppTheme.warningOrange : AppTheme.textSecondary,
              size: 20,
            ),
            label: Text(
              isFav ? 'В избранном' : 'В избранное',
              style: TextStyle(
                fontSize: 13,
                color: isFav ? AppTheme.warningOrange : AppTheme.textSecondary,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPlaceholder() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppTheme.paddingLarge),
      decoration: BoxDecoration(
        // v1.16: theme-aware — белый остров в тёмной теме
        color: Theme.of(context).brightness == Brightness.dark
            ? AppTheme.darkSurfaceLight
            : AppTheme.backgroundGray,
        borderRadius: BorderRadius.circular(AppTheme.radiusXLarge),
      ),
      child: Column(
        children: [
          Icon(Icons.medication_outlined, size: 48, color: AppTheme.textTertiary),
          const SizedBox(height: 12),
          Text(
            'Выберите препарат для расчёта',
            style: TextStyle(fontSize: 16, color: AppTheme.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildError() {
    // Task 194: тёмная тема — errorRed (светлый токен DS) на графите
    // давал ~2:1; баннер переводится на тёмную семантику DsDark.red.
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final redFg = isDark ? DsDark.red : DsLight.red;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppTheme.paddingLarge),
      decoration: BoxDecoration(
        color: redFg.withOpacity(isDark ? 0.14 : 0.1),
        borderRadius: BorderRadius.circular(AppTheme.radiusXLarge),
        border: Border.all(color: redFg.withOpacity(0.3)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: redFg, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              widget.result.error,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: redFg,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCalculated() {
    final hasRiskWarnings = widget.result.hasRiskWarnings;
    final hasWarnings = widget.result.hasContraindications;
    final hasInteractions = widget.result.hasInteractions;
    final hasSideEffects = widget.result.hasSideEffects;
    final hasDoseRange = widget.result.hasDoseRange;
    // Task 194: тёмная тема основной карточки — рамка safeGreen и доза
    // (светлые токены, ~2.5:1 на графите) переводятся на DsDark.accent;
    // каренция и подписи — на тёплую семантику DS.
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? DsDark.accent : DsLight.accent;
    final faint = isDark ? DsDark.faint : Colors.grey.shade600;
    final orangeFg = isDark ? DsDark.orange : DsLight.orange;
    final redFg = isDark ? DsDark.red : DsLight.red;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // === НОВОЕ: Взаимодействия (самое важное!) ===
        if (hasInteractions)
          InteractionWarning(interactions: widget.result.interactions),

        // Основная карточка
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppTheme.paddingLarge),
          decoration: BoxDecoration(
            color: hasRiskWarnings
                ? redFg.withOpacity(isDark ? 0.12 : 0.05)
                : Theme.of(context).brightness == Brightness.dark
                    ? AppTheme.darkSurface
                    : AppTheme.white,
            borderRadius: BorderRadius.circular(AppTheme.radiusXLarge),
            border: Border.all(
              color: hasRiskWarnings
                  ? redFg.withOpacity(0.3)
                  : accent.withOpacity(isDark ? 0.35 : 0.2),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.05),
                blurRadius: 10,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Заголовок с названием + кнопка избранного
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.result.drugName,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  // 🆕 Кнопка избранного
                  if (widget.result.calcDrug != null)
                    AnimatedBuilder(
                      animation: _favService,
                      builder: (context, _) {
                        final isFav = _favService.isFavorite(widget.result.calcDrug!.id);
                        return IconButton(
                          icon: Icon(
                            isFav ? Icons.star : Icons.star_border,
                            color: isFav ? AppTheme.warningOrange : AppTheme.textTertiary,
                            size: 24,
                          ),
                          onPressed: () async {
                            await _favService.toggleFavorite(widget.result.calcDrug!.id);
                          },
                          tooltip: isFav ? 'Убрать из избранного' : 'Добавить в избранное',
                          visualDensity: VisualDensity.compact,
                        );
                      },
                    ),
                  if (widget.result.withdrawalDays > 0 || widget.result.hasWithdrawalText) ...[
                    // Task 285: светофор риска + точная дата выхода.
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: _withdrawalColor.withOpacity(0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        widget.result.withdrawalDays > 0
                            ? '⏱ до ${_withdrawalDateText}'
                            : widget.result.hasWithdrawalText
                                ? '⏱ Каренция'
                                : '⏱ ${widget.result.withdrawalDays} дн.',
                        style: TextStyle(
                          fontSize: 12,
                          color: _withdrawalColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (widget.result.withdrawalDays > 0) ...[
                      IconButton(
                        icon: Icon(Icons.event_available,
                            size: 18, color: _withdrawalColor),
                        tooltip: 'Напомнить в календаре',
                        visualDensity: VisualDensity.compact,
                        onPressed: _addWithdrawalToCalendar,
                      ),
                      IconButton(
                        icon: Icon(Icons.notifications_active_outlined,
                            size: 18, color: _withdrawalColor),
                        tooltip: 'Пуш-напоминание',
                        visualDensity: VisualDensity.compact,
                        onPressed: _scheduleReminder,
                      ),
                    ],
                  ],
                ],
              ),
              
              // Форма выпуска
              if (widget.result.drugForm.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  widget.result.drugForm,
                  style: TextStyle(
                    fontSize: 14,
                    color: faint,
                  ),
                ),
              ],

              // === Идея №4: WHO MIA — stewardship-плашка ===
              if (widget.result.miaInfo != null) ...[
                const SizedBox(height: 10),
                MiaPlaque(info: widget.result.miaInfo!),
              ],

              const SizedBox(height: 16),
              
              // Дозировка (главное!)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: accent.withOpacity(isDark ? 0.12 : 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (widget.result.isFixedDose && widget.result.fixedDoseText.isNotEmpty)
                          Flexible(
                            child: Text(
                              widget.result.fixedDoseText,
                              style: TextStyle(
                                fontSize: 32,
                                fontWeight: FontWeight.bold,
                                color: accent,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          )
                        else
                          Text(
                            widget.result.formattedVolume,
                            style: TextStyle(
                              fontSize: 36,
                              fontWeight: FontWeight.bold,
                              color: accent,
                            ),
                          ),
                      ],
                    ),
                    // Task 282: реальный инструмент под рукой.
                    if (!widget.result.isFixedDose &&
                        DoseRounding.hint(
                                widget.result.volume, widget.result.unit) !=
                            null) ...[
                      const SizedBox(height: 4),
                      Text(
                        DoseRounding.hint(
                            widget.result.volume, widget.result.unit)!,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: AppTheme.textSecondary,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                    if (widget.result.note.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        widget.result.note,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                    // Расчёт на стадо (акселератор, 26.11.2026): суммарное
                    // количество препарата на всё поголовье.
                    if (widget.result.isHerd && widget.result.hasDosage) ...[
                      const SizedBox(height: 8),
                      Text(
                        widget.result.volume > 0
                            ? 'На стадо (${widget.result.herdCount} гол.): ${widget.result.formattedHerdVolume}'
                            : 'Доза на одну голову — на стадо (${widget.result.herdCount} гол.) умножьте на поголовье',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: accent,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ],
                ),
              ),

              // Task 285: быстрые действия -- памятка владельцу, строка для
              // медкарты и репорт об ошибке (всё без сторонних плагинов).
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 2,
                children: [
                  TextButton.icon(
                    onPressed: _shareMemo,
                    icon: Icon(Icons.share_outlined, size: 16, color: faint),
                    label: Text('Памятка',
                        style: TextStyle(fontSize: 12, color: faint)),
                    style: _actionStyle,
                  ),
                  TextButton.icon(
                    onPressed: _copyCardText,
                    icon: Icon(Icons.content_copy, size: 16, color: faint),
                    label: Text('Для карты',
                        style: TextStyle(fontSize: 12, color: faint)),
                    style: _actionStyle,
                  ),
                  TextButton.icon(
                    onPressed: _reportDataError,
                    icon: Icon(Icons.flag_outlined, size: 16, color: faint),
                    label: Text('Ошибка?',
                        style: TextStyle(fontSize: 12, color: faint)),
                    style: _actionStyle,
                  ),
                ],
              ),

              // Task 287: курс и расход флаконов (объём флакона вводит врач).
              // Task 288: свёрнуто по умолчанию, раскрывается тапом.
              if (widget.result.hasDosage && widget.result.volume > 0) ...[
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                  decoration: BoxDecoration(
                    color: AppTheme.backgroundGray,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.dividerGray),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      InkWell(
                        onTap: () =>
                            setState(() => _courseOpen = !_courseOpen),
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Icon(Icons.calculate_outlined,
                                  size: 15, color: AppTheme.textSecondary),
                              const SizedBox(width: 6),
                              Text('Курс и флакон',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: AppTheme.textSecondary)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _courseSummary,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: AppTheme.textTertiary),
                                ),
                              ),
                              Icon(
                                  _courseOpen
                                      ? Icons.expand_less
                                      : Icons.expand_more,
                                  size: 18,
                                  color: AppTheme.textTertiary),
                            ],
                          ),
                        ),
                      ),
                      if (_courseOpen) ...[
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            _miniField(_courseDaysCtrl, 'дней', width: 56),
                            const SizedBox(width: 6),
                            Text('×',
                                style: TextStyle(
                                    color: AppTheme.textTertiary)),
                            const SizedBox(width: 6),
                            _miniField(_courseTimesCtrl, 'раз/день',
                                width: 64),
                            const SizedBox(width: 6),
                            Text('×',
                                style: TextStyle(
                                    color: AppTheme.textTertiary)),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(widget.result.formattedVolume,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: AppTheme.textPrimary)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            _miniField(_vialCtrl, 'флакон, мл', width: 84),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(_courseSummary,
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: AppTheme.textPrimary)),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],

              // Метод и частота
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(Icons.gps_fixed, size: 16, color: faint),
                  const SizedBox(width: 4),
                  Text(
                    widget.result.method,
                    style: const TextStyle(fontSize: 14),
                  ),
                ],
              ),
              if (widget.result.frequency.isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(Icons.schedule, size: 16, color: faint),
                    const SizedBox(width: 4),
                    Text(
                      widget.result.frequency,
                      style: const TextStyle(fontSize: 14),
                    ),
                  ],
                ),
              ],
              if (widget.result.courseDays.isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(Icons.calendar_today, size: 16, color: faint),
                    const SizedBox(width: 4),
                    Text(
                      'Курс: ${widget.result.courseDays}',
                      style: const TextStyle(fontSize: 14),
                    ),
                  ],
                ),
              ],

              // Детальная каренция (мясо/молоко/яйца по видам)
              if (widget.result.hasWithdrawalText) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    // Task 194: тёмная тема — оранжевый остров shade50/200
                    // оставался светлым пятном на графите.
                    color: isDark
                        ? DsDark.orange.withOpacity(0.14)
                        : Colors.orange.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: isDark
                          ? DsDark.orange.withOpacity(0.35)
                          : Colors.orange.shade200,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.schedule, size: 16, color: orangeFg),
                          const SizedBox(width: 6),
                          Text(
                            'Сроки ожидания (каренция)',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: orangeFg,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      ...widget.result.withdrawalText.split(' | ').map((part) => Padding(
                        padding: const EdgeInsets.only(left: 22, top: 2),
                        child: Text(
                          part,
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark ? DsDark.text : Colors.grey.shade800,
                          ),
                        ),
                      )),
                    ],
                  ),
                ),
              ],

              // Слайдер дозы (если есть диапазон)
              if (hasDoseRange && widget.onDoseChanged != null) ...[
                const SizedBox(height: 16),
                const Divider(),
                const SizedBox(height: 8),
                Text(
                  'Корректировка дозы:',
                  style: TextStyle(
                    fontSize: 12,
                    color: faint,
                  ),
                ),
                Slider(
                  value: _selectedDose,
                  min: widget.result.doseMin,
                  max: widget.result.doseMax,
                  divisions: 20,
                  label: '${_selectedDose.toStringAsFixed(1)} ${widget.result.doseUnit}',
                  onChanged: (v) {
                    setState(() => _selectedDose = v);
                    widget.onDoseChanged?.call(v);
                  },
                ),
                Text(
                  '${widget.result.doseMin}-${widget.result.doseMax} ${widget.result.doseUnit}',
                  style: TextStyle(fontSize: 12, color: faint),
                  textAlign: TextAlign.center,
                ),
              ],

              // === НОВОЕ: Побочные эффекты ===
              if (hasSideEffects) ...[
                const SizedBox(height: 16),
                // Task 194: побочные эффекты — тёмная тема. Раньше
                // amber.shade50-остров оставался светлым в графите,
                // буллеты без цвета наследовали светлый текст темы
                // (свет-на-свете), заголовок жил с дефолтными 14/w500
                // мимо DS-типографики.
                Builder(builder: (context) {
                  final isDark = Theme.of(context).brightness == Brightness.dark;
                  final amberFg = isDark ? DsDark.amber : DsLight.amber;
                  final amberBg =
                      isDark ? DsDark.amber.withOpacity(0.14) : Colors.amber.shade50;
                  return InkWell(
                  onTap: () => setState(() => _showSideEffects = !_showSideEffects),
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: amberBg,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber, size: 16, color: amberFg),
                        const SizedBox(width: 8),
                        Text(
                          'Побочные эффекты (${widget.result.sideEffects.length})',
                          style: TextStyle(
                            color: amberFg,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        const Spacer(),
                        Icon(
                          _showSideEffects ? Icons.expand_less : Icons.expand_more,
                          color: amberFg,
                        ),
                      ],
                    ),
                  ),
                );
                }),
                if (_showSideEffects) ...[
                  const SizedBox(height: 8),
                  Builder(builder: (context) {
                    final isDark = Theme.of(context).brightness == Brightness.dark;
                    final amberBg =
                        isDark ? DsDark.amber.withOpacity(0.14) : Colors.amber.shade50;
                    final bulletColor = isDark ? DsDark.text : DsLight.muted;
                    return Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: amberBg,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      // Task 230: раскрытие = «покажи всё» — молчаливый
                      // take(5) противоречил честному счётчику заголовка
                      // «Побочные эффекты (N)»: обещали 7, показывали 5.
                      children: widget.result.sideEffects.map((se) =>
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text('• $se',
                              style: TextStyle(fontSize: 12, color: bulletColor)),
                        ),
                      ).toList(),
                    ),
                  );
                  }),
                ],
              ],

              // КРИТИЧЕСКИЕ предупреждения
              // Task 194: тёмная тема — красный errorRed на графите
              // давал ~2:1; буллеты без цвета — свет-на-свете.
              if (hasRiskWarnings) ...[
                const SizedBox(height: 16),
                Builder(builder: (context) {
                  final isDark = Theme.of(context).brightness == Brightness.dark;
                  final redFg = isDark ? DsDark.red : DsLight.red;
                  final redBg = isDark
                      ? DsDark.red.withOpacity(0.16)
                      : DsLight.red.withOpacity(0.1);
                  final bulletColor = isDark ? DsDark.text : DsLight.muted;
                  return Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: redBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: redFg.withOpacity(0.3)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.dangerous, color: redFg),
                          const SizedBox(width: 8),
                          Text(
                            'ЗАПРЕЩЕНО!',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: redFg,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ...widget.result.riskWarnings.map((w) => Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text('• $w',
                            style: TextStyle(fontSize: 13, color: bulletColor)),
                      )),
                    ],
                  ),
                );
                }),
              ],

              // Обычные предупреждения
              // Task 194: меры предосторожности — тёмная тема (симметрично
              // побочным эффектам): раньше orange.shade50-остров + буллеты
              // без цвета (свет-на-свете в графите).
              // Task 281: обычные предупреждения показываются И при наличии
              // критических — раньше «ЗАПРЕЩЕНО!» скрывало всё остальное
              // (1051 препарат с флагами беременности/лактации/молодняка).
              if (hasWarnings) ...[
                const SizedBox(height: 12),
                Builder(builder: (context) {
                  final isDark = Theme.of(context).brightness == Brightness.dark;
                  final orangeFg = isDark ? DsDark.orange : DsLight.orange;
                  final orangeBg = isDark
                      ? DsDark.orange.withOpacity(0.14)
                      : Colors.orange.shade50;
                  final bulletColor = isDark ? DsDark.text : DsLight.muted;
                  return Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: orangeBg,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.info_outline, size: 16, color: orangeFg),
                          const SizedBox(width: 4),
                          Text(
                            'Меры предосторожности',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                              color: orangeFg,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      // Task 230: без раскрытия и счётчика take(3) молча
                      // прятал часть мер; после видового фильтра список
                      // короткий — показываем целиком.
                      ...widget.result.contraindications.map((c) =>
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Text('• $c',
                              style: TextStyle(fontSize: 12, color: bulletColor)),
                        ),
                      ),
                    ],
                  ),
                );
                }),
              ],
            ],
          ),
        ),

        // Кнопка озвучивания
        if (widget.onSpeak != null) ...[
          const SizedBox(height: 12),
          Center(
            child: TextButton.icon(
              onPressed: widget.onSpeak,
              icon: const Icon(Icons.volume_up),
              label: const Text('Озвучить результат'),
            ),
          ),
        ],

        // v1.16.3: кнопка «Сохранить в историю» вынесена ИЗ onSpeak-блока —
        // показывается всегда при наличии препарата/животного, независимо
        // от того, передан ли колбэк озвучки.
        if (widget.result.calcDrug != null && widget.animalName != null)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
              onPressed: _savedToHistory
                  ? null
                  : () async {
                      await _histService.addCalculation(
                        drugId: widget.result.calcDrug!.id,
                        drugName: widget.result.drugName,
                        inn: widget.result.calcDrug!.inn,
                        animal: widget.animalName!,
                        weightKg: widget.weightKg ?? 0,
                        dosePerKg: widget.result.dosePerKg,
                        volumeMl: widget.result.volume,
                        // Task 268: «шт»/«г» сохраняются своей единицей,
                        // иначе история показывала «0.25 мл» вместо «0.25 шт».
                        unit: widget.result.unit,
                        method: widget.result.selectedMethodName.isNotEmpty
                            ? widget.result.selectedMethodName
                            : widget.result.method,
                        frequency: widget.result.frequency,
                      );
                      // ⚠ Фикс VV-059 (ревью 26.11.2026): setState после
                      // await без mounted — крашился при уходе с экрана
                      // до завершения записи в историю.
                      if (!mounted) return;
                      setState(() {
                        _savedToHistory = true;
                      });
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('✓ Сохранено в историю'),
                          duration: Duration(seconds: 2),
                        ),
                      );
                    },
                icon: Icon(
                  _savedToHistory ? Icons.check : Icons.history_edu,
                  size: 18,
                  color: _savedToHistory
                      ? accent
                      : AppTheme.textSecondary,
                ),
                label: Text(
                  _savedToHistory ? 'Сохранено' : 'В историю',
                  style: TextStyle(
                    fontSize: 13,
                    color: _savedToHistory
                        ? accent
                        : AppTheme.textSecondary,
                  ),
                ),
              ),
            ),

        // Task 294: источник расчёта и разграничение
        // «справочная подсказка» / «медицинская рекомендация».
        if (widget.dbVersion != null) ...[
          const SizedBox(height: 10),
          Text(
            'База v${widget.dbVersion}${_dbDate(widget.dbUpdatedAt)}'
            ' · справочная доза, решение принимает врач',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, color: faint),
          ),
        ],
      ],
    );
  }

  /// '2026-11-27' -> ' от 27.11.2026'; пусто/другое -> как есть.
  static String _dbDate(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    final parts = raw.split('-');
    if (parts.length != 3) return ' от $raw';
    return ' от ${parts[2]}.${parts[1]}.${parts[0]}';
  }

  Widget _buildInfo() {
    // Task 194: тёмная тема инфо-блока — рамка safeGreen (светлый токен,
    // ~2:1 на графите) и синий shade50-остров переводятся на DS-семантику.
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? DsDark.accent : DsLight.accent;
    final blueFg = isDark ? DsDark.blue : DsLight.blue;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppTheme.paddingLarge),
      decoration: BoxDecoration(
        // v1.16: theme-aware
        color: Theme.of(context).brightness == Brightness.dark
            ? AppTheme.darkSurface
            : AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusXLarge),
        border: Border.all(color: accent.withOpacity(0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.result.drugName,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (widget.result.drugForm.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              widget.result.drugForm,
              style: TextStyle(color: isDark ? DsDark.faint : Colors.grey.shade600),
            ),
          ],

          // === Идея №4: WHO MIA — stewardship-плашка ===
          if (widget.result.miaInfo != null) ...[
            const SizedBox(height: 10),
            MiaPlaque(info: widget.result.miaInfo!),
          ],

          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: isDark ? DsDark.blue.withOpacity(0.14) : Colors.blue.shade50,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, color: blueFg),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Перепроверьте дозу и объём вручную по официальной инструкции препарата',
                    style: TextStyle(fontSize: 14),
                  ),
                ),
              ],
            ),
          ),
          if (widget.result.note.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              widget.result.note,
              style: const TextStyle(fontSize: 13),
            ),
          ],
        ],
      ),
    );
  }
}
