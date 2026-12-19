import 'dart:async';
import 'package:flutter/material.dart';
import '../models/drug.dart';
import '../models/drug_registry.dart';
import '../models/calc_drug.dart';
import '../providers/vet_provider.dart';
import '../services/speech_service.dart';
import '../services/wake_word_service.dart';
import '../utils/app_theme.dart';
import '../utils/decimal_input.dart';
import '../utils/platform.dart';
import '../services/screen_keep_awake.dart';
// Фаза 3: хаптик на значимых касаниях (wake word и избранное)
import '../widgets/common/haptics.dart';
import '../widgets/animal_card.dart';
import '../widgets/drug_dropdown.dart';
import '../widgets/mic_button.dart';
import '../widgets/result_card.dart';
import '../widgets/animal_params_selector.dart';
import '../widgets/method_selector.dart';
import '../widgets/compatibility_checker.dart';
// v1.18.0 (Фаза 2): экраны-назначения переехали на вкладки «Главная»
// (HomeGridScreen) и «Ещё» (MoreScreen) — здесь остаются только симптомы
// diseases/settings. Голосовой пайплайн не тронут.
import 'diseases_screen.dart';
import 'settings_screen.dart';
import '../theme/ds.dart';
import '../services/theme_service.dart';      // 🆕

// Экспорт VoiceGender для использования в парсинге
export '../services/speech_service.dart' show VoiceGender;

