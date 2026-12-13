import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Task 264, ревью п.12: переиспользуем репо-хелпер мемоизации in-flight
// Future из gigaam_service (тот же паттерн, что у GigaAmService).
import 'gigaam_service.dart' show InFlightFuture;

/// Сервис wake word detection через Vosk (офлайн, через MethodChannel).
/// Синглтон — живёт на протяжении всей жизни приложения,
/// не пересоздаётся при переключении экранов.
class WakeWordService {
  static const MethodChannel _channel = MethodChannel('com.vetvoice.vosk');

  // Синглтон
  static final WakeWordService _instance = WakeWordService._internal();
  static WakeWordService get instance => _instance;
  factory WakeWordService() => _instance;
  WakeWordService._internal() {
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  // Состояния зеркалят VoskWakeWordService.State (Kotlin)
  String _state = 'IDLE';
  bool _isListening = false;
  bool _isInitialized = false;
  bool _isModelLoading = false;
  String? _errorMessage;
  String _lastHeard = '';

  // Прогресс загрузки
  double _downloadedMB = 0;
  double _totalMB = 0;
  bool _isExtracting = false;
  String _loadingMessage = '';

  // Флаг: пользователь включил wake word и ждёт когда модель загрузится
  bool _pendingStartWhenReady = false;

  // Task 281: пользователь хочет слушать, но Vosk упал в ERROR — раньше
  // wake word молча умирал до ручного переключения. Теперь 3 автоповтора
  // с нарастающей паузой; успешный LISTENING сбрасывает счётчик.
  bool _wantsListening = false;
  int _errorRestarts = 0;
  Timer? _errorRestartTimer;

  // v1.20.1 (VV-019): синхронный guard от параллельного старта — раньше
  // два startListening() успевали пройти проверки до await initialize()
  // и оба дёргали нативный старт → дубли сессий Vosk, конфликт за микрофон.
  bool _startInProgress = false;

  // Callback: вызывается когда Vosk реально освободил микрофон
  VoidCallback? _onMicReleased;

  // Геттеры
  bool get isListening => _isListening;
  bool get isInitialized => _isInitialized;
  bool get isModelLoading => _isModelLoading;
  String? get errorMessage => _errorMessage;
  String get lastHeard => _lastHeard;
  double get downloadedMB => _downloadedMB;
  double get totalMB => _totalMB;
  bool get isExtracting => _isExtracting;
  String get state => _state;
  String get loadingMessage => _loadingMessage;

  // Контроллеры стримов
  final StreamController<void> _onWakeWord = StreamController<void>.broadcast();
  final StreamController<String> _onError = StreamController<String>.broadcast();
  final StreamController<bool> _onListeningStateChanged = StreamController<bool>.broadcast();
  final StreamController<String> _onPartialResult = StreamController<String>.broadcast();
  final StreamController<void> _onDownloadProgress = StreamController<void>.broadcast();
  // v1.16.2: полный стрим смены state (IDLE/LOADING/READY/LISTENING/ERROR).
  // Раньше UI обновлялся только от onDownloadProgress/onListeningStateChanged —
  // переходы IDLE→LOADING→READY не перерисовывали статус в настройках
  // (isListening при этом не меняется), и статус «зависал».
  final StreamController<String> _onStateChanged = StreamController<String>.broadcast();

  Stream<void> get onWakeWord => _onWakeWord.stream;
  Stream<String> get onError => _onError.stream;
  Stream<bool> get onListeningStateChanged => _onListeningStateChanged.stream;
  Stream<String> get onPartialResult => _onPartialResult.stream;
  Stream<void> get onDownloadProgress => _onDownloadProgress.stream;
  Stream<String> get onStateChanged => _onStateChanged.stream; // v1.16.2

  /// Обработка коллбеков из Android-сервиса
  Future<dynamic> _handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'onStateChanged':
        final args = call.arguments;
        if (args is Map) {
          final newState = (args['state'] as String?) ?? 'IDLE';
          final message = (args['message'] as String?) ?? '';
          _handleStateChanged(newState, message);
        }
        break;

      case 'onWakeWordDetected':
        debugPrint('🎯 [Dart] Wake word received from native!');
        _onWakeWord.add(null);
        break;

      case 'onPartialResult':
        final text = (call.arguments as String?) ?? '';
        _lastHeard = text;
        _onPartialResult.add(text);
        break;

      case 'onError':
        final error = (call.arguments as String?) ?? 'Неизвестная ошибка';
        _errorMessage = error;
        _onError.add(error);
        debugPrint('❌ [Dart] Vosk error: $error');
        break;

      case 'onDownloadProgress':
        final args = call.arguments;
        if (args is Map) {
          _downloadedMB = (args['downloadedMB'] as num?)?.toDouble() ?? 0;
          _totalMB = (args['totalMB'] as num?)?.toDouble() ?? 0;
          _onDownloadProgress.add(null);
        }
        break;

      case 'onMicReleased':
        debugPrint('✅ [Dart] Microphone released by Vosk');
        _onMicReleased?.call();
        break;
    }
  }

  void _handleStateChanged(String newState, String message) {
    debugPrint('🎤 [Dart] Vosk state: $newState — $message');

    // v1.16.2: уведомляем всех подписчиков о ЛЮБОЙ смене state
    _onStateChanged.add(newState);

    // Обновляем текст этапа загрузки
    if (newState == 'LOADING') {
      _loadingMessage = message;
      _isExtracting = message.contains('Распаковка') || message.contains('файл');
    }

    final wasListening = _isListening;

    _state = newState;

    switch (newState) {
      case 'IDLE':
        _isListening = false;
        _isInitialized = false;
        _isModelLoading = false;
        break;
      case 'LOADING':
        _isModelLoading = true;
        _isListening = false;
        _isInitialized = false;
        _errorMessage = null;
        break;
      case 'READY':
        _isModelLoading = false;
        _isInitialized = true;
        _isListening = false;
        _isExtracting = false;
        _errorMessage = null;
        _downloadedMB = 0;
        _totalMB = 0;
        // Если пользователь включил wake word пока модель грузилась — стартуем
        if (_pendingStartWhenReady) {
          _pendingStartWhenReady = false;
          debugPrint('🎤 [Dart] Model ready, auto-starting listening...');
          startListening();
        }
        break;
      case 'LISTENING':
        _isModelLoading = false;
        _isInitialized = true;
        _isListening = true;
        _isExtracting = false;
        _errorMessage = null;
        _downloadedMB = 0;
        _totalMB = 0;
        _errorRestarts = 0; // успешный старт сбрасывает счётчик повторов
        break;
      case 'ERROR':
        _isModelLoading = false;
        _errorMessage = message;
        _isListening = false;
        _pendingStartWhenReady = false;
        // Task 281: не умираем молча, если пользователь хочет слушать.
        _errorRestartTimer?.cancel();
        if (_wantsListening && _errorRestarts < 3) {
          _errorRestarts++;
          final delay = Duration(seconds: 2 * _errorRestarts);
          debugPrint('🎤 [Dart] Vosk ERROR — повтор через ${delay.inSeconds} с '
              '($_errorRestarts/3)');
          _errorRestartTimer = Timer(delay, () {
            if (_wantsListening && !_isListening) startListening();
          });
        }
        break;
    }

    if (wasListening != _isListening) {
      _onListeningStateChanged.add(_isListening);
    }
  }

  /// Установить callback для события освобождения микрофона.
  /// Вызывается после того как Vosk реально остановил AudioRecord.
  void setMicReleaseCallback(VoidCallback callback) {
    _onMicReleased = callback;
  }

  /// Снять callback освобождения микрофона.
  void clearMicReleaseCallback() {
    _onMicReleased = null;
  }

  /// Инициализация Vosk — проверяет/скачивает модель.
  ///
  /// v1.16.2: НЕ блокирует и НЕ ретраит ожиданием загрузки. Скачивание 46 МБ
  /// занимает минуты; старая логика с exponential backoff (2с/4с) дёргала
  /// нативный initialize() повторно, тот отменял downloadJob и начинал
  /// заново — модель не могла докачаться, а старт приложения терял ~7 с.
  /// Теперь: запустили скачивание → вернулись (false), статус приходит
  /// через стрим onStateChanged (UI в настройках обновляется живьём).
  /// Ретраи только для исключений канала (нативный слой ещё не готов).
  ///
  /// ⚠ Task 264, ревью п.12: мемоизация in-flight Future (переиспользуем
  /// InFlightFuture из gigaam_service). Раньше параллельные вызовы (старт
  /// приложения в home_screen + кнопка «Загрузить» в voice_status_bar,
  /// оба без await) успевали ДО установки _isModelLoading оба пройти
  /// проверки и оба дёргали нативный initialize() — скачивание модели
  /// перезапускалось. Теперь параллельные вызовы делят один Future;
  /// [maxRetries] берётся из первого вызова серии.
  Future<bool> initialize({int maxRetries = 3}) =>
      _initializeInFlight.run(() => _doInitialize(maxRetries));

  final InFlightFuture<bool> _initializeInFlight = InFlightFuture<bool>();

  Future<bool> _doInitialize(int maxRetries) async {
    if (_isInitialized) return true;

    for (int attempt = 0; attempt < maxRetries; attempt++) {
      try {
        debugPrint('🎤 [Dart] Initializing Vosk (attempt ${attempt + 1}/$maxRetries)...');

        final currentState = await _channel.invokeMethod<String?>('getState');
        if (currentState != null && (currentState == 'READY' || currentState == 'LISTENING')) {
          _handleStateChanged(currentState, '');
          return true;
        }

        // Уже качается (нативно или запущено ранее) — НЕ трогаем, ждём событий
        if (currentState == 'LOADING' || _isModelLoading) {
          _handleStateChanged('LOADING', _loadingMessage);
          return false;
        }

        await _channel.invokeMethod('initialize');

        // Скачивание пошло фоном; READY/ERROR придут через onStateChanged
        return false;
      } catch (e) {
        debugPrint('⚠️ [Dart] Vosk init attempt ${attempt + 1} failed: $e');
        if (attempt < maxRetries - 1) {
          final delaySeconds = 2 * (1 << attempt);
          debugPrint('⚠️ [Dart] Retrying in ${delaySeconds}s...');
          await Future.delayed(Duration(seconds: delaySeconds));
        }
      }
    }

    _errorMessage = 'Не удалось запустить загрузку модели. Попробуйте позже.';
    debugPrint('❌ [Dart] Vosk init failed after $maxRetries attempts');
    _onError.add(_errorMessage!);
    return false;
  }

  /// Начать прослушивание wake word.
  Future<void> startListening() async {
    // v1.20.1 (VV-019): синхронный guard ДО первого await — раньше два
    // параллельных startListening() проходили все проверки до
    // await initialize(), оба дёргали нативный startListening →
    // дубли сессий Vosk и конфликт за микрофон.
    if (_startInProgress) {
      debugPrint('🎤 [Dart] startListening уже выполняется, пропускаем');
      return;
    }
    _wantsListening = true; // Task 281: намерение «слушать» для автоповтора
    _startInProgress = true;
    try {
      if (!_isInitialized) {
        if (_isModelLoading) {
          // Модель грузится — запомним что надо стартануть когда будет готово
          _pendingStartWhenReady = true;
          debugPrint('🎤 [Dart] Model loading, will start listening when ready');
          return;
        }
        final initialized = await initialize();
        if (!initialized && _isModelLoading) {
          _pendingStartWhenReady = true;
          return;
        }
        if (!_isInitialized) return;
      }

      if (_isListening) {
        debugPrint('🎤 [Dart] Already listening');
        return;
      }

      try {
        debugPrint('🎤 [Dart] Starting Vosk listening...');
        await _channel.invokeMethod('startListening');
      } catch (e) {
        debugPrint('❌ [Dart] Start listening error: $e');
        _onError.add('Ошибка запуска: $e');
      }
    } finally {
      // v1.20.1 (VV-019): освобождаем guard на любом выходе, включая
      // ранние return и исключения.
      _startInProgress = false;
    }
  }

  /// Остановить прослушивание.
  /// Вызывает [_onMicReleased] callback после реального освобождения микрофона.
  Future<void> stopListening() async {
    _pendingStartWhenReady = false;
    // Task 281: явная остановка отменяет автоповторы после ERROR.
    _wantsListening = false;
    _errorRestarts = 0;
    _errorRestartTimer?.cancel();
    if (!_isListening) {
      // Если не слушали — всё равно вызываем callback (микрофон свободен)
      _onMicReleased?.call();
      return;
    }

    try {
      await _channel.invokeMethod('stopListening');
      debugPrint('🔇 [Dart] Vosk listening stopped, mic release callback will be called from native');
      // Callback onMicReleased будет вызван из нативного слоя через MethodChannel
      // Событие 'onMicReleased' обрабатывается в _handleMethodCall
    } catch (e) {
      debugPrint('❌ [Dart] Stop error: $e');
      // Даже при ошибке вызываем callback чтобы не заблокировать STT
      _onMicReleased?.call();
    }
  }

  /// v1.26.0 (Task 260): удалить модель Vosk с диска (кнопка «Удалить
  /// модель» в настройках — ~44 МБ). Натив останавливает прослушивание и
  /// загрузку, чистит каталог модели и vosk-model.zip из cacheDir.
  Future<bool> deleteModel() async {
    try {
      await _channel.invokeMethod('deleteModel');
      _isModelLoading = false;
      _isInitialized = false;
      // Task 264, ревью п.13: пользователь удалил модель — «включить,
      // когда докачается» больше неактуально. Раньше флаг переживал
      // удаление: повторная загрузка модели доводила до READY, и
      // микрофон включался сам, без ведома пользователя.
      _pendingStartWhenReady = false;
      _handleStateChanged('IDLE', '');
      return true;
    } catch (e) {
      debugPrint('⚠️ [Dart] WakeWord deleteModel failed: $e');
      return false;
    }
  }

  /// Останавливает прослушивание, но НЕ закрывает StreamController'ы,
  /// т.к. это синглтон — закрытые стримы больше нельзя использовать.
  /// Нативный VoskService живёт пока жива Activity.
  ///
  /// v1.20.1 (VV-037): раньше stopListening() уходил fire-and-forget, а
  /// clearMicReleaseCallback() снимал callback СРАЗУ — нативный onMicReleased
  /// после реального освобождения микрофона уже никого не будил, и
  /// ожидающий рестарт STT не выполнялся (микрофон оставался в
  /// неопределённом состоянии). Теперь дожидаемся остановки best-effort
  /// (с разумным таймаутом) и только потом снимаем callback. Сигнатура
  /// осталась синхронной: вызывающие (home_screen.dispose) её не await-ят.
  void dispose() {
    final callbackAtDispose = _onMicReleased;
    unawaited(_disposeImpl(callbackAtDispose));
  }

  Future<void> _disposeImpl(VoidCallback? callbackAtDispose) async {
    try {
      await stopListening().timeout(const Duration(seconds: 2));
    } catch (e) {
      debugPrint('⚠️ [Dart] Vosk dispose: stop не завершился за 2 с: $e');
    }
    // Снимаем только если за время остановки никто не успел поставить
    // НОВЫЙ callback (пересозданный экран) — иначе погасим чужое ожидание.
    if (identical(_onMicReleased, callbackAtDispose)) {
      _onMicReleased = null;
    }
  }
}

/// Информация о wake word для UI
class WakeWordInfo {
  static const String wakeWordName = 'ВетВойс';

  static const String instructions = '''
Wake Word работает через Vosk — офлайн распознавание речи.

Скажите "ВетВойс" для активации голосового ввода.
Например: "ВетВойс, собака 15 кг амоксициллин"

Работает БЕЗ интернета.

Первый запуск: скачивается модель (~44 МБ).
Далее — модель кешируется и обновляется раз в неделю.

Советы:
- Говорите чётко: "ВЕТ-ВОЙС"
- Можно сказать "вет помощь" или просто "ветеринар"
- Работает даже без связи!
''';
}
