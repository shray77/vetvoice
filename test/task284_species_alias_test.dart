import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/models/calc_drug.dart';
import 'package:vetvoice_ai/models/drug_registry.dart';

/// Task 284 (аудит базы): реестр пишет «Птицы», «Не указано», «Все виды»,
/// а база приложения знает «Птица». Без приведения препарат молча недоступен
/// для вида.
void main() {
  CalcDrug calc(List<String> animals) => CalcDrug.fromJson(<String, dynamic>{
        'id': 1,
        'name': 'Тест',
        'inn': 'тест',
        'form': 'раствор',
        'animals': animals,
        'contraindications': <String, dynamic>{},
      });

  group('CalcDrug: синонимы видов', () {
    test('«Птицы» из реестра находится для вида «Птица»', () {
      expect(calc(['Птицы']).isForAnimal('Птица'), isTrue);
    });

    test('«Не указано» отбрасывается', () {
      expect(calc(['Не указано']).animals, isEmpty);
    });

    test('вложенные списки и пустые строки разворачиваются', () {
      expect(calc([[''], 'Кошки']).animals, ['Кошки']);
    });

    test('«Пчелы» без ё совпадает с «Пчёлы»', () {
      expect(calc(['Пчелы']).isForAnimal('Пчёлы'), isTrue);
    });
  });

  group('RegistryDrug: «Все виды» и синонимы', () {
    RegistryDrug registry(List<String> animals) =>
        RegistryDrug.fromJson(<String, dynamic>{
          'id': 1,
          'trade_name': 'Тест',
          'animals': animals,
        });

    test('«Все виды» подходит любому животному', () {
      expect(registry(['Все виды']).isForAnimal('Кошки'), isTrue);
      expect(registry(['Все виды']).isForAnimal('Пчёлы'), isTrue);
    });

    test('«Птицы» нормализуется в «Птица»', () {
      expect(registry(['Птицы']).isForAnimal('Птица'), isTrue);
    });
  });
}
