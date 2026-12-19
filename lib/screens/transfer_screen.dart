import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/favorites_service.dart';
import '../services/file_exchange.dart';
import '../services/history_service.dart';
import '../services/lan_transfer_service.dart';
import '../services/notes_service.dart';
import '../services/system_share.dart';
import '../services/transfer_service.dart';
import '../utils/app_theme.dart';
import '../utils/platform.dart';
import '../widgets/common/app_scaffold.dart';

/// Передача данных между телефоном и ПК (Task 291/293/295).
///
/// Без аккаунтов и облака: JSON через буфер/системное меню, обмен по
/// локальному Wi-Fi (QR + токен) и файл через USB. Импорт только сливает
/// данные, ничего не удаляет.
class TransferScreen extends StatefulWidget {
  const TransferScreen({super.key});

  @override
  State<TransferScreen> createState() => _TransferScreenState();
}

class _TransferScreenState extends State<TransferScreen> {
  final TextEditingController _importController = TextEditingController();
  final TextEditingController _addressController = TextEditingController();
  final TextEditingController _filePathController = TextEditingController();
  String? _status;
  bool _statusIsError = false;
  bool _busy = false;

  // Task 293: обмен по локальному Wi-Fi.
  LanTransferServer? _lanServer;
  List<LanPeer> _peers = const [];
  bool _discovering = false;
  bool _lanBusy = false;
  String? _lanStatus;
  bool _lanStatusIsError = false;

  @override
  void initState() {
    super.initState();
    // Сервисы лениво подтягивают данные с диска (идемпотентно).
    unawaited(HistoryService().init());
    unawaited(FavoritesService().init());
    unawaited(NotesService().init());
    if (isMobilePlatform) {
      unawaited(_discover(silent: true));
    }
  }

  @override
  void dispose() {
    _importController.dispose();
    _addressController.dispose();
    _filePathController.dispose();
    final server = _lanServer;
    if (server != null) unawaited(server.stop());
    super.dispose();
  }

