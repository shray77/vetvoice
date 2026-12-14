import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/favorites_service.dart';
import '../services/history_service.dart';
import '../services/notes_service.dart';
import '../services/system_share.dart';
import '../services/transfer_service.dart';
import '../utils/app_theme.dart';
import '../utils/platform.dart';
import '../widgets/common/app_scaffold.dart';

/// Передача данных между телефоном и ПК (Task 291).
///
/// Никаких аккаунтов и сети: экспорт в JSON-текст (буфер/системное меню),
/// импорт вставкой текста. Импорт только сливает, ничего не удаляет.
class TransferScreen extends StatefulWidget {
  const TransferScreen({super.key});

  @override
  State<TransferScreen> createState() => _TransferScreenState();
}

class _TransferScreenState extends State<TransferScreen> {
  final TextEditingController _importController = TextEditingController();
  String? _status;
  bool _statusIsError = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Сервисы лениво подтягивают данные с диска (идемпотентно).
    unawaited(HistoryService().init());
    unawaited(FavoritesService().init());
    unawaited(NotesService().init());
  }

  @override
  void dispose() {
    _importController.dispose();
    super.dispose();
  }

  void _setStatus(String text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _status = text;
      _statusIsError = error;
    });
  }

  Future<void> _copy() async {
    final text = TransferService.exportJson();
    await Clipboard.setData(ClipboardData(text: text));
    _setStatus('Скопировано (${text.length} символов) — вставьте на другом устройстве');
  }

  Future<void> _share() async {
    final text = TransferService.exportJson(pretty: false);
    final ok = await SystemShare.shareText(text);
    if (!ok) {
      await _copy();
    } else {
      _setStatus('Открыто системное меню «Поделиться»');
    }
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) {
      _setStatus('В буфере обмена пусто', error: true);
      return;
    }
    setState(() => _importController.text = text);
  }

  Future<void> _import() async {
    setState(() => _busy = true);
    try {
      final r = await TransferService.importJson(_importController.text);
      _importController.clear();
      _setStatus(r.total == 0
          ? 'Новых данных нет — всё уже было на этом устройстве'
          : 'Импортировано: $r');
    } on FormatException catch (e) {
      _setStatus(e.message, error: true);
    } catch (e) {
      _setStatus('Ошибка импорта: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _stat(String label, int value) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$value',
              style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary)),
          Text(label,
              style:
                  TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
        ],
      ),
    );
  }

  Widget _card({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        boxShadow: AppTheme.softShadow,
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = Listenable.merge(
        [HistoryService(), FavoritesService(), NotesService()]);
    return AppScaffold(
      title: 'Передача',
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView(
            padding: AppScaffold.screenPadding,
            children: [
              ListenableBuilder(
                listenable: services,
                builder: (context, _) => _card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Это устройство',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.textPrimary)),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          _stat('история', HistoryService().history.length),
                          _stat('избранное',
                              FavoritesService().favorites.length),
                          _stat('заметки', NotesService().notes.length),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('Отправить на другое устройство',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary)),
              const SizedBox(height: 4),
              Text(
                'Скопируйте текст и перешлите любым способом (мессенджер, почта, буфер).',
                style: TextStyle(fontSize: 12, color: AppTheme.textTertiary),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _copy,
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Скопировать данные'),
                  ),
                  if (isMobilePlatform)
                    OutlinedButton.icon(
                      onPressed: _share,
                      icon: const Icon(Icons.share_outlined, size: 18),
                      label: const Text('Поделиться'),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Text('Получить с другого устройства',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary)),
              const SizedBox(height: 4),
              Text(
                'Вставьте текст, отправленный с телефона или ПК. Данные сольются с текущими.',
                style: TextStyle(fontSize: 12, color: AppTheme.textTertiary),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _importController,
                minLines: 4,
                maxLines: 10,
                style: const TextStyle(fontSize: 12),
                decoration: const InputDecoration(
                  hintText: '{"app": "vetvoice", ... }',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _paste,
                    icon: const Icon(Icons.content_paste, size: 18),
                    label: const Text('Вставить из буфера'),
                  ),
                  FilledButton.icon(
                    onPressed: _busy ? null : _import,
                    icon: const Icon(Icons.download, size: 18),
                    label: Text(_busy ? 'Импорт…' : 'Импортировать'),
                  ),
                ],
              ),
              if (_status != null) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: (_statusIsError
                            ? AppTheme.errorRed
                            : AppTheme.safeGreen)
                        .withOpacity(0.08),
                    borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                  ),
                  child: Text(
                    _status!,
                    style: TextStyle(
                      fontSize: 13,
                      color: _statusIsError
                          ? AppTheme.errorRed
                          : AppTheme.safeGreen,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 24),
              Text(
                'Данные не уходят в интернет: всё, что вы видите, хранится на устройстве. '
                'Импорт не удаляет и не перезаписывает ваши записи — только добавляет недостающее.',
                style: TextStyle(fontSize: 12, color: AppTheme.textTertiary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
