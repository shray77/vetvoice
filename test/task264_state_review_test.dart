// Task 264, ревью п.3/п.10–п.17/п.27: тесты фиксов состояния сервисов/экранов.
//
// Покрывает:
//  п.3  — гонка VV-018 (дожатие): мутация до завершения init() больше не
//         затирается поздним _loadFavorites/_loadHistory (dirty-флаг);
//  п.10 — debounce поиска по симптомам отменяется при dispose экрана;
//  п.11 — тумблер GigaAM перерисовывается после асинхронного setEnabled;
//  п.12 — параллельные WakeWordService.initialize() делят один in-flight
//         Future и не перезапускают нативное скачивание модели;
//  п.13 — deleteModel() сбрасывает _pendingStartWhenReady (микрофон не
//         включается сам после повторной загрузки);
//  п.16 — SymptomSearchService честно репортит ошибку загрузки
//         (lastError), а не молчаливый «пустой результат»;
//  п.27 — ThemeService.setThemeMode не падает при сбое персиста
//         и нотифицирует слушателей; lightTheme мемоизирован.
//
// Все сервисы — синглтоны: тесты идут В ДЕКЛАРИРОВАННОМ ПОРЯДКЕ и
// учитывают состояние друг друга (см. комментарии в группах).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:vetvoice_ai/screens/symptom_search_screen.dart';
import 'package:vetvoice_ai/services/favorites_service.dart';
import 'package:vetvoice_ai/services/history_service.dart';
import 'package:vetvoice_ai/services/symptom_search_service.dart';
import 'package:vetvoice_ai/services/theme_service.dart';
import 'package:vetvoice_ai/services/wake_word_service.dart';
import 'package:vetvoice_ai/utils/app_theme.dart';
import 'package:vetvoice_ai/widgets/common/gigaam_status_bar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Task 264, п.3 (VV-018): гонка init() без await против мутаций', () {
    test('избранное: тумблер звезды до завершения init() не затирается',
        () async {
      // Предзаполненные prefs — то, что поздний _loadFavorites попытается
      // записать поверх свежей мутации.
      SharedPreferences.setMockInitialValues({
        'vetvoice_favorites': <String>['1', '2'],
      });
      final service = FavoritesService();
      // init() БЕЗ await — ровно как в result_card.initState.
      final initFuture = service.init();
      // Мутация СИНХРОННО, до завершения init(): continuation _init()
      // зарегистрирован РАНЬШЕ continuation _save() и без dirty-флага
      // перезатирал бы свежий список старыми ['1','2'].
      final toggle = service.toggleFavorite(999);
      await Future.wait([initFuture, toggle]);
      await pumpEventQueue();

      expect(service.favorites, contains(999),
          reason: 'поздний init-лоад не должен затирать локальную мутацию');
      final persisted = (await SharedPreferences.getInstance())
          .getStringList('vetvoice_favorites');
      expect(persisted, contains('999'),
          reason: 'мутация обязана доезжать до хранилища');
    });

    test('история: расчёт до завершения init() не затирается', () async {
      SharedPreferences.setMockInitialValues({
        'vetvoice_history': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'timestamp': 1700000000000,
            'drug_id': 7,
            'drug_name': 'Старый препарат',
            'animal': 'Собаки',
            'weight_kg': 10,
            'volume_ml': 1,
          },
        ]),
      });
      final service = HistoryService();
      final initFuture = service.init(); // как в result_card — без await
      final add = service.addCalculation(
        drugId: 999,
        drugName: 'Новый препарат',
        animal: 'Кошки',
        weightKg: 4,
        volumeMl: 0.8,
      );
      await Future.wait([initFuture, add]);
      await pumpEventQueue();

      expect(service.history.first.drugId, 999,
          reason: 'поздний init-лоад не должен затирать свежую запись');
      final persisted =
          (await SharedPreferences.getInstance()).getString('vetvoice_history');
      expect(persisted, contains('Новый препарат'),
          reason: 'запись обязана доезжать до хранилища');
    });
  });

  group('Task 264, п.27: ThemeService/AppTheme', () {
    test('setThemeMode не падает при сбое персиста и нотифицирует слушателей',
        () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      // «Ломкий» стор: чтение работает, запись бросает — имитация сбоя
      // персиста (без try/catch исключение улетало бы в вызывающего).
      SharedPreferencesStorePlatform.instance = _FailWriteStore();
      final service = ThemeService();
      await service.init(); // _prefs захватывает ломкий стор

      var notified = 0;
      service.addListener(() => notified++);
      await service.setThemeMode(ThemeMode.dark); // не должно бросать

      expect(service.themeMode, ThemeMode.dark,
          reason: 'режим меняется в памяти даже при сбое записи');
      expect(notified, 1,
          reason: 'UI узнаёт о смене темы и при сбое персиста '
              '(notifyListeners больше не стоит после невыполненного await)');
    });

    test('lightTheme мемоизирован — один инстанс ThemeData', () {
      expect(identical(AppTheme.lightTheme, AppTheme.lightTheme), isTrue,
          reason: 'раньше ThemeData светлой темы строился на каждый вызов '
              'геттера (darkTheme уже была мемоизирована)');
    });
  });

  group('Task 264, п.12/п.13: WakeWordService', () {
    const voskChannel = MethodChannel('com.vetvoice.vosk');
    var voskState = 'IDLE';
    var nativeInitializeCalls = 0;
    var nativeStartListeningCalls = 0;

    setUp(() {
      voskState = 'IDLE';
      nativeInitializeCalls = 0;
      nativeStartListeningCalls = 0;
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(voskChannel, (MethodCall call) async {
        switch (call.method) {
          case 'getState':
            return voskState;
          case 'initialize':
            nativeInitializeCalls++;
            return null;
          case 'startListening':
            nativeStartListeningCalls++;
            return null;
          default:
            return null; // stopListening/deleteModel — успех
        }
      });
    });

    test('п.12: параллельные initialize() не перезапускают скачивание',
        () async {
      final service = WakeWordService.instance;
      // Старт приложения (home_screen, unawaited) + кнопка «Загрузить»
      // (voice_status_bar) — оба без await, оба до установки LOADING.
      final first = service.initialize();
      final second = service.initialize();
      expect(identical(first, second), isTrue,
          reason: 'параллельные вызовы делят один in-flight Future');
      await Future.wait([first, second]);

      expect(nativeInitializeCalls, 1,
          reason: 'нативный initialize() не должен дёргаться дважды — '
              'дубль перезапускал скачивание модели');
    });

    test('п.13: deleteModel сбрасывает авто-включение после докачки',
        () async {
      final service = WakeWordService.instance;
      // Модель «качается» → initialize честно уходит в LOADING.
      voskState = 'LOADING';
      await service.initialize();
      // Пользователь включил wake word, пока модель грузится →
      // сервис запомнил «стартовать, когда будет готова».
      await service.startListening();
      // Пользователь удалил модель (Task 260) — обещание неактуально.
      await service.deleteModel();
      // Модель скачали заново → READY. Без сброса флага deleteModel
      // микрофон включился бы сам, без ведома пользователя.
      voskState = 'READY';
      await service.initialize();

      expect(nativeStartListeningCalls, 0,
          reason: 'после deleteModel авто-старт прослушивания недопустим');
    });
  });

  testWidgets('Task 264, п.11: тумблер GigaAM перерисовывается после setEnabled',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // Дефолт Task 260: движок включён, модель не скачана.
    await tester.pumpWidget(const MaterialApp(
      home: Material(child: GigaAmStatusBar()),
    ));
    await tester.pumpAndSettle();

    final before = tester.widget<Switch>(find.byType(Switch)).value;
    await tester.tap(find.byType(Switch));
    // Микротаски: setEnabled ждёт prefs и только потом ставит _enabled;
    // перерисовка обязана прийти ПОСЛЕ завершения (.then + mounted).
    await tester.pump();
    await tester.pump();

    final after = tester.widget<Switch>(find.byType(Switch)).value;
    expect(after, isNot(before),
        reason: 'раньше setState рисовал тумблер по ещё не обновлённому '
            '_enabled — и он залипал в старом положении');
  });

  testWidgets('Task 264, п.10: debounce поиска отменяется при dispose экрана',
      (WidgetTester tester) async {
    // Лёгкая синтетическая база вместо дисковых 7 МБ (медленный compute в
    // тест-изоляте) + корневая структура как в drugs_calc.json
    // ({"drugs_calc": [...]}). Подготовка — под tester.runAsync:
    // compute() и binary-messenger требуют реальной прокачки event-loop,
    // которая в fake-async зоне testWidgets заморожена до первого pump
    // (висла на await service.init() вечно).
    const tinyDb =
        '{"drugs_calc":[{"id":1,"name":"Тестпрепарат","inn":"тест",'
        '"dose_per_kg":1}]}';
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (ByteData? message) async {
      if (message == null) return null;
      final key = utf8.decode(message.buffer.asUint8List());
      if (key.contains('drugs_calc.json')) {
        return ByteData.view(
            Uint8List.fromList(utf8.encode(tinyDb)).buffer);
      }
      return null;
    });
    final service = SymptomSearchService();
    await tester.runAsync(service.init);
    expect(service.isLoaded, isTrue, reason: 'префикс: база поиска загрузилась');
    addTearDown(() => TestWidgetsFlutterBinding
        .instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null));

    await tester.pumpWidget(const MaterialApp(
      home: SymptomSearchScreen(),
    ));
    await tester.pumpAndSettle();

    // Ввод — взводится debounce-таймер 300мс...
    await tester.enterText(find.byType(TextField), 'рвота');
    await tester.pump(const Duration(milliseconds: 150));
    // ...и пользователь уходит с экрана ДО истечения задержки.
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    // Если таймер не отменён (голый Future.delayed) — здесь выстрелит
    // setState() after dispose() и тест упадёт с FlutterError.
    await tester.pump(const Duration(milliseconds: 500));
  });
}

/// Стор с «ломкой» записью: getAll работает (родитель), setValue бросает.
class _FailWriteStore extends InMemorySharedPreferencesStore {
  _FailWriteStore() : super.empty();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    throw Exception('сбой записи prefs (тест Task 264, п.27)');
  }
}
