import 'package:flutter/foundation.dart';

/// Мобильная платформа: только там есть нативный слой Vosk wake word
/// (MethodChannel в MainActivity) и имеет смысл hands-free UI.
/// На Windows/Linux/macOS приложение работает как companion: голосовой
/// ввод через speech_to_text (где поддерживается), остальное — руками.
bool get isMobilePlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Десктоп (ПК-версия): отдельный простой софт с вкладками
/// «Передача / Калькулятор / Заметки» (Task 291).
bool get isDesktopPlatform => !isMobilePlatform;
