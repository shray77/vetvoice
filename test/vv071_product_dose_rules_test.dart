import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vetvoice_ai/models/drug_registry.dart';
import 'package:vetvoice_ai/providers/vet_provider.dart';

/// VV-071: точечные правила по торговому названию.
/// Акваколистин (= «Аквагнида») на птице обязан показать дозу из инструкции
/// «0,5–1 мл на 1 л воды», а не 2600 мл из деления МЕ на мг/мл.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_mockAssets);

  test('VV-071: Акваколистин, Птица 6,6 кг — текст вместо 2600 мл', () async {
    final provider = VetProvider();
    await provider.initialize();

    final bird = provider.calcDatabase!.animals
        .firstWhere((a) => a.name == 'Птица');
    provider.selectAnimal(bird.id);
    provider.setWeight(6.6);

    final registry = jsonDecode(
      File('assets/data/drugs_registry.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final raw = (registry['drugs'] as List<dynamic>).firstWhere(
      (e) => (e as Map<String, dynamic>)['trade_name'] == 'Акваколистин',
    ) as Map<String, dynamic>;
    final drug = RegistryDrug.fromJson(raw);
    provider.selectRegistryDrug(drug);

    expect(provider.result.isFixedDose, isTrue,
        reason: 'доза на среду (мл/л воды) не является объёмом на вес');
    expect(provider.result.fixedDoseText, contains('0,5–1 мл'),
        reason: 'показываем дословную формулировку инструкции');
    expect(provider.result.volume, 0,
        reason: 'не должно быть 2600 мл');
  });

  test('VV-071: МЕ-доза в dose_iu_kg не идёт через мг/мл', () async {
    final provider = VetProvider();
    await provider.initialize();
    final db = provider.dosageDatabase;
    expect(db, isNotNull);
    final penn = db!.findByInn('бензилпенициллин');
    expect(penn, isNotNull);
    final dog = penn!.dogs;
    expect(dog, isNotNull);
    expect(dog!.doseMgKg, 0, reason: 'МЕ вынесено из мг-поля');
    expect(dog.doseIuKg, greaterThan(0));
    expect(dog.doseType, 'МЕ/кг');
  });
}

Future<void> _mockAssets() async {
  TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (ByteData? message) async {
    if (message == null) return null;
    final key = utf8.decode(message.buffer.asUint8List());
    final rel = key.startsWith('/') ? key.substring(1) : key;
    final f = File(rel.startsWith('assets/') ? rel : 'assets/$rel');
    if (f.existsSync()) {
      return ByteData.view(f.readAsBytesSync().buffer);
    }
    return null;
  });
}
