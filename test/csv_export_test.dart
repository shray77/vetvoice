// Task 294: экспорт истории расчётов в CSV (Excel-совместимый).
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vetvoice_ai/services/history_service.dart';
import 'package:vetvoice_ai/services/transfer_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('csvCell экранирует разделитель и кавычки', () {
    expect(TransferService.csvCell('просто'), 'просто');
    expect(TransferService.csvCell('а;б'), '"а;б"');
    expect(TransferService.csvCell('он сказал "гав"'), '"он сказал ""гав"""');
    expect(TransferService.csvCell('две\nстроки'), '"две\nстроки"');
  });

  test('exportHistoryCsv: BOM, заголовок и строка с экранированием', () async {
    SharedPreferences.setMockInitialValues({
      'vetvoice_history': '[{"timestamp": 1734000000000, "drug_id": 1, '
          '"drug_name": "Энрофлоксацин; 10%", "inn": "энрофлоксацин", '
          '"animal": "Собака", "weight_kg": 15.0, "dose_per_kg": 5.0, '
          '"volume_ml": 0.75, "unit": "мл", "method": "в/м", '
          '"frequency": "1 раз в день"}]',
    });
    await HistoryService().init();
    final csv = TransferService.exportHistoryCsv();
    expect(csv.startsWith('\uFEFF'), isTrue);
    final lines = csv.split('\n');
    expect(lines.first, contains('Препарат'));
    expect(lines[1], contains('"Энрофлоксацин; 10%"'));
    expect(lines[1], contains('Собака'));
    expect(lines[1], contains('15;5;0.75'));
  });
}