/// Главный экран приложения VetVoice AI с голосовым управлением
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  final VetProvider _vetProvider = VetProvider();
  final ThemeService _themeService = ThemeService(); // v1.16.1: быстрый тогл темы
  final SpeechService _speechService = SpeechService();
  final WakeWordService _wakeWordService = WakeWordService.instance;

  final TextEditingController _weightController = TextEditingController();

  /// Поголовье стада (акселератор, 26.11.2026)
  final TextEditingController _herdCountController = TextEditingController();
  final FocusNode _weightFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  bool _isListening = false;
  String _voiceStatusText = '';
  String _voiceHint = '';
  WeightValidationResult? _weightValidation;
  
  // Hands-free режим
  bool _handsFreeMode = false;
  bool _isSpeakingResponse = false;
  StreamSubscription<bool>? _onSpeakingStateChangedSub;
  
  // Режим wake word (замена "уху") - слушает "ВетВойс" как Ok Google
  bool _wakeWordEnabled = false;
  bool _wasWakeWordManuallyEnabled = false; // Пользователь вручную включил wake word
  String _wakeWordHeard = ''; // Что услышал wake word сервис

  // Task 279: одна фраза приходит и partial, и final результатом (2-3
  // события) — каждое запускало «Слушаю» и старт STT заново. Пока сессия
  // команды активна, повторные события и перезапуск Vosk игнорируются.
  bool _wakeWordSessionActive = false;
  Timer? _wakeSessionTimer;
  
  // Автоозвучивание результатов
  bool _autoSpeakResult = true;
  
  // Mutex для предотвращения race condition при переключении режимов
  bool _isTransitioning = false;

  // Отслеживаем отложенные Future для отмены в dispose()
  Timer? _wakeWordRestartTimer;

  // Task 264, ревью п.10: отзываемые отложенные колбэки. Раньше голые
  // Future.delayed(300мс) жили без отмены: после dispose экрана
  // continuation дёргал setState/анимации на мёртвом State.
  Timer? _autoSpeakTimer;   // автоозвучка результата после голосового ввода
  Timer? _scrollToResultTimer; // автоскролл к карточке результата
  final GlobalKey _voiceHintKey = GlobalKey(); // Task 298: плавный скролл к подсказке
  
  // Анимация для hands-free индикатора
  late AnimationController _handsFreeController;
  
  // Анимация для wake word индикатора (пульсация когда слушает)
  late AnimationController _wakeWordAnimationController;

  // StreamSubscription — сохраняем для корректной отмены в dispose()
  StreamSubscription<String>? _onWordsRecognizedSub;
  StreamSubscription<bool>? _onSTTStateChangedSub;
  StreamSubscription<VoiceCommand>? _onCommandSub;
  StreamSubscription<String>? _onSTTErrorSub;
  StreamSubscription<void>? _onWakeWordSub;
  StreamSubscription<bool>? _onWakeWordStateChangedSub;
  StreamSubscription<String>? _onWakeWordErrorSub;
  StreamSubscription<String>? _onWakeWordPartialSub;
  StreamSubscription<void>? _onDownloadProgressSub;

  @override
  void initState() {
    super.initState();
    _initializeApp();

    // Сохраняем подписки для отмены в dispose()
    _onWordsRecognizedSub = _speechService.onWordsRecognized.listen(_handleVoiceInput);
    _onSTTStateChangedSub = _speechService.onListeningStateChanged.listen((isListening) {
      final wasListening = _isListening;
      // ⚠️ Фикс B-5: mounted-проверка перед setState — singleton speechService
      // может выстрелить событием уже после dispose виджета.
      if (!mounted) return;
      setState(() => _isListening = isListening);
      _syncKeepAwake();
      // Когда STT остановился — перезапускаем Vosk если нужно
      if (wasListening && !isListening) {
        // Task 279: сессия команды завершилась — снимаем блокировку и
        // возвращаем wake word.
        _wakeWordSessionActive = false;
        _wakeSessionTimer?.cancel();
        _restartWakeWordIfNeeded();
      }
    });
    _onCommandSub = _speechService.onCommand.listen((command) {
      _handleVoiceCommand(command);
      // После обработки команды тоже перезапускаем Vosk
      _restartWakeWordIfNeeded();
    });
    _onSTTErrorSub = _speechService.onError.listen(_handleVoiceError);
    _onSpeakingStateChangedSub = _speechService.onSpeakingStateChanged.listen((isSpeaking) {
      if (!mounted) return;
      setState(() => _isSpeakingResponse = isSpeaking);
    });
    
    // Wake word detection
    _onWakeWordSub = _wakeWordService.onWakeWord.listen(_handleWakeWord);
    _onWakeWordStateChangedSub = _wakeWordService.onListeningStateChanged.listen((isListening) {
      // ⚠️ Фикс B-5: WakeWordService — singleton, событие может прилететь
      // после dispose виджета.
      if (!mounted) return;
      setState(() {});
      _syncKeepAwake();
    });
    _onWakeWordErrorSub = _wakeWordService.onError.listen(_handleWakeWordError);
    _onWakeWordPartialSub = _wakeWordService.onPartialResult.listen(_handleWakeWordPartial);
    _onDownloadProgressSub = _wakeWordService.onDownloadProgress.listen((_) {
      if (!mounted) return;
      setState(() {});
    });
    
    _handsFreeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
    
    // Анимация для wake word (пульсация)
    _wakeWordAnimationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
  }

  /// C9: ядро баз не загрузилось — загрузка завершена, а препаратов нет
  /// (0 и в реестре, и в calc-базе). В этом случае статус-строка честно
  /// говорит «Не удалось загрузить» и предлагает «Повторить».
  bool get _databasesFailed =>
      !_vetProvider.isLoading && _vetProvider.totalDrugs == 0;

  Future<void> _initializeApp() async {
    await _vetProvider.initialize();
    await _speechService.initializeSTT();
    await _speechService.initializeTTS();
    // v1.16.2: Vosk инициализируем БЕЗ ожидания. Если модель не скачана —
    // скачивание (46 МБ) идёт фоном, статус живёт в настройках. Раньше
    // await здесь блокировал старт на ~7 с (3 ретрая по 2-4 с), даже когда
    // модель в принципе не была готова — пользователь видел «загрузку баз».
    if (isMobilePlatform) {
      unawaited(_wakeWordService.initialize());
    }
    // Task 265: модель GigaAM могла быть скачана в прошлой сессии — натив
    // стартует в IDLE, и без этого вызова UI показывал «не загружена» до
    // ручного нажатия «Загрузить».
    unawaited(_speechService.restoreOfflineEngine());

    debugPrint('✅ App initialized — STT: ${_speechService.isSTTReady}, TTS: ${_speechService.isTTSReady}, locale: ${_speechService.currentLocaleId}');
    // ⚠️ Фикс B-6: mounted-проверка после async-гэпа в _initializeApp.
    // Пользователь может закрыть экран до окончания инициализации.
    if (!mounted) return;
    setState(() {});

    // v1.16.3: после дозагрузки вторичных баз (фоном) дорисовываем
    // навигационные кнопки «Инфузии»/«Болезни» и статус-строку.
    unawaited(_vetProvider.extendedReady.then((_) {
      if (mounted) setState(() {});
    }));
  }
  
  /// Обработка wake word - когда пользователь сказал "ВетВойс"
  void _handleWakeWord(_) {
    // Task 264, ревью п.17: события singleton-сервиса могут прилететь,
    // когда экран уже разобран (async-gap) — setState только живому State.
    if (!mounted) return;
    // Task 279: partial и final одной фразы приходят отдельными событиями.
    if (_wakeWordSessionActive) {
      debugPrint('🎯 Wake word duplicate ignored (session active)');
      return;
    }
    _wakeWordSessionActive = true;
    // Страховка: если STT так и не пришлёт конец сессии, не залипаем навсегда.
    _wakeSessionTimer?.cancel();
    _wakeSessionTimer = Timer(const Duration(seconds: 25), () {
      // Страховка: сессия считается законченной, Vosk поднимаем обратно --
      // иначе wake-режим молча умирал до ручного тапа.
      _wakeWordSessionActive = false;
      _restartWakeWordIfNeeded();
    });

    debugPrint('🎯 Wake word detected!');
    // Клавиатура не должна перекрывать диалог и распознавание.
    _dismissKeyboard();
    
    // КРИТИЧЕСКИ ВАЖНО: сначала останавливаем Vosk чтобы освободить микрофон!
    // Без этого STT (speech_to_text) не сможет получить доступ к аудио
    setState(() {
      _voiceStatusText = 'Скажите команду...';
      _wakeWordEnabled = false; // Временно приостанавливаем Vosk
      _wakeWordAnimationController.stop();
      _wakeWordAnimationController.reset();
    });
    _syncKeepAwake(); // Task 282: идёт сессия команды
    // НЕ сбрасываем _wasWakeWordManuallyEnabled — он нужен для перезапуска
    
    // Используем callback вместо hardcoded delay — ждём реального освобождения микрофона
    var micHandled = false; // нативный слой может вызвать callback несколько раз
    _wakeWordService.setMicReleaseCallback(() async {
      if (micHandled) return;
      micHandled = true;
      _wakeWordService.clearMicReleaseCallback();
      // ⚠️ Фикс B-2: ранее использовался Future.delayed(500мс), которого
      // недостаточно для произнесения слова «Слушаю». TTS с awaitSpeakCompletion(true)
      // разрешает дождаться окончания речи — STT стартует ТОЛЬКО после завершения TTS,
      // иначе STT услышит собственное TTS («voice input not recognizing words»).
      if (!mounted) return;
      await _speechService.speak('Слушаю');
      if (!mounted) return;
      await _speechService.startListening();
    });
    _wakeWordService.stopListening();
  }
  
  /// Ошибка wake word detection
  void _handleWakeWordError(String error) {
    if (!mounted) return; // Task 264, ревью п.17
    setState(() {
      _voiceStatusText = 'Ошибка wake word: $error';
    });
    debugPrint('❌ Wake word error: $error');
  }
  
  /// Частичный результат wake word - показывает что услышал
  void _handleWakeWordPartial(String text) {
    if (!mounted) return; // Task 264, ревью п.17
    setState(() {
      _wakeWordHeard = text;
    });
    debugPrint('🎤 Wake word partial: $text');
  }
  
  /// Включить/выключить wake word режим
  Future<void> _toggleWakeWord() async {
    if (_isTransitioning) return;
    // Фаза 3: включение/выключение фонового слушания — значимое действие.
    AppHaptics.confirm();
    _isTransitioning = true;

    try {
      if (_wakeWordSessionActive) {
        // Нажали кнопку во время wake-сессии (она показывает «выкл»):
        // отменяем ожидающий старт STT и возвращаем обычный тумблер.
        _wakeWordSessionActive = false;
        _wakeSessionTimer?.cancel();
        _wakeWordService.clearMicReleaseCallback();
        await _speechService.stopListening();
        if (!mounted) return;
      }
      // Task 298: решаем по фактическому состоянию Vosk, а не по кэшу UI --
      // после wake-сессии кэш мог разойтись с реальностью, и первый тап
      // «включал» мёртвый режим (второй тап оживлял).
      _wakeWordEnabled = !_wakeWordService.isListening;
      _wasWakeWordManuallyEnabled = _wakeWordEnabled; // Запоминаем ручное включение
      
      if (_wakeWordEnabled) {
        _wakeWordAnimationController.repeat();
        
        // КРИТИЧЕСКИ: останавливаем STT перед Vosk — микрофон — shared resource
        if (_speechService.isListening) {
          await _speechService.stopListening();
          // Task 264, ревью п.10/п.17: async-gap — экран могли разобрать,
          // пока STT останавливался.
          if (!mounted) return;
        }
        // Останавливаем hands-free если был включён (конфликт микрофона)
        if (_handsFreeMode) {
          _handsFreeMode = false;
          _handsFreeController.stop();
          _speechService.setContinuousMode(false);
        }
        
        await _wakeWordService.startListening();
        // Task 264, ревью п.10/п.17: async-gap — setState после dispose.
        if (!mounted) return;
        
        if (_wakeWordService.isInitialized) {
          _speechService.speak('Скажите ВетВойс для активации');
          setState(() {
            _wakeWordHeard = '';
          });
        } else if (_wakeWordService.isModelLoading) {
          _speechService.speak('Загружается модель голоса');
        } else {
          _speechService.speak('Ошибка инициализации голоса');
        }
      } else {
        _wasWakeWordManuallyEnabled = false;
        _wakeWordAnimationController.stop();
        _wakeWordAnimationController.reset();
        await _wakeWordService.stopListening();
        // Task 264, ревью п.10/п.17: async-gap — setState после dispose.
        if (!mounted) return;
        setState(() {
          _wakeWordHeard = '';
        });
      }
      
      setState(() {});
    } finally {
      _isTransitioning = false;
      _syncKeepAwake(); // Task 282: экран активен, пока идёт голосовой режим
    }
  }

  void _handleVoiceError(String error) {
    if (!mounted) return; // Task 264, ревью п.17
    setState(() {
      _voiceStatusText = 'Ошибка: $error';
      _voiceHint = 'Нажмите микрофон для повторной попытки';
    });
  }

  void _handleVoiceCommand(VoiceCommand command) {
    if (!mounted) return; // Task 264, ревью п.17: событие после dispose
    switch (command.type) {
      case VoiceCommandType.stop:
        _speechService.stopSpeaking();
        _speechService.stopListening();
        _speechService.setContinuousMode(false);
        _wakeWordService.stopListening();
        setState(() {
          _handsFreeMode = false;
          _wakeWordEnabled = false;
          _handsFreeController.stop();
          _wakeWordAnimationController.stop();
          _voiceStatusText = 'Остановлено';
        });
        break;
        
      case VoiceCommandType.repeat:
        _speakResult();
        break;
        
      case VoiceCommandType.reset:
        _resetForm();
        _speechService.speak('Сброс выполнен. Начните заново.');
        break;
        
      case VoiceCommandType.help:
        _speakHelp();
        break;
        
      case VoiceCommandType.continuous:
        _toggleHandsFree();
        break;
        
      case VoiceCommandType.speakResult:
        _speakResult();
        break;
        
      case VoiceCommandType.animal:
        // Обрабатывается в основном парсере
        break;
        
      case VoiceCommandType.earMode:
        _toggleWakeWord();
        break;
    }
  }

  void _speakHelp() {
    const helpText = '''
      Говорите естественно. Например: "собака 15 килограмм энрофлоксацин".
      Или по очереди: сначала животное, потом вес, потом препарат.
      Команды: стоп, повтори, сброс, помощь.
      Скажите "без рук" для автоматического режима.
    ''';
    _speechService.speak(helpText);
  }

  Future<void> _toggleHandsFree() async {
    if (_isTransitioning) return;
    _isTransitioning = true;

    try {
      _handsFreeMode = !_handsFreeMode;
      _speechService.setContinuousMode(_handsFreeMode);
      
      if (_handsFreeMode) {
        _handsFreeController.repeat();
        // КРИТИЧЕСКИ: останавливаем Vosk — он забирает микрофон и STT не работает
        if (_wakeWordEnabled) {
          _wakeWordEnabled = false;
          _wasWakeWordManuallyEnabled = false;
          _wakeWordAnimationController.stop();
          _wakeWordAnimationController.reset();
          await _wakeWordService.stopListening();
          // Task 264, ревью п.10/п.17: async-gap — setState после dispose.
          if (!mounted) return;
        }
        // Ждём завершения TTS перед стартом STT,
        // чтобы STT не слышал собственное TTS.
        _startHandsFreeListening();
      } else {
        _handsFreeController.stop();
        _speechService.stopListening();
        _speechService.speak('Режим без рук выключен.');
        // Перезапускаем wake word если был включён
        // (здесь не перезапускаем т.к. пользователь явно выключил hands-free)
      }
      
      setState(() {});
    } finally {
      _isTransitioning = false;
      _syncKeepAwake(); // Task 282: экран активен, пока идёт голосовой режим
    }
  }

  /// Запускает STT после завершения TTS-анонса в hands-free режиме.
  /// Отдельный метод чтобы избежать race condition fire-and-forget async.
  Future<void> _startHandsFreeListening() async {
    try {
      await _speechService.speak('Режим без рук включён. Говорите после сигнала.');
    } catch (e) {
      debugPrint('⚠️ TTS error in hands-free: $e');
    }
    if (_handsFreeMode && mounted) {
      try {
        await _speechService.startListening();
      } catch (e) {
        debugPrint('⚠️ STT start error in hands-free: $e');
      }
    }
  }

  /// Голосом распознано несколько препаратов — даём выбрать тапом,
  /// а не тупиковую подсказку «уточните название».
  ///
  /// Task 271: одинаковые названия (десятки форм одного МНН) группируются
  /// в раскрывающуюся секцию — иначе «энрофлоксацин» даёт 65 плоских строк.
  Future<void> _pickVoiceCandidate(List<CalcDrug> candidates) async {
    final chosen = await showModalBottomSheet<CalcDrug>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        var query = '';
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final q = query.trim().toLowerCase();
            final filtered = q.isEmpty
                ? candidates
                : candidates
                    .where((d) =>
                        d.name.toLowerCase().contains(q) ||
                        d.inn.toLowerCase().contains(q) ||
                        d.form.toLowerCase().contains(q))
                    .toList();
            final groups = <String, List<CalcDrug>>{};
            for (final drug in filtered) {
              groups.putIfAbsent(drug.name, () => []).add(drug);
            }
            return SafeArea(
              child: Padding(
                // Клавиатура фильтра не должна закрывать список.
                padding: EdgeInsets.only(
                    bottom: MediaQuery.of(ctx).viewInsets.bottom),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(ctx).size.height * 0.6,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Text(
                            'Какой препарат? (${filtered.length} из ${candidates.length})',
                            style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.textPrimary)),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: TextField(
                          decoration: const InputDecoration(
                            hintText: 'Фильтр: название, МНН, форма',
                            prefixIcon: Icon(Icons.search),
                            isDense: true,
                          ),
                          onChanged: (value) =>
                              setSheetState(() => query = value),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          children: [
                            if (groups.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(24),
                                child: Center(
                                    child: Text('Ничего не найдено')),
                              ),
                            for (final entry in groups.entries)
                              if (entry.value.length == 1)
                                _candidateTile(ctx, entry.value.first)
                              else
                                ExpansionTile(
                                  title: Text(entry.key,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis),
                                  subtitle:
                                      Text('${entry.value.length} форм'),
                                  children: [
                                    for (final drug in entry.value)
                                      _candidateTile(ctx, drug, dense: true),
                                  ],
                                ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    if (!mounted || chosen == null) return;
    _vetProvider.selectDrug(chosen);
    setState(() {
      _voiceStatusText = 'Выбран ${chosen.name}';
      _voiceHint = _voiceHint.isEmpty
          ? 'Препарат: ${chosen.name}'
          : '$_voiceHint, препарат: ${chosen.name}';
    });
  }

  Widget _candidateTile(BuildContext ctx, CalcDrug drug, {bool dense = false}) {
    final subtitle = [drug.form, drug.inn]
        .where((s) => s.isNotEmpty)
        .join(' · ');
    final details = [
      if (drug.concentration > 0)
        '${drug.concentration.toStringAsFixed(drug.concentration >= 10 ? 0 : 2)} '
            '${drug.concentrationUnit}',
      if (drug.doseUnit.isNotEmpty) drug.doseUnit,
    ].join(' · ');
    return ListTile(
      dense: dense,
      title: Text(drug.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [subtitle, details].where((s) => s.isNotEmpty).join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () => Navigator.of(ctx).pop(drug),
    );
  }

  void _handleVoiceInput(String text) {
    if (!mounted) return; // Task 264, ревью п.17: async-gap события стрима
    setState(() {
      _voiceStatusText = '"$text"';
    });

    // Получаем список названий доступных препаратов
    final drugNames = _vetProvider.availableDrugs.map((d) {
      if (d is CalcDrug) return d.name;
      if (d is RegistryDrug) return d.tradeName;
      return '';
    }).toList();

    final result = VoiceInputParser.parse(text, availableDrugs: drugNames);
    
    bool somethingChanged = false;

    // Обрабатываем животное
    if (result.hasAnimal && result.animalMatch != null) {
      final animalId = result.animalMatch!.id;
      if (_vetProvider.selectedAnimalId != animalId) {
        _vetProvider.selectAnimal(animalId);
        somethingChanged = true;
        setState(() {
          _voiceHint = 'Животное: ${_vetProvider.selectedAnimal?.name ?? animalId}';
        });
      }
    }

    // Обрабатываем пол
    if (result.hasGender && result.genderMatch != null) {
      final gender = result.genderMatch!.gender == VoiceGender.male 
          ? Gender.male 
          : Gender.female;
      if (_vetProvider.gender != gender) {
        _vetProvider.setGender(gender);
        somethingChanged = true;
        setState(() {
          _voiceHint = _voiceHint.isEmpty 
              ? 'Пол: ${gender == Gender.male ? "самец" : "самка"}'
              : '$_voiceHint, пол: ${gender == Gender.male ? "самец" : "самка"}';
        });
      }
    }

    // Обрабатываем возраст
    if (result.hasAge && result.ageMatch != null) {
      final ageMonths = result.ageMatch!.months;
      if (_vetProvider.ageMonths != ageMonths) {
        _vetProvider.setAgeMonths(ageMonths);
        somethingChanged = true;
        setState(() {
          _voiceHint = _voiceHint.isEmpty 
              ? 'Возраст: ${result.ageMatch!.matchedText}'
              : '$_voiceHint, возраст: ${result.ageMatch!.matchedText}';
        });
      }
    }

    // Обрабатываем стадо/количество голов
    if (result.hasHerdCount && result.herdCount != null) {
      // Сначала запоминаем число (режим выключен — пересчёта нет), затем
      // включаем режим: один пересчёт уже с новым поголовьем.
      _vetProvider.setHerdCount(result.herdCount!);
      // Task 270: голосовая команда «стадо 50» должна и ВКЛЮЧАТЬ режим.
      // Раньше счётчик сохранялся, но herdMode оставался выключенным, и
      // результат не менялся до ручного тумблера («первый запрос в молоко,
      // второй уже считает»).
      if (!_vetProvider.herdMode) {
        _vetProvider.setHerdMode(true);
      }
      _herdCountController.text = _vetProvider.herdCount.toString();
      somethingChanged = true;
      setState(() {
        _voiceHint = _voiceHint.isEmpty
            ? 'Стадо: ${result.herdCount} гол.'
            : '$_voiceHint, стадо: ${result.herdCount} гол.';
      });
    }

    // Обрабатываем вес
    if (result.hasWeight) {
      // toInt() терял дробную часть: «сто с половиной» показывалось как 100,
      // хотя в расчёт уходило 100.5.
      final weight = result.weight!;
      _weightController.text = weight == weight.roundToDouble()
          ? weight.toInt().toString()
          : weight.toString();
      _vetProvider.setWeight(weight);
      _validateWeight(weight);
      somethingChanged = true;
    }

    // Обрабатываем беременность/лактацию
    if (result.pregnancy != null) {
      _vetProvider.setPregnancyPeriod(result.pregnancy!);
      somethingChanged = true;
      final label = switch (result.pregnancy!) {
        PregnancyPeriod.early => 'беременность (1/3)',
        PregnancyPeriod.mid => 'беременность (2/3)',
        PregnancyPeriod.late => 'беременность (3/3)',
        PregnancyPeriod.lactating => 'лактация',
        PregnancyPeriod.notPregnant => 'не беременна',
      };
      setState(() {
        _voiceHint = _voiceHint.isEmpty
            ? 'Период: $label'
            : '$_voiceHint, период: $label';
      });
    }

    // Обрабатываем препарат
    if (result.hasDrug && result.drugMatch != null) {
      // Task 272: все кандидаты (фильтр в шторке), а не только первые 20.
      final candidates = _vetProvider.findDrugCandidates(result.drugMatch!.inn, limit: 200);
      if (candidates.length == 1) {
        _vetProvider.selectDrug(candidates.first);
        somethingChanged = true;
        setState(() {
          _voiceHint = _voiceHint.isEmpty 
              ? 'Препарат найден: ${candidates.first.name}'
              : '$_voiceHint, препарат: ${candidates.first.name}';
        });
      } else if (candidates.length > 1) {
        setState(() {
          _voiceStatusText = 'Найдено несколько препаратов (${candidates.length}) — выберите';
          _voiceHint = _voiceHint.isEmpty
              ? 'Уточните препарат'
              : '$_voiceHint, уточните препарат';
        });
        // Текст «уточните» без возможности уточнить — тупик: показываем
        // тапабельный список. Не угадываем за пользователя.
        unawaited(_pickVoiceCandidate(candidates));
      } else {
        setState(() {
          _voiceStatusText = 'Препарат "${result.drugMatch!.matchedAlias}" не найден';
        });
      }
    }

    // Обновляем подсказку
    if (!result.hasAnimal && !result.hasWeight && !result.hasDrug && !result.hasGender && !result.hasAge) {
      setState(() {
        _voiceHint = 'Не распознано. Попробуйте: "крс самка 2 года 400 кг энрофлоксацин"';
      });
    }

    setState(() {});

    // Task 298: в режиме «без рук» плавно подводим экран к подсказке
    // распознанного, чтобы было видно, что вводится. В ручном режиме не
    // трогаем: врач сам читает и правит поля, автоскролл только мешает.
    // Если уже есть результат -- его карточку покажет _scrollToResult ниже.
    if (_handsFreeMode && !_vetProvider.result.hasResult) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_handsFreeMode) return;
        final hintContext = _voiceHintKey.currentContext;
        if (hintContext == null) return;
        Scrollable.ensureVisible(
          hintContext,
          duration: const Duration(milliseconds: 450),
          curve: Curves.easeInOutCubic,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      });
    }

    // Task 280: после голосового расчёта прокручиваем к карточке результата,
    // чтобы её не пришлось искать вручную.
    if (somethingChanged && _vetProvider.result.hasResult) {
      _scrollToResult();
    }

    // Если что-то изменилось и есть результат - озвучиваем
    if (somethingChanged && _vetProvider.result.hasResult && _autoSpeakResult) {
      // Task 264, ревью п.10: отменяемый Timer вместо голого
      // Future.delayed — колбэк не выстрелит после dispose экрана.
      _autoSpeakTimer?.cancel();
      _autoSpeakTimer = Timer(const Duration(milliseconds: 300), () {
        if (!mounted) return;
        if (_vetProvider.result.hasResult) {
          _speakResult();
        }
      });
    }

    // ПЕРЕЗАПУСК: После завершения STT перезапускаем Vosk если wake word был включен
    // Это критично для микрофонного менеджмента — Vosk и STT не могут работать одновременно
    _restartWakeWordIfNeeded();
  }

  /// Перезапускает wake word (Vosk) если пользователь ранее его включил
  /// Вызывается после завершения STT сессии
  void _restartWakeWordIfNeeded() {
    if (!mounted) return;
    // Task 279: пока идёт wake-сессия команды, Vosk не перезапускаем.
    if (_wakeWordSessionActive) return;
    if (!_wasWakeWordManuallyEnabled) return;
    if (_isListening) return; // STT ещё слушает
    if (_handsFreeMode) return; // Hands-free режим активен
    
    // Отменяем предыдущий таймер если был
    _wakeWordRestartTimer?.cancel();
    
    // Даём время STT полностью освободить микрофон
    _wakeWordRestartTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      if (!_wasWakeWordManuallyEnabled || _handsFreeMode) return;
      // Task 265: isListening в UI становится true только ПОСЛЕ
      // await listen(), поэтому в окне старта STT проверка «_isListening»
      // пропускала запуск Vosk: он забирал микрофон, и speech_to_text
      // мгновенно падал с timeout/no-match («раз через раз»). Спрашиваем
      // сам сервис.
      if (_speechService.isStarting || _speechService.isListening) {
        _restartWakeWordIfNeeded();
        return;
      }
      // v1.16.1: если ещё звучит TTS-ответ — перезапускаем позже,
      // иначе Vosk услышит собственную озвучку приложения.
      if (_speechService.isSpeaking) {
        _restartWakeWordIfNeeded();
        return;
      }
      
      debugPrint('🔄 Restarting Vosk wake word after STT session');
      _wakeWordService.startListening().then((_) {
        if (!mounted) return;
        // Task 298: гонка -- пока Vosk стартовал, могла начаться новая
        // wake-сессия (слово уже поймали) или пользователь выключил режим.
        // Раньше здесь безусловно ставилось «включено», UI расходился с
        // реальностью (Vosk остановлен), и режим оживал только со второго
        // тапа. Теперь состояние UI выставляем, только если оно актуально.
        if (_wakeWordSessionActive || !_wasWakeWordManuallyEnabled) return;
        setState(() {
          _wakeWordEnabled = true;
          _wakeWordAnimationController.repeat();
        });
        _syncKeepAwake();
      });
    });
  }

  /// Task 265: запуск Vosk только когда STT точно освободил микрофон.
  /// `isListening` в UI запаздывает (становится true после await listen()),
  /// поэтому опираемся на состояние сервиса; занято — повторим через 300 мс.
  void _scheduleVoskRestart([int attempt = 0]) {
    _wakeWordRestartTimer?.cancel();
    _wakeWordRestartTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || !_wakeWordEnabled) return;
      if (_speechService.isStarting || _speechService.isListening) {
        if (attempt < 10) _scheduleVoskRestart(attempt + 1);
        return;
      }
      _wakeWordService.startListening();
    });
  }

  // Task 272: _isTransitioning проверялся, но в этом обработчике нигде не
  // выставлялся, поэтому быстрый двойной тап успевал дёрнуть stop+start
  // подряд. Простой дебаунс по времени надёжнее флага без await-границ.
  DateTime? _lastMicTap;

  void _onMicTap() {
    final now = DateTime.now();
    final last = _lastMicTap;
    if (_isTransitioning) return;
    if (last != null && now.difference(last) < const Duration(milliseconds: 500)) {
      return;
    }
    _lastMicTap = now;
    // Клавиатура не должна висеть поверх распознавания.
    _dismissKeyboard();
    if (_isListening) {
      _speechService.stopListening();
      // Если wake word был активен — перезапускаем его после остановки STT
      if (_wakeWordEnabled) {
        _wakeWordRestartTimer?.cancel();
        _scheduleVoskRestart();
      }
    } else {
      // КРИТИЧЕСКИ: останавливаем Vosk перед STT — микрофон не может быть занят двумя сервисами
      if (_wakeWordEnabled) {
        // Используем callback для ожидания освобождения микрофона
        _wakeWordService.setMicReleaseCallback(() {
          _wakeWordService.clearMicReleaseCallback();
          if (mounted) {
            _speechService.startListening();
          }
        });
        _wakeWordService.stopListening();
      } else {
        _speechService.startListening();
      }
    }
    _syncKeepAwake(); // Task 282
  }

  void _onAnimalSelected(String animalId) {
    _vetProvider.selectAnimal(animalId);
    if (_vetProvider.weight > 0) {
      _validateWeight(_vetProvider.weight);
    }
    setState(() {});
  }

  void _onDrugSelected(dynamic drug) {
    debugPrint('🔍 _onDrugSelected: ${drug.runtimeType}');
    if (drug is CalcDrug) {
      debugPrint('✅ Выбран CalcDrug: ${drug.name}');
      _vetProvider.selectDrug(drug);
    } else if (drug is Drug) {
      debugPrint('✅ Выбран Drug: ${drug.name}');
      _vetProvider.selectDrug(drug);
    } else if (drug is RegistryDrug) {
      debugPrint('✅ Выбран RegistryDrug: ${drug.tradeName}');
      _vetProvider.selectRegistryDrug(drug);
    } else {
      debugPrint('❌ Неизвестный тип препарата: ${drug.runtimeType}');
    }
    _dismissKeyboard();
    setState(() {});
    // Автоскролл к результату если он есть
    if (_vetProvider.result.hasResult) _scrollToResult();
  }

  void _onWeightChanged(String value) {
    // Task 178: RU-локаль даёт запятую — раньше «12,5» молча превращалось
    // в вес 0 (double.tryParse запятую не принимает, decimal-клавиатура
    // на русском телефоне даёт именно её).
    final weight = parseDecimal(value);
    if (weight != null) {
      _vetProvider.setWeight(weight);
      _validateWeight(weight);
    } else {
      _vetProvider.setWeight(0);
      _weightValidation = null;
    }
    setState(() {});
  }

  void _validateWeight(double weight) {
    final animal = _vetProvider.selectedAnimal;
    if (animal != null) {
      _weightValidation = animal.validateWeight(weight);
    } else {
      _weightValidation = null;
    }
  }

  void _speakResult() {
    final text = _vetProvider.getResultSpeechText();
    if (text.isNotEmpty) {
      _speechService.speak(text, showStopButton: true);
    } else if (!_vetProvider.result.hasResult) {
      _speechService.speak(
        'Результат пока не рассчитан. Укажите животное, вес и препарат.',
        showStopButton: true,
      );
    }
  }

  void _resetForm() {
    _weightController.clear();
    // Сброс формы выключает режим стада, иначе тумблер остаётся включённым
    // с поголовьем 1 и путает следующий расчёт.
    _vetProvider.setHerdMode(false);
    _vetProvider.setHerdCount(1);
    _herdCountController.clear();
    _vetProvider.reset();
    _weightValidation = null;
    _voiceStatusText = '';
    _voiceHint = '';
    setState(() {});
  }

  @override
  void dispose() {
    // Отменяем все StreamSubscription чтобы не было утечек
    _onWordsRecognizedSub?.cancel();
    _onSTTStateChangedSub?.cancel();
    _onCommandSub?.cancel();
    _onSTTErrorSub?.cancel();
    _onWakeWordSub?.cancel();
    _onWakeWordStateChangedSub?.cancel();
    _onWakeWordErrorSub?.cancel();
    _onWakeWordPartialSub?.cancel();
    _onDownloadProgressSub?.cancel();
    _onSpeakingStateChangedSub?.cancel();

    // Снимаем mic release callback
    _wakeWordService.clearMicReleaseCallback();

    // Отменяем отложенные таймеры
    _wakeWordRestartTimer?.cancel();
    _wakeSessionTimer?.cancel(); // Task 279
    // Task 264, ревью п.10: отложенные колбэки озвучки/автоскролла
    // умирают вместе с экраном
    _autoSpeakTimer?.cancel();
    _scrollToResultTimer?.cancel();

    _weightController.dispose();
    _herdCountController.dispose();
    _weightFocusNode.dispose();
    _scrollController.dispose();
    _speechService.dispose();
    _wakeWordService.dispose(); // Не убивает — только стопит
    _handsFreeController.dispose();
    _wakeWordAnimationController.dispose();
    ScreenKeepAwake.set(false); // Task 282: флаг не должен пережить экран
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // v1.18.1: явная зависимость от Theme (раньше зависимость возникала
    // случайно — через иконку-тогл в actions). Смена темы должна гарантированно
    // перестраивать вкладку-калькулятор, пока она «живая» в IndexedStack.
    Theme.of(context);
    return Scaffold(
      backgroundColor: AppTheme.white,
      body: SafeArea(
        child: _vetProvider.isLoading
            ? _buildLoadingScreen()
            : _buildMainContent(),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: _isSpeakingResponse
          ? SizedBox(
              width: 180,
              height: 64,
              child: FloatingActionButton.extended(
                onPressed: () async {
                  await _speechService.stopSpeaking();
                },
                backgroundColor: AppTheme.errorRed,
                foregroundColor: AppTheme.white,
                icon: const Icon(Icons.stop_circle_rounded, size: 30),
                label: const Text(
                  'СТОП',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildLoadingScreen() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
            CircularProgressIndicator(
            color: AppTheme.safeGreen,
          ),
          const SizedBox(height: 24),
          Text(
            _vetProvider.statusMessage,
            style: TextStyle(
              fontSize: 16,
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// Закрыть клавиатуру при тапе вне поля
  void _dismissKeyboard() {
    _weightFocusNode.unfocus();
    FocusScope.of(context).unfocus();
  }

  /// Task 282: держать экран включённым, пока идёт голосовой ввод
  /// (wake word / STT / hands-free).
  void _syncKeepAwake() {
    ScreenKeepAwake.set(
        _wakeWordEnabled || _isListening || _handsFreeMode || _wakeWordSessionActive);
  }

  Widget _buildMainContent() {
    return GestureDetector(
      onTap: _dismissKeyboard,
      behavior: HitTestBehavior.opaque,
      child: SingleChildScrollView(
        controller: _scrollController,
        // Свайп по контенту (в т.ч. на экране расчёта) убирает клавиатуру.
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.all(AppTheme.paddingMedium),
        // На широких экранах (ПК/планшет) контент не растягивается на всю
        // ширину окна: колонка по центру до 1000dp.
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(),
          const SizedBox(height: 16),
          
          // Hands-free режим переключатель (только мобильные платформы)
          if (isMobilePlatform) _buildHandsFreeToggle(),
          
          const SizedBox(height: 24),
          _buildAnimalSelector(),
          
          if (_vetProvider.selectedAnimalId != null) ...[
            const SizedBox(height: 20),
            AnimalParamsSelector(
              gender: _vetProvider.gender,
              pregnancyPeriod: _vetProvider.pregnancyPeriod,
              ageMonths: _vetProvider.ageMonths,
              ageCategory: _vetProvider.ageCategory,
              pregnancyTerm: _vetProvider.selectedAnimal?.pregnancyTerm ?? 'Беременность',
              showGender: _vetProvider.selectedAnimal?.hasGender ?? true,
              onGenderChanged: (g) => setState(() => _vetProvider.setGender(g)),
              onPregnancyChanged: (p) => setState(() => _vetProvider.setPregnancyPeriod(p)),
              onAgeChanged: (a) => setState(() => _vetProvider.setAgeMonths(a)),
            ),
          ],
          
          const SizedBox(height: 24),
          _buildInputBlock(),
          
          const SizedBox(height: 24),
          _buildMicButton(),
          
          if (_voiceStatusText.isNotEmpty) ...[
            const SizedBox(height: 12),
            _buildVoiceStatus(),
          ],
          
          if (_voiceHint.isNotEmpty) ...[
            const SizedBox(height: 8),
            _buildVoiceHint(),
          ],
          
          const SizedBox(height: 24),
          ResultCard(
            result: _vetProvider.result,
            onSpeak: _speakResult,
            // v1.16.3: без этого кнопка «В историю» вообще не показывалась
            // (условие widget.animalName != null), история пустовала —
            // «история так и не заработала».
            animalName: _vetProvider.selectedAnimal?.name,
            weightKg: _vetProvider.weight,
            // Task 294: источник базы прямо в карточке.
            dbVersion: _vetProvider.calcDatabase?.version,
          ),
          
          const SizedBox(height: 24),
          _buildQuickActions(),
          
          const SizedBox(height: 24),
        ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHandsFreeToggle() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _handsFreeMode 
            ? AppTheme.safeGreen.withOpacity(0.1)
            : AppTheme.backgroundGray,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        border: Border.all(
          color: _handsFreeMode 
              ? AppTheme.safeGreen.withOpacity(0.5)
              : Colors.transparent,
        ),
      ),
      child: Row(
        children: [
          // Анимированный индикатор hands-free
          AnimatedBuilder(
            animation: _handsFreeController,
            builder: (context, child) {
              return Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _handsFreeMode
                      ? AppTheme.safeGreen.withOpacity(0.5 + _handsFreeController.value * 0.5)
                      : AppTheme.textTertiary,
                  boxShadow: _handsFreeMode
                      ? [
                          BoxShadow(
                            color: AppTheme.safeGreen.withOpacity(0.3),
                            blurRadius: 8,
                            spreadRadius: 2,
                          )
                        ]
                      : null,
                ),
              );
            },
          ),
          const SizedBox(width: 12),
          
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Режим без рук',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: _handsFreeMode ? AppTheme.safeGreen : AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _handsFreeMode 
                      ? 'Автоматическое распознавание'
                      : 'Скажите "без рук" для активации',
                  style: TextStyle(
                    fontSize: 12,
                    color: _handsFreeMode ? AppTheme.safeGreen : AppTheme.textTertiary,
                  ),
                ),
              ],
            ),
          ),
          
          Switch(
            value: _handsFreeMode,
            onChanged: (_) => _toggleHandsFree(),
            activeColor: AppTheme.safeGreen,
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            // Task 194: заголовок вкладки «Калькулятор» — Prata (дисплей DS,
            // как на всех AppBar); раньше жил на Inter w700.
            // B5 (аудит 26.11.2026): на 320dp заголовок 28px + wake-word
            // кнопка + 2 IconButton не помещались в Row (RenderFlex
            // overflow) — теперь заголовок в Expanded с ellipsis; функционал
            // контролов не тронут.
            Expanded(
              child: Text(
                'VetVoice AI',
                style: TextStyle(
                  fontFamily: AppTheme.fontDisplay,
                  fontSize: AppTheme.fontSizeTitle,
                  fontWeight: FontWeight.w400,
                  color: AppTheme.textPrimary,
                  letterSpacing: -0.2,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            // v1.16.3: компактный ряд системных контролов. Раньше здесь же
            // висели 8 функциональных кнопок — Row переполнялся на реальных
            // экранах, правая часть (протоколы, каренция) уходила за край
            // («не вижу вкладки протоколов»).
            Row(
              children: [
                // Кнопка wake word - слушает "ВетВойс" как Ok Google
                // (только мобильные: Vosk-канал есть лишь в Android/iOS).
                if (isMobilePlatform) ...[
                  _buildWakeWordButton(),
                  const SizedBox(width: 4),
                ],
                // Кнопка автоозвучивания
                IconButton(
                  onPressed: () => setState(() => _autoSpeakResult = !_autoSpeakResult),
                  icon: Icon(
                    _autoSpeakResult ? Icons.volume_up : Icons.volume_off,
                    color: _autoSpeakResult ? AppTheme.safeGreen : AppTheme.textTertiary,
                  ),
                  tooltip: _autoSpeakResult ? 'Автоозвучивание включено' : 'Автоозвучивание выключено',
                ),
                // v1.16.1: быстрый переключатель темы
                IconButton(
                  onPressed: () {
                    final isDark = Theme.of(context).brightness == Brightness.dark;
                    _themeService.setThemeMode(
                        isDark ? ThemeMode.light : ThemeMode.dark);
                  },
                  icon: Icon(
                    Theme.of(context).brightness == Brightness.dark
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                  ),
                  color: AppTheme.textSecondary,
                  tooltip: Theme.of(context).brightness == Brightness.dark
                      ? 'Светлая тема'
                      : 'Тёмная тема',
                ),
                // Кнопка настроек
                IconButton(
                  onPressed: () {
                    Navigator.push(
                      context,
                      DsRoute(
                        builder: (_) => const SettingsScreen(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.settings_outlined),
                  color: AppTheme.textSecondary,
                  tooltip: 'Настройки',
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        // v1.18.0 (Фаза 2): лента фич-чипов переехала на вкладку «Главная»
        // (HomeGridScreen: 2×3 сетка + safety-кластер) и «Ещё» (MoreScreen).
        // Здесь — только статус-строка; микрофонный контур не изменён.
        // C9 (аудит 26.11.2026): если ядро баз не загрузилось — честная
        // ошибка с «Повторить» (приложение офлайн, «проверьте сеть» — ложь).
        Builder(builder: (context) {
          final coreFailed = _databasesFailed;
          return Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: coreFailed
                      ? AppTheme.errorRed
                      : (_vetProvider.isOnline
                          ? AppTheme.safeGreen
                          : AppTheme.warningOrange),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              if (!coreFailed &&
                  (_wakeWordEnabled ||
                      _wakeWordService.isModelLoading ||
                      _wakeWordService.errorMessage != null)) ...[
                Icon(
                  _wakeWordService.errorMessage != null
                      ? Icons.error_outline
                      : Icons.mic,
                  size: 14,
                  color: _wakeWordService.errorMessage != null
                      ? AppTheme.errorRed
                      : AppTheme.textTertiary,
                ),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Text(
                  coreFailed
                      ? 'Не удалось загрузить базы препаратов'
                      : _wakeWordService.isModelLoading
                          ? _wakeWordService.loadingMessage
                          : (_wakeWordService.errorMessage != null
                              ? _wakeWordService.errorMessage!
                              : (_wakeWordEnabled
                                  ? 'Скажите "ВетВойс"...'
                                  : _vetProvider.statusMessage)),
                  style: TextStyle(
                    fontSize: AppTheme.fontSizeSmall,
                    color: coreFailed
                        ? AppTheme.errorRed
                        : (_wakeWordService.errorMessage != null
                            ? AppTheme.errorRed
                            : AppTheme.textTertiary),
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (coreFailed) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _initializeApp,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 36),
                  ),
                  child: const Text('Повторить'),
                ),
              ],
            ],
          );
        }),
        // Показываем что услышал wake word сервис
        if (_wakeWordEnabled && _wakeWordHeard.isNotEmpty) ...[
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: AppTheme.safeGreen.withOpacity(0.1),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              'Слышу: "$_wakeWordHeard"',
              style:   TextStyle(
                fontSize: 11,
                color: AppTheme.safeGreen,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ],
      ],
    );
  }
  
  /// Индикатор загрузки модели wake word — показывает конкретный этап и прогресс
  Widget _buildWakeWordLoadingIndicator() {
    final dl = _wakeWordService.downloadedMB;
    final total = _wakeWordService.totalMB;
    final message = _wakeWordService.loadingMessage;
    final isExtracting = _wakeWordService.isExtracting;

    // Определяем что показываем: МБ при скачивании, файлы при распаковке, текст при остальном
    String label;
    double? progress;

    if (isExtracting) {
      // "Распаковка: 45 / 210"
      label = message.isNotEmpty ? message : 'Распаковка...';
      // Прогресс по файлам: downloadedMB=текущие файлы, totalMB=всего файлов
      if (total > 0 && dl > 0) {
        progress = (dl / total).clamp(0.0, 1.0);
      }
    } else if (dl > 0 && total > 0 && total <= 100) {
      // Скачивание в МБ (total обычно ~44)
      label = '${dl.toStringAsFixed(dl >= 10 ? 0 : 1)} / ${total.toStringAsFixed(0)} МБ';
      progress = (dl / total).clamp(0.0, 1.0);
    } else {
      label = message.isNotEmpty ? message : 'Загрузка...';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppTheme.safeGreen.withOpacity(0.08),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppTheme.safeGreen.withOpacity(0.2), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Круговой прогресс с процентами
          SizedBox(
            // C15: было 20px под текст 7px — «100» не влезало; теперь
            // индикатор 28px и текст процентов 11px.
            width: 28,
            height: 28,
            child: Stack(
              alignment: Alignment.center,
              children: [
                CircularProgressIndicator(
                  value: progress,
                  strokeWidth: 2.5,
                  color: AppTheme.safeGreen,
                  backgroundColor: AppTheme.safeGreen.withOpacity(0.12),
                ),
                if (progress != null && progress > 0.05)
                  Center(
                    child: Text(
                      '${(progress * 100).toInt()}',
                      style:   TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.safeGreen,
                      ),
                    ),
                  )
                else
                    SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppTheme.safeGreen,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // Текст этапа
          Text(
            label,
            style:   TextStyle(
              fontSize: 11,
              color: AppTheme.safeGreen,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  /// Виджет кнопки wake word - слушает "ВетВойс" как Ok Google
  Widget _buildWakeWordButton() {
    final isReady = _wakeWordService.isInitialized;
    final isLoading = _wakeWordService.isModelLoading;
    final isActive = _wakeWordEnabled && _wakeWordService.isListening;
    
    // Если модель загружается - показываем прогресс по этапам
    if (isLoading) {
      return _buildWakeWordLoadingIndicator();
    }
    
    // Кнопка ошибки
    if (_wakeWordService.errorMessage != null) {
      // Task 264, ревью п.26: тап-цель 44 → 48dp (минимум DS/доступность)
      // + Semantics(button): GestureDetector не даёт скринридеру ни роли,
      // ни подписи.
      return Semantics(
        button: true,
        label: 'Wake word: ошибка инициализации, нажмите для повтора',
        child: GestureDetector(
          onTap: _toggleWakeWord,
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppTheme.errorRed.withOpacity(0.1),
              border: Border.all(color: AppTheme.errorRed.withOpacity(0.5), width: 1),
            ),
            child: const Icon(Icons.spatial_audio_off_outlined, size: 22, color: AppTheme.errorRed),
          ),
        ),
      );
    }
    
    return Semantics(
      button: true,
      // Task 264, ревью п.26: подпись текущего действия для скринридера.
      label: _wakeWordEnabled
          ? 'Выключить wake word «ВетВойс»'
          : 'Включить wake word «ВетВойс»',
      child: GestureDetector(
        onTap: _toggleWakeWord,
        child: AnimatedBuilder(
          animation: _wakeWordAnimationController,
          builder: (context, child) {
            return Container(
              // Task 264, ревью п.26: 44 → 48dp (минимальная тап-цель).
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _wakeWordEnabled
                    ? AppTheme.safeGreen.withOpacity(0.1 + _wakeWordAnimationController.value * 0.15)
                    : AppTheme.backgroundGray,
                border: Border.all(
                  color: _wakeWordEnabled
                      ? AppTheme.safeGreen.withOpacity(0.5 + _wakeWordAnimationController.value * 0.5)
                      : (isReady ? AppTheme.dividerGray : AppTheme.warningOrange),
                  width: _wakeWordEnabled ? 2 : 1,
                ),
                boxShadow: _wakeWordEnabled
                    ? [
                        BoxShadow(
                          color: AppTheme.safeGreen.withOpacity(0.2 + _wakeWordAnimationController.value * 0.3),
                          blurRadius: 8 + _wakeWordAnimationController.value * 8,
                          spreadRadius: 2 + _wakeWordAnimationController.value * 4,
                        ),
                      ]
                    : null,
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // Иконка
                  // Task 264, ревью п.25: обе ветки были spatial_audio_off —
                  // включённое состояние рисовалось «выключенной» иконкой.
                  Icon(
                    _wakeWordEnabled ? Icons.spatial_audio : Icons.spatial_audio_off_outlined,
                    size: 22,
                    color: _wakeWordEnabled
                        ? AppTheme.safeGreen
                        : (isReady ? AppTheme.textTertiary : AppTheme.warningOrange),
                  ),
                  // Индикатор "слушает"
                  if (isActive)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: AppTheme.safeGreen,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildAnimalSelector() {
    final animals = _vetProvider.animals;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Выберите животное',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: AppTheme.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Можно выбрать голосом: "собака", "корова", "кошка"...',
          style: TextStyle(
            fontSize: 12,
            color: AppTheme.textTertiary,
            fontStyle: FontStyle.italic,
          ),
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            // Телефон: ровно 3 колонки как раньше (голдены не дрейфуют).
            // Десктоп/планшет: компактные тайлы вместо растянутых на
            // пол-экрана карточек.
            final delegate = constraints.maxWidth < 600
                ? const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 1.0,
                  )
                : const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 120,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 1.0,
                  );
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: delegate,
              itemCount: animals.length,
              itemBuilder: (context, index) {
                final animal = animals[index];
                return AnimalCard(
                  animal: animal,
                  isSelected: _vetProvider.selectedAnimalId == animal.id,
                  onTap: () => _onAnimalSelected(animal.id),
                );
              },
            );
          },
        ),
      ],
    );
  }

  Widget _buildInputBlock() {
    final animal = _vetProvider.selectedAnimal;
    
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Вес животного',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AppTheme.textPrimary,
              ),
            ),
            if (animal != null)
              Text(
                '${animal.minWeight}-${animal.maxWeight > 100 ? "${animal.maxWeight.toStringAsFixed(0)}" : animal.maxWeight} кг',
                style: TextStyle(
                  fontSize: 12,
                  color: AppTheme.textTertiary,
                ),
              ),
          ],
        ),
        
        if (animal != null && animal.weightHint.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            animal.weightHint,
            style: TextStyle(
              fontSize: 11,
              color: AppTheme.textTertiary,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
        
        const SizedBox(height: 8),
        
        TextField(
          controller: _weightController,
          focusNode: _weightFocusNode,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textInputAction: TextInputAction.done,
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w600,
            color: _weightValidation?.hasError == true 
                ? AppTheme.errorRed 
                : AppTheme.textPrimary,
          ),
          decoration: InputDecoration(
            hintText: 'Введите вес или скажите',
            suffixText: 'кг',
            suffixStyle: TextStyle(
              fontSize: 16,
              color: AppTheme.textSecondary,
            ),
          ),
          onChanged: _onWeightChanged,
          onSubmitted: (_) {
            _dismissKeyboard();
            // Task 280: «готово» в поле веса — сразу к результату.
            if (_vetProvider.result.hasResult) _scrollToResult();
          },
        ),
        
        // Быстрые кнопки веса для животного
        if (animal != null) ...[
          const SizedBox(height: 8),
          _buildWeightPresets(animal),
        ],
        
        if (_weightValidation != null && 
            (_weightValidation!.hasError || _weightValidation!.hasWarning)) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _weightValidation!.hasError 
                  ? AppTheme.errorRed.withOpacity(0.1)
                  : AppTheme.warningOrange.withOpacity(0.1),
              borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
              border: Border.all(
                color: _weightValidation!.hasError 
                    ? AppTheme.errorRed.withOpacity(0.3)
                    : AppTheme.warningOrange.withOpacity(0.3),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _weightValidation!.hasError ? Icons.error_outline : Icons.warning_amber_outlined,
                  size: 20,
                  color: _weightValidation!.hasError 
                      ? AppTheme.errorRed 
                      : AppTheme.warningOrange,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _weightValidation!.hasError 
                        ? _weightValidation!.error 
                        : _weightValidation!.warning,
                    style: TextStyle(
                      fontSize: 13,
                      color: _weightValidation!.hasError 
                          ? AppTheme.errorRed 
                          : AppTheme.warningOrange,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        // === Расчёт на стадо (акселератор, 26.11.2026) ===
        _buildHerdToggle(),

        const SizedBox(height: 20),

        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Препарат',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AppTheme.textPrimary,
              ),
            ),
            Text(
              '${_vetProvider.totalDrugs} препаратов',
              style: TextStyle(
                fontSize: 12,
                color: AppTheme.textTertiary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Назовите препарат: "энрофлоксацин", "амоксициллин"...',
          style: TextStyle(
            fontSize: 12,
            color: AppTheme.textTertiary,
            fontStyle: FontStyle.italic,
          ),
        ),
        const SizedBox(height: 8),
        DrugDropdown(
          drugs: _vetProvider.availableDrugs,
          selectedDrug: _vetProvider.selectedDrug ?? _vetProvider.selectedRegistryDrug,
          onDrugSelected: _onDrugSelected,
          hintText: 'Поиск по названию или МНН...',
        ),
        
        // Селектор способа введения (показываем только если препарат выбран)
        if (_vetProvider.selectedDrug != null) ...[
          const SizedBox(height: 16),
          Text(
            'Способ введения',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: AppTheme.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          MethodSelector(
            availableMethodsString: _vetProvider.selectedDrug?.method ?? '',
            selectedMethod: _vetProvider.selectedMethod,
            onMethodChanged: (method) {
              setState(() {
                _vetProvider.setMethod(method);
              });
            },
          ),
        ],
      ],
    );
  }

  /// Расчёт на стадо (акселератор, 26.11.2026): доза на голову +
  /// суммарное количество препарата на всё поголовье. Вес в поле
  /// ввода трактуется как средний вес одной головы.
  Widget _buildHerdToggle() {
    final herd = _vetProvider.herdMode;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: herd
            ? AppTheme.safeGreen.withOpacity(0.1)
            : AppTheme.backgroundGray,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        border: Border.all(
          color:
              herd ? AppTheme.safeGreen.withOpacity(0.5) : Colors.transparent,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Icon(
                Icons.groups,
                size: 20,
                color: herd ? AppTheme.safeGreen : AppTheme.textTertiary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Расчёт на стадо',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              Switch(
                value: herd,
                activeColor: AppTheme.safeGreen,
                onChanged: (v) {
                  setState(() {
                    _vetProvider.setHerdMode(v);
                    if (v && _herdCountController.text.isEmpty) {
                      _herdCountController.text =
                          _vetProvider.herdCount.toString();
                    }
                  });
                },
              ),
            ],
          ),
          if (herd) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _herdCountController,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.done,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Поголовье',
                      suffixText: 'гол.',
                      suffixStyle: TextStyle(
                        fontSize: 14,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    onChanged: (v) => setState(
                      () => _vetProvider.setHerdCount(int.tryParse(v) ?? 1),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: Text(
                    'Вес — средний вес одной головы',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMicButton() {
    // Пункт владельца (акселератор, 26.11.2026): в покое кнопка красилась в
    // textPrimary — в тёмной теме это огромный белый круг 120×120, который
    // «выбивается» из интерфейса и не читается как кнопка голосового ввода.
    // Теперь в тёмной теме в покое — тёмная поверхность с зелёной
    // окантовкой и зелёным микрофоном (внятный аффорданс), активные
    // состояния и светлая тема — как раньше.
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      children: [
        // Task 297: последняя распознанная фраза -- над микрофоном, чтобы
        // было видно, что именно услышал движок, до расчёта.
        if (_speechService.lastRecognizedWords.isNotEmpty) ...[
          Text(
            _speechService.lastRecognizedWords,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
          ),
          const SizedBox(height: 8),
        ],
        Center(
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Большая кнопка микрофона
              GestureDetector(
                onTap: _onMicTap,
                onLongPress: _toggleHandsFree,
                child: Container(
                  width: 120,
                  height: 120,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _handsFreeMode
                        ? AppTheme.safeGreen
                        : (_isListening
                            ? AppTheme.safeGreen
                            : (isDark
                                ? AppTheme.darkSurface
                                : AppTheme.textPrimary)),
                    border: (isDark && !_handsFreeMode && !_isListening)
                        ? Border.all(color: AppTheme.safeGreen, width: 2)
                        : null,
                    boxShadow: (_handsFreeMode || _isListening)
                        ? [
                            BoxShadow(
                              color: AppTheme.safeGreen.withOpacity(0.5),
                              blurRadius: _isListening ? 30 : 20,
                              spreadRadius: _isListening ? 5 : 2,
                            ),
                          ]
                        : (isDark
                            ? null
                            : [
                                BoxShadow(
                                  color:
                                      AppTheme.textPrimary.withOpacity(0.3),
                                  blurRadius: 20,
                                  spreadRadius: 2,
                                ),
                              ]),
                  ),
                  child: Icon(
                    Icons.mic,
                    size: 48,
                    // Белый на зелёном — только в светлой теме; в тёмной
                    // в покое — зелёный по тёмной поверхности (не белое
                    // на белом).
                    // Task 264, ревью п.22: в dark активные состояния
                    // (hands-free/прослушивание) красят иконку белым по
                    // #3DDC7B ≈ 1.8:1 — теперь тёмный ink DS (~10:1).
                    color: (_handsFreeMode || _isListening)
                        ? (isDark ? DsDark.accentInk : Colors.white)
                        : (isDark ? AppTheme.safeGreen : Colors.white),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        
        // Статус
        Text(
          _isListening 
              ? 'Слушаю...' 
              : (_handsFreeMode 
                  ? 'Режим без рук активен' 
                  : 'Нажмите для голосового ввода'),
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w500,
            color: _isListening 
                ? AppTheme.safeGreen 
                : (_handsFreeMode ? AppTheme.safeGreen : AppTheme.textSecondary),
          ),
        ),
        
        if (_isListening) ...[
          const SizedBox(height: 8),
          SoundWaveVisualizer(isActive: true),
        ],
        
        const SizedBox(height: 8),
        Text(
          'Удерживайте для режима без рук',
          style: TextStyle(
            fontSize: 12,
            color: AppTheme.textTertiary,
          ),
        ),
      ],
    );
  }

  Widget _buildVoiceStatus() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.safeGreen.withOpacity(0.1),
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        border: Border.all(
          color: AppTheme.safeGreen.withOpacity(0.3),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.record_voice_over,
            color: AppTheme.safeGreen,
            size: 24,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              _voiceStatusText,
              style: TextStyle(
                fontSize: 15,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVoiceHint() {
    return Container(
      key: _voiceHintKey,
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.backgroundGray,
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
      ),
      child: Text(
        _voiceHint,
        style: TextStyle(
          fontSize: 13,
          color: AppTheme.textSecondary,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  void _openDiseasesScreen() {
    if (_vetProvider.diseaseDatabase != null) {
      Navigator.push(
        context,
        DsRoute(
          builder: (context) => DiseasesScreen(
            database: _vetProvider.diseaseDatabase!,
            treatmentDatabase: _vetProvider.treatmentProtocolDatabase,
            selectedAnimal: _vetProvider.selectedAnimal?.name,
          ),
        ),
      );
    }
  }

  void _openCompatibilityChecker() {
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
          // v1.16: theme-aware — в тёмной теме был белый лист с белым текстом
          decoration: BoxDecoration(
            color: Theme.of(context).brightness == Brightness.dark
                ? AppTheme.darkBackground
                : AppTheme.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: ListView(
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
            children: [
              // Ручка для перетаскивания
              // D11: унификация с home_grid — AppTheme.dividerGray
              // (был хардкод Colors.grey.shade300).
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

  // v1.18.0 (Фаза 2): _buildFeatureNav / _featureChip удалены — их маршруты
  // переехали в HomeGridScreen («Главная») и MoreScreen («Ещё»).
  // Подписки wake word/STT и обработка команд не изменены.

  Widget _buildQuickActions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Быстрые команды',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: AppTheme.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _buildQuickActionChip(
              _wakeWordEnabled ? 'ВетВойс выкл' : 'ВетВойс',
              _wakeWordEnabled ? Icons.spatial_audio_off : Icons.spatial_audio_off_outlined,
              _toggleWakeWord,
              isActive: _wakeWordEnabled,
            ),
            if (_vetProvider.diseasesCount > 0)
              _buildQuickActionChip(
                'Болезни',
                Icons.coronavirus_outlined,
                _openDiseasesScreen,
              ),
            if (_vetProvider.interactionDatabase != null && _vetProvider.interactionDatabase!.interactions.isNotEmpty)
              _buildQuickActionChip(
                'Совместимость',
                Icons.compare_arrows,
                _openCompatibilityChecker,
                isActive: false,
              ),
            _buildQuickActionChip('Сброс', Icons.refresh, _resetForm),
            _buildQuickActionChip('Повтори', Icons.volume_up, _speakResult),
            _buildQuickActionChip('Помощь', Icons.help_outline, _speakHelp),
            _buildQuickActionChip(
              _handsFreeMode ? 'Обычный режим' : 'Без рук',
              _handsFreeMode ? Icons.touch_app : Icons.pan_tool,
              _toggleHandsFree,
              isActive: _handsFreeMode,
            ),
          ],
        ),
      ],
    );
  }

  /// Быстрые пресеты веса для животного
  Widget _buildWeightPresets(dynamic animal) {
    // Получаем типичные веса
    List<double> presets;
    if (animal is Animal) {
      final mid = (animal.minWeight + animal.maxWeight) / 2;
      final step = (animal.maxWeight - animal.minWeight) / 4;
      presets = [
        animal.minWeight,
        animal.minWeight + step,
        mid,
        animal.maxWeight - step,
        animal.maxWeight,
      ];
    } else {
      return const SizedBox.shrink();
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: presets.map((w) {
          final label = w >= 100 ? '${w.toInt()}' : w >= 10 ? '${w.toInt()}' : '${w.toStringAsFixed(1)}';
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            // C7 (аудит 26.11.2026): тап-цель пресета была ~34px — теперь
            // ≥48dp (границы/полготвы в поле) и честный ripple (InkWell
            // поверх Material, а не GestureDetector).
            child: Material(
              color: AppTheme.safeGreen.withOpacity(0.08),
              borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
              child: InkWell(
                onTap: () {
                  _weightController.text = label;
                  _vetProvider.setWeight(w);
                  _validateWeight(w);
                  _dismissKeyboard();
                  setState(() {});
                },
                borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                    border: Border.all(color: AppTheme.safeGreen.withOpacity(0.2)),
                  ),
                  child: Text(
                    '$label кг',
                    style:   TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.safeGreen,
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  /// Автоскролл к карточке результата
  void _scrollToResult() {
    // Task 264, ревью п.10: отменяемый Timer вместо Future.delayed —
    // после dispose экрана continuation не трогает мёртвый ScrollController.
    _scrollToResultTimer?.cancel();
    _scrollToResultTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      if (_scrollController.hasClients) {
        // Скроллим вниз к результату
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Widget _buildQuickActionChip(String label, IconData icon, VoidCallback onTap, {bool isActive = false}) {
    return ActionChip(
      avatar: Icon(icon, size: 18, color: isActive ? AppTheme.safeGreen : AppTheme.textSecondary),
      label: Text(label),
      onPressed: onTap,
      backgroundColor: isActive ? AppTheme.safeGreen.withOpacity(0.1) : AppTheme.backgroundGray,
      side: BorderSide(
        color: isActive ? AppTheme.safeGreen.withOpacity(0.3) : Colors.transparent,
      ),
      labelStyle: TextStyle(
        fontSize: 13,
        color: isActive ? AppTheme.safeGreen : AppTheme.textPrimary,
        fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
      ),
    );
  }
}
