// FileExchange (Task 295) — сохранить/загрузить текстовый файл переноса.
//
// Android: системный выбор файла (SAF) через свой MethodChannel в
// MainActivity — без сторонних плагинов и разрешений на хранилище.
// Windows/десктоп: обычная запись в «Документы\VetVoice» и чтение по пути.
// Это запасной путь, когда телефон и ПК не в одной сети: перенос через
// USB-кабель (файл туда-обратно), данные те же, что у JSON-обмена.
import 'dart:io';

import 'package:flutter/services.dart';

class FileExchange {
  const FileExchange._();

  static const MethodChannel _channel =
      MethodChannel('com.vetvoice.vetvoice/files');

  static bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  /// Сохранить текст в файл. Возвращает путь/URI или null при отмене.
  static Future<String?> saveText({
    required String content,
    required String suggestedName,
    String mime = 'text/plain',
  }) async {
    if (_isMobile) {
      try {
        return await _channel.invokeMethod<String>('saveText', {
          'content': content,
          'name': suggestedName,
          'mime': mime,
        }).timeout(const Duration(minutes: 5));
      } catch (_) {
        return null;
      }
    }
    final dir = await _documentsDir();
    final file = File('${dir.path}${Platform.pathSeparator}$suggestedName');
    await file.writeAsString(content);
    return file.path;
  }

  /// Прочитать текст: на телефоне — выбрать файл, на десктопе — по [path].
  static Future<String?> loadText([String? path]) async {
    if (_isMobile) {
      try {
        return await _channel
            .invokeMethod<String>('openText')
            .timeout(const Duration(minutes: 5));
      } catch (_) {
        return null;
      }
    }
    final trimmed = path?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final file = File(trimmed);
    if (!await file.exists()) {
      throw FileSystemException('Файл не найден', trimmed);
    }
    return file.readAsString();
  }

  /// Папка для файлов на десктопе: Documents\VetVoice (или домашняя).
  static Future<Directory> _documentsDir() async {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        '';
    Directory base;
    if (home.isEmpty) {
      base = Directory.systemTemp;
    } else {
      final documents = Directory('$home${Platform.pathSeparator}Documents');
      base = await documents.exists() ? documents : Directory(home);
    }
    final dir = Directory('${base.path}${Platform.pathSeparator}VetVoice');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }
}
