import 'package:flutter/services.dart';

/// Task 286: локальные напоминания (пуш на дату окончания каренции).
///
/// Нативно это AlarmManager + NotificationManager (MainActivity,
/// ReminderReceiver) — без сторонних плагинов.
class Reminders {
  const Reminders._();

  static const MethodChannel _channel =
      MethodChannel('com.vetvoice.vetvoice/reminders');

  /// Запросить разрешение на уведомления (Android 13+). На остальных — no-op.
  static Future<void> requestPermission() async {
    try {
      await _channel.invokeMethod<void>('requestPermission');
    } catch (_) {}
  }

  /// Поставить напоминание. [id] уникален на приложение, повтор с тем же
  /// id заменяет предыдущее.
  static Future<bool> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime at,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('scheduleReminder', {
        'id': id,
        'title': title,
        'body': body,
        'atMillis': at.millisecondsSinceEpoch,
      }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> cancel(int id) async {
    try {
      await _channel.invokeMethod<void>('cancelReminder', {'id': id});
    } catch (_) {}
  }
}
