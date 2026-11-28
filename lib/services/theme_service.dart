// ThemeService — управление темой приложения (light/dark/system).
//
// Использует SharedPreferences для сохранения выбора.
// ChangeNotifier — UI пересобирается автоматически при смене темы.
//
// Использование в main.dart:
//   final themeService = ThemeService();
//   await themeService.init();
//   MaterialApp(
//     theme: AppTheme.lightTheme,
//     darkTheme: AppTheme.darkTheme,
//     themeMode: themeService.themeMode,
//   )
//
// В SettingsScreen:
//   ThemeService().setThemeMode(ThemeMode.dark);

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ThemeService extends ChangeNotifier {
  // v1.16: синглтон. Раньше main.dart и settings_screen.dart создавали
  // РАЗНЫЕ инстансы — переключение темы из настроек не доходило до
  // MaterialApp, а radio показывал не текущий режим.
  ThemeService._internal();
  static final ThemeService _instance = ThemeService._internal();
  factory ThemeService() => _instance;

  static const String _key = 'vetvoice_theme_mode';
  static const String _dbInfoKey = 'vetvoice_db_info';

  SharedPreferences? _prefs;
  // v1.16: дефолт light, а не system — тёмная тема недоведена (захардкоженные
  // светлые поверхности дают белый-на-сером); выбрать dark можно в настройках
  ThemeMode _themeMode = ThemeMode.light;
  String? _databaseInfo;

  ThemeMode get themeMode => _themeMode;
  String? get databaseInfo => _databaseInfo;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    final saved = _prefs?.getString(_key);
    switch (saved) {
      case 'light':
        _themeMode = ThemeMode.light;
        break;
      case 'dark':
        _themeMode = ThemeMode.dark;
        break;
      case 'system':
        // VV-043 (ревью 26.11.2026): «Системная» тема больше не молча
        // превращается в светлую после рестарта — main.dart слушает
        // платформенную яркость (didChangePlatformBrightness →
        // notifyPlatformBrightness → applyBrightness).
        _themeMode = ThemeMode.system;
        break;
      default:
        _themeMode = ThemeMode.light;
    }
    _databaseInfo = _prefs?.getString(_dbInfoKey);
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    // Task 264, ревью п.27: раньше notifyListeners стоял ПОСЛЕ await
    // персиста — исключение из setString улетало в вызывающего, а UI
    // (radio в настройках, тогл темы) не перестраивался. Теперь режим
    // меняется и нотифицируется сразу; сбой записи в prefs логируется
    // и не роняет смену темы (в памяти она всё равно уже применена).
    _themeMode = mode;
    notifyListeners();
    try {
      final value = mode.toString().split('.').last;
      await (_prefs ??= await SharedPreferences.getInstance())
          .setString(_key, value);
    } catch (e) {
      debugPrint('ThemeService: не удалось сохранить тему в prefs: $e');
    }
  }

  Future<void> setDatabaseInfo(String info) async {
    // Task 264, ревью п.27: тот же паттерн — вызывается unawaited из
    // vet_provider, брошенное исключение улетело бы в unhandled zone.
    _databaseInfo = info;
    notifyListeners();
    try {
      await (_prefs ??= await SharedPreferences.getInstance())
          .setString(_dbInfoKey, info);
    } catch (e) {
      debugPrint('ThemeService: не удалось сохранить инфо о базе: $e');
    }
  }

  /// v1.16.2: смена системной яркости при ThemeMode.system.
  /// VetVoiceAppState.didChangePlatformBrightness вызывает этот метод,
  /// чтобы AnimatedBuilder в main.dart перестроил MaterialApp и глобальный
  /// флаг AppTheme.applyBrightness перечитался.
  void notifyPlatformBrightness() {
    notifyListeners();
  }
}
