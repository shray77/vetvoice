import 'package:flutter/services.dart';

/// Task 285: системные действия (поделиться текстом, напоминание в
/// календарь) через свой MethodChannel — без сторонних плагинов.
class SystemShare {
  const SystemShare._();

  static const MethodChannel _channel =
      MethodChannel('com.vetvoice.vetvoice/share');

  /// Открыть системный share sheet с текстом памятки.
  /// Возвращает false, если канал недоступен (тесты/десктоп).
  static Future<bool> shareText(String text) async {
    try {
      return await _channel.invokeMethod<bool>('shareText', {'text': text}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Открыть диалог добавления события в календарь на [date].
  static Future<bool> addCalendarEvent({
    required String title,
    required String description,
    required DateTime date,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('addCalendarEvent', {
        'title': title,
        'description': description,
        'startMillis': date.millisecondsSinceEpoch,
      }) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
