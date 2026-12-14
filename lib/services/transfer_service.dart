// TransferService — обмен данными между телефоном и ПК (Task 291).
//
// Формат: обычный JSON-текст с маркером приложения. Передаётся любым
// способом (буфер обмена, мессенджер, файл) — без аккаунтов, сервера и
// сетевых разрешений. Импорт только сливает данные, ничего не удаляет.
import 'dart:convert';

import 'history_service.dart';
import 'favorites_service.dart';
import 'notes_service.dart';

/// Итог импорта: сколько чего добавилось.
class TransferImportResult {
  final int history;
  final int favorites;
  final int notes;

  const TransferImportResult({
    required this.history,
    required this.favorites,
    required this.notes,
  });

  int get total => history + favorites + notes;

  @override
  String toString() =>
      'История: +$history · Избранное: +$favorites · Заметки: +$notes';
}

class TransferService {
  const TransferService._();

  static const String kind = 'vetvoice-transfer';
  static const int formatVersion = 1;

  /// Текущее содержимое этого устройства в виде JSON-строки.
  static String exportJson({bool pretty = true}) {
    final payload = <String, dynamic>{
      'app': 'vetvoice',
      'kind': kind,
      'version': formatVersion,
      'exported_at': DateTime.now().millisecondsSinceEpoch,
      'history': HistoryService().history.map((e) => e.toJson()).toList(),
      'favorites': FavoritesService().favorites,
      'notes': NotesService().notes.map((n) => n.toJson()).toList(),
    };
    return pretty
        ? const JsonEncoder.withIndent('  ').convert(payload)
        : jsonEncode(payload);
  }

  /// Разобрать и слить присланный JSON. Бросает [FormatException], если это
  /// не перенос ВетВойса; частично битые списки просто пропускает.
  static Future<TransferImportResult> importJson(String raw) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Пустой текст — нечего импортировать');
    }
    final dynamic decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      throw const FormatException('Это не JSON — проверьте, что скопировано целиком');
    }
    if (decoded is! Map<String, dynamic> || decoded['kind'] != kind) {
      throw const FormatException('Это данные не ВетВойса');
    }
    final version = (decoded['version'] as num?)?.toInt() ?? 0;
    if (version > formatVersion) {
      throw FormatException(
          'Данные новее ($version) — обновите приложение на этом устройстве');
    }

    final history = <HistoryEntry>[];
    for (final e in (decoded['history'] as List<dynamic>? ?? const [])) {
      if (e is Map<String, dynamic>) history.add(HistoryEntry.fromJson(e));
    }
    final favorites = <int>[];
    for (final e in (decoded['favorites'] as List<dynamic>? ?? const [])) {
      if (e is num) favorites.add(e.toInt());
    }
    final notes = <SoapNote>[];
    for (final e in (decoded['notes'] as List<dynamic>? ?? const [])) {
      if (e is Map<String, dynamic>) notes.add(SoapNote.fromJson(e));
    }

    final addedHistory = await HistoryService().mergeEntries(history);
    final addedFavorites = await FavoritesService().mergeIds(favorites);
    final addedNotes = await NotesService().merge(notes);
    return TransferImportResult(
      history: addedHistory,
      favorites: addedFavorites,
      notes: addedNotes,
    );
  }
}
