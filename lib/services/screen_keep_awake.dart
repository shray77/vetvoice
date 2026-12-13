import 'package:flutter/services.dart';

/// Task 282: «активный экран» на время голосового ввода / wake word.
///
/// В нативном слое это FLAG_KEEP_SCREEN_ON (MainActivity), т.е. без
/// сторонних плагинов. Флаг снимается при уходе приложения в фон сам.
class ScreenKeepAwake {
  const ScreenKeepAwake._();

  static const MethodChannel _channel =
      MethodChannel('com.vetvoice.vetvoice/screen');
  static bool _on = false;

  /// Включить/выключить удержание экрана. Повторное то же значение — no-op.
  /// Ошибки канала (тесты без плагина) молча игнорируются.
  static Future<void> set(bool on) async {
    if (_on == on) return;
    _on = on;
    try {
      await _channel.invokeMethod<void>('setKeepScreenOn', on);
    } catch (_) {
      // нет плагина (тест) — ничего страшного
    }
  }
}