  void _setStatus(String text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _status = text;
      _statusIsError = error;
    });
  }

  void _setLanStatus(String text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _lanStatus = text;
      _lanStatusIsError = error;
    });
  }

  Future<void> _copy() async {
    final text = TransferService.exportJson();
    await Clipboard.setData(ClipboardData(text: text));
    _setStatus('Скопировано (${text.length} символов) — вставьте на другом устройстве');
  }

  /// Task 296: посмотреть, что именно уйдёт при экспорте.
  Future<void> _showPreview() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _ExportPreviewDialog(),
    );
  }

  /// Task 299: история расчётов в настоящий CSV-файл для Excel/1С/таблиц.
  /// Windows -- «Документы\VetVoice», Android -- системный диалог сохранения.
  /// Копию в буфер по-прежнему можно взять в «Просмотре» (вкладка CSV).
  Future<void> _saveCsvFile() async {
    final csv = TransferService.exportHistoryCsv();
    final rows = HistoryService().history.length;
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final name = 'vetvoice-history-${now.year}-${two(now.month)}-${two(now.day)}'
        '_${two(now.hour)}-${two(now.minute)}.csv';
    try {
      final path = await FileExchange.saveText(
        content: csv,
        suggestedName: name,
        mime: 'text/csv',
      );
      if (path == null) {
        _setStatus('Сохранение отменено');
      } else {
        _setStatus(rows == 0
            ? 'CSV с заголовком сохранён: $path'
            : 'CSV сохранён ($rows записей): $path');
      }
    } catch (e) {
      _setStatus('Не удалось сохранить CSV: $e', error: true);
    }
  }

  /// Task 295: сохранить перенос в файл (Android — SAF, ПК — Документы).
  Future<void> _saveJsonFile() async {
    try {
      final path = await FileExchange.saveText(
        content: TransferService.exportJson(),
        suggestedName: 'vetvoice-transfer.json',
        mime: 'application/json',
      );
      if (path == null) {
        _setStatus('Сохранение отменено');
      } else {
        _setStatus('Сохранено: $path');
      }
    } catch (e) {
      _setStatus('Не удалось сохранить файл: $e', error: true);
    }
  }

  /// Task 295: загрузить перенос из файла в поле импорта.
  Future<void> _loadFile() async {
    try {
      final text = await FileExchange.loadText(_filePathController.text);
      if (text == null) {
        _setStatus('Файл не выбран', error: true);
        return;
      }
      setState(() => _importController.text = text);
      _setStatus('Файл загружен в поле импорта — нажмите «Импортировать»');
    } catch (e) {
      _setStatus('Не удалось прочитать файл: $e', error: true);
    }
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

  // --- Task 293: обмен по локальному Wi-Fi ---

  Future<void> _startServer() async {
    setState(() => _lanBusy = true);
    try {
      final server = LanTransferServer();
      await server.start();
      if (!mounted) {
        await server.stop();
        return;
      }
      setState(() => _lanServer = server);
      _setLanStatus('Приём включён: ${server.address}');
    } catch (e) {
      _setLanStatus('Не удалось включить приём: $e', error: true);
    } finally {
      if (mounted) setState(() => _lanBusy = false);
    }
  }

  Future<void> _stopServer() async {
    final server = _lanServer;
    if (server == null) return;
    setState(() => _lanServer = null);
    await server.stop();
    _setLanStatus('Приём выключен');
  }

  Future<void> _discover({bool silent = false}) async {
    if (_discovering) return;
    setState(() => _discovering = true);
    try {
      final peers = await LanDiscovery.find();
      if (!mounted) return;
      setState(() {
        _peers = peers;
        if (peers.length == 1) _addressController.text = peers.first.address;
      });
      if (!silent) {
        _setLanStatus(peers.isEmpty
            ? 'ПК в сети не найден: включите приём на ПК и проверьте, что оба устройства в одной сети Wi-Fi'
            : 'Найдено: ${peers.map((p) => p.name).join(', ')}');
      }
    } catch (e) {
      if (!silent) _setLanStatus('Поиск не удался: $e', error: true);
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  Future<void> _sendToPc() async {
    setState(() => _lanBusy = true);
    try {
      final result = await LanTransferClient.sendTo(_addressController.text);
      _setLanStatus(result.total == 0
          ? 'На ПК уже есть все эти данные'
          : 'Отправлено на ПК: $result');
    } on FormatException catch (e) {
      _setLanStatus(e.message, error: true);
    } catch (e) {
      _setLanStatus('Не удалось связаться с ПК: $e', error: true);
    } finally {
      if (mounted) setState(() => _lanBusy = false);
    }
  }

  Future<void> _fetchFromPc() async {
    setState(() => _lanBusy = true);
    try {
      final result =
          await LanTransferClient.fetchFrom(_addressController.text);
      _setLanStatus(result.total == 0
          ? 'Новых данных с ПК нет'
          : 'Получено с ПК: $result');
    } on FormatException catch (e) {
      _setLanStatus(e.message, error: true);
    } catch (e) {
      _setLanStatus('Не удалось связаться с ПК: $e', error: true);
    } finally {
      if (mounted) setState(() => _lanBusy = false);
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

  Widget _sectionTitle(String text) {
    return Text(text,
        style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: AppTheme.textPrimary));
  }

  /// Статус Wi-Fi-операций прямо в карточке обмена.
  List<Widget> _lanStatusWidgets() {
    final text = _lanStatus;
    if (text == null) return const [];
    return [
      const SizedBox(height: 10),
      Text(
        text,
        style: TextStyle(
          fontSize: 12,
          color: _lanStatusIsError ? AppTheme.errorRed : AppTheme.safeGreen,
        ),
      ),
    ];
  }

  /// ПК: поднять приём и показать адрес с QR.
  Widget _wifiServerCard() {
    final address = _lanServer?.address;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle('Обмен по Wi-Fi'),
          const SizedBox(height: 4),
          Text(
            address == null
                ? 'Включите приём — телефон подключится к этому ПК по локальной сети. Без интернета и аккаунтов.'
                : 'Отсканируйте QR телефоном (откроется страница обмена) или введите этот адрес в приложении ВетВойс на телефоне.',
            style: TextStyle(fontSize: 12, color: AppTheme.textTertiary),
          ),
          const SizedBox(height: 10),
          if (address == null)
            FilledButton.icon(
              onPressed: _lanBusy ? null : _startServer,
              icon: const Icon(Icons.wifi_tethering, size: 18),
              label: Text(_lanBusy ? 'Включаю…' : 'Включить приём'),
            )
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppTheme.white,
                    borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                  ),
                  child: QrImageView(
                    data: address,
                    size: 132,
                    backgroundColor: AppTheme.white,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText(address,
                          style: const TextStyle(
                              fontSize: 12, fontFamily: 'monospace')),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _lanBusy ? null : _stopServer,
                        icon: const Icon(Icons.stop_circle_outlined, size: 18),
                        label: const Text('Выключить приём'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ..._lanStatusWidgets(),
        ],
      ),
    );
  }

  /// Телефон: найти ПК и обменяться данными.
  Widget _wifiClientCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle('Обмен по Wi-Fi'),
          const SizedBox(height: 4),
          Text(
            'ПК и телефон должны быть в одной сети Wi-Fi. На ПК откройте «Передача» и включите приём.',
            style: TextStyle(fontSize: 12, color: AppTheme.textTertiary),
          ),
          if (_peers.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final peer in _peers)
                  ActionChip(
                    avatar: const Icon(Icons.computer, size: 16),
                    label: Text(peer.name),
                    onPressed: () =>
                        setState(() => _addressController.text = peer.address),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          TextField(
            controller: _addressController,
            style: const TextStyle(fontSize: 12),
            decoration: const InputDecoration(
              labelText: 'Адрес ПК',
              hintText: 'http://192.168.1.5:8787/?t=…',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              TextButton.icon(
                onPressed: _discovering ? null : _discover,
                icon: const Icon(Icons.search, size: 18),
                label: Text(_discovering ? 'Ищу…' : 'Найти ПК в сети'),
              ),
              FilledButton.icon(
                onPressed: _lanBusy ? null : _sendToPc,
                icon: const Icon(Icons.upload, size: 18),
                label: const Text('Отправить на ПК'),
              ),
              OutlinedButton.icon(
                onPressed: _lanBusy ? null : _fetchFromPc,
                icon: const Icon(Icons.download, size: 18),
                label: const Text('Забрать с ПК'),
              ),
            ],
          ),
          ..._lanStatusWidgets(),
        ],
      ),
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
              if (isDesktopPlatform) _wifiServerCard() else _wifiClientCard(),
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
                  OutlinedButton.icon(
                    onPressed: _saveCsvFile,
                    icon: const Icon(Icons.table_chart_outlined, size: 18),
                    label: const Text('CSV в файл'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _showPreview,
                    icon: const Icon(Icons.visibility_outlined, size: 18),
                    label: const Text('Просмотр'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _saveJsonFile,
                    icon: const Icon(Icons.save_alt, size: 18),
                    label: const Text('JSON в файл'),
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
              if (isDesktopPlatform) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _filePathController,
                  style: const TextStyle(fontSize: 12),
                  decoration: const InputDecoration(
                    labelText: 'Путь к файлу',
                    hintText:
                        r'C:\Users\...\Documents\VetVoice\vetvoice-transfer.json',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _loadFile,
                icon: const Icon(Icons.folder_open, size: 18),
                label: Text(
                    isDesktopPlatform ? 'Загрузить из файла' : 'Выбрать файл'),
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

/// Просмотр экспорта перед отправкой (Task 296): что именно уйдёт --
/// JSON-перенос или CSV-история, с копированием видимой вкладки.
class _ExportPreviewDialog extends StatefulWidget {
  const _ExportPreviewDialog();

  @override
  State<_ExportPreviewDialog> createState() => _ExportPreviewDialogState();
}

class _ExportPreviewDialogState extends State<_ExportPreviewDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  late final String _json = TransferService.exportJson();
  late final String _csv = TransferService.exportHistoryCsv();

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  String get _current => _tabs.index == 0 ? _json : _csv;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _current));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Скопировано'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Widget _textPane(String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.backgroundGray,
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
      ),
      child: SingleChildScrollView(
        child: SelectableText(
          text,
          style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.visibility_outlined, size: 20),
          const SizedBox(width: 8),
          const Expanded(child: Text('Что экспортируется')),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      content: SizedBox(
        width: 640,
        height: 460,
        child: Column(
          children: [
            TabBar(
              controller: _tabs,
              tabs: const [
                Tab(text: 'JSON (перенос)'),
                Tab(text: 'CSV (история)'),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  _textPane(_json),
                  _textPane(_csv),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: _copy,
          icon: const Icon(Icons.copy, size: 18),
          label: const Text('Копировать'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
