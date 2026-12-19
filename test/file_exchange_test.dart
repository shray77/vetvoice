// Task 295: файловый обмен -- десктопная ветка (dart:io).
// Мобильная ветка идёт через SAF-MethodChannel и проверяется на устройстве.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/services/file_exchange.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('сохранить и прочитать файл на десктопе', () async {
    final name = 'vetvoice_test_${DateTime.now().millisecondsSinceEpoch}.json';
    final path = await FileExchange.saveText(
      content: '{"kind":"vetvoice-transfer"}',
      suggestedName: name,
    );
    expect(path, isNotNull);
    final text = await FileExchange.loadText(path);
    expect(text, '{"kind":"vetvoice-transfer"}');
    await File(path!).delete();
  });

  test('пустой путь -- null, несуществующий файл -- честная ошибка', () async {
    expect(await FileExchange.loadText(''), isNull);
    final missing = '${Directory.systemTemp.path}${Platform.pathSeparator}'
        'vv_missing_${DateTime.now().millisecondsSinceEpoch}.json';
    expect(FileExchange.loadText(missing),
        throwsA(isA<FileSystemException>()));
  });
}
