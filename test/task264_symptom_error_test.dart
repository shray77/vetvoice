// Task 264, ревью п.16: SymptomSearchService честно репортит ошибку
// загрузки (lastError), а не молчаливый «пустой результат».
//
// Тест живёт в ОТДЕЛЬНОМ файле осознанно: мок «asset-канал недоступен»
// навсегда оставляет failed-future в глобальном кеше rootBundle
// (CachingAssetBundle), и в общем прогоне «зараза» прилетала следующим
// тестам уже после их завершения («failed after completed»). Каждый
// тест-файл flutter test запускается в собственном изоляте — кеши
// не пересекаются.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:vetvoice_ai/services/symptom_search_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Task 264, п.16: SymptomSearchService честно репортит ошибку', () {
    test('пустой getRawJson → lastError, а не молчаливый «пустой результат»',
        () async {
      // Мок 'flutter/assets' отвечает «файла нет» для ВСЕГО —
      // getRawJson вернёт null, init обязан поднять флаг ошибки.
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (ByteData? message) async {
        return null;
      });
      final service = SymptomSearchService();
      await service.init(); // раньше — молчаливый return

      expect(service.isLoaded, isFalse);
      expect(service.lastError, isNotNull,
          reason: 'UI показывает «Не удалось загрузить базу поиска», '
              'а не «Ничего не найдено»');
      expect(service.search('рвота'), isEmpty,
          reason: 'поиск по незагруженной базе пуст — экран обязан '
              'рисовать ошибку, не пустой результат');
    });
  });
}
