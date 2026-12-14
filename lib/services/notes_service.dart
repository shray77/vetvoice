// NotesService — SOAP-заметки ветврача (S/O/A/P), только локально.
//
// 152-ФЗ: заметки могут содержать персональные данные владельца, поэтому
// никуда не отправляются по умолчанию; между устройствами переносятся
// вручную через экран «Передача» (тем же payload, что история/избранное).
//
// Хранение: SharedPreferences, JSON-список (как история и избранное).
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Одна SOAP-заметка приёма.
class SoapNote {
  final String id;
  final int createdAt;
  final int updatedAt;

  /// Свободная строка: вид/кличка/владелец — что удобно врачу.
  final String animal;

  /// S — субъективно: жалобы, анамнез.
  final String subjective;

  /// O — объективно: осмотр, вес, температура, анализы.
  final String objective;

  /// A — оценка: диагноз / рабочий список.
  final String assessment;

  /// P — план: назначения, контроль.
  final String plan;

  const SoapNote({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    this.animal = '',
    this.subjective = '',
    this.objective = '',
    this.assessment = '',
    this.plan = '',
  });

  bool get isEmpty =>
      animal.isEmpty &&
      subjective.isEmpty &&
      objective.isEmpty &&
      assessment.isEmpty &&
      plan.isEmpty;

  factory SoapNote.fromJson(Map<String, dynamic> json) => SoapNote(
        id: json['id'] as String? ?? '',
        createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
        updatedAt: (json['updated_at'] as num?)?.toInt() ?? 0,
        animal: json['animal'] as String? ?? '',
        subjective: json['subjective'] as String? ?? '',
        objective: json['objective'] as String? ?? '',
        assessment: json['assessment'] as String? ?? '',
        plan: json['plan'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'created_at': createdAt,
        'updated_at': updatedAt,
        'animal': animal,
        'subjective': subjective,
        'objective': objective,
        'assessment': assessment,
        'plan': plan,
      };

  String get formattedDate {
    final dt = DateTime.fromMillisecondsSinceEpoch(updatedAt);
    return '${dt.day.toString().padLeft(2, '0')}.'
        '${dt.month.toString().padLeft(2, '0')}.${dt.year} '
        '${dt.hour.toString().padLeft(2, '0')}:'
        '${dt.minute.toString().padLeft(2, '0')}';
  }
}

class NotesService extends ChangeNotifier {
  NotesService._internal();
  static final NotesService _instance = NotesService._internal();
  factory NotesService() => _instance;

  static const String _key = 'vetvoice_soap_notes';
  static const int _maxNotes = 200;

  List<SoapNote> _notes = [];
  Future<SharedPreferences>? _prefsFuture;
  Future<void>? _initFuture;
  bool _dirty = false;

  /// Заметки: свежие (по обновлению) — в начале.
  List<SoapNote> get notes => List.unmodifiable(_notes);

  Future<SharedPreferences> _getPrefs() {
    final cached = _prefsFuture;
    if (cached != null) return cached;
    final future = SharedPreferences.getInstance();
    return _prefsFuture = future.then(
      (prefs) => prefs,
      onError: (Object e) {
        _prefsFuture = null;
        throw e;
      },
    );
  }

  Future<void> init() {
    final inFlight = _initFuture;
    if (inFlight != null) return inFlight;
    final future = _init();
    _initFuture = future;
    return future;
  }

  Future<void> _init() async {
    try {
      _load(await _getPrefs());
    } catch (e) {
      _initFuture = null;
      rethrow;
    }
  }

  void _load(SharedPreferences prefs) {
    if (_dirty) return;
    final json = prefs.getString(_key);
    if (json == null) return;
    try {
      final list = jsonDecode(json) as List<dynamic>;
      _notes = list
          .map((e) => SoapNote.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('NotesService: load error: $e');
      _notes = [];
    }
    notifyListeners();
  }

  Future<void> _save() async {
    final prefs = await _getPrefs();
    await prefs.setString(
        _key, jsonEncode(_notes.map((n) => n.toJson()).toList()));
    _dirty = false;
  }

  /// Создать или обновить заметку (по id). Возвращает id.
  Future<String> save(SoapNote note) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = note.id.isEmpty ? '$now' : note.id;
    final updated = SoapNote(
      id: id,
      createdAt: note.createdAt == 0 ? now : note.createdAt,
      updatedAt: now,
      animal: note.animal,
      subjective: note.subjective,
      objective: note.objective,
      assessment: note.assessment,
      plan: note.plan,
    );
    final i = _notes.indexWhere((n) => n.id == id);
    if (i >= 0) {
      _notes[i] = updated;
    } else {
      _notes.insert(0, updated);
      if (_notes.length > _maxNotes) {
        _notes = _notes.sublist(0, _maxNotes);
      }
    }
    _notes.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _dirty = true;
    await _save();
    notifyListeners();
    return id;
  }

  Future<void> remove(String id) async {
    final before = _notes.length;
    _notes.removeWhere((n) => n.id == id);
    if (_notes.length == before) return;
    _dirty = true;
    await _save();
    notifyListeners();
  }

  /// Слить заметки из переноса: по id, свежая версия (updatedAt) побеждает.
  /// Возвращает число добавленных/обновлённых.
  Future<int> merge(List<SoapNote> incoming) async {
    var changed = 0;
    for (final n in incoming) {
      if (n.id.isEmpty) continue;
      final i = _notes.indexWhere((x) => x.id == n.id);
      if (i < 0) {
        _notes.add(n);
        changed++;
      } else if (n.updatedAt > _notes[i].updatedAt) {
        _notes[i] = n;
        changed++;
      }
    }
    if (changed == 0) return 0;
    _notes.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (_notes.length > _maxNotes) {
      _notes = _notes.sublist(0, _maxNotes);
    }
    _dirty = true;
    await _save();
    notifyListeners();
    return changed;
  }
}
