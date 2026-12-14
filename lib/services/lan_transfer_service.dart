// LanTransferService (Task 293) — обмен телефон↔ПК по локальному Wi-Fi.
//
// ПК поднимает HTTP-сервер и отвечает на UDP-запрос «кто здесь?» из сети;
// телефон находит его автоматически (или по адресу из QR/буфера),
// отправляет свои данные (POST /import) или забирает данные ПК
// (GET /export). Всё остаётся в локальной сети: без аккаунтов, облака и
// интернета. Доступ к данным закрыт одноразовым токеном, который ПК
// печатает в адресе и QR-коде; /ping открыт для проверки связи.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'transfer_service.dart';

/// ПК, найденный в локальной сети.
class LanPeer {
  final String name;
  final String address;
  const LanPeer({required this.name, required this.address});
}

/// HTTP-сервер на ПК: отдаёт свои данные и принимает чужие.
class LanTransferServer {
  static const int defaultPort = 8787;

  HttpServer? _http;
  RawDatagramSocket? _discovery;
  String? _address;
  String _token = '';

  bool get running => _http != null;
  String? get address => _address;
  String get deviceName => Platform.localHostname;

  /// Поднять сервер. Возвращает адрес вида
  /// `http://192.168.1.5:8787/?t=токен` для телефона/QR.
  Future<String> start({
    InternetAddress? bindAddress,
    int port = defaultPort,
    bool discovery = true,
  }) async {
    if (_address != null) return _address!;
    _token = _randomToken();
    HttpServer http;
    final address = bindAddress ?? InternetAddress.anyIPv4;
    try {
      http = await HttpServer.bind(address, port);
    } on SocketException {
      // Порт занят (второй экземпляр приложения) — берём свободный.
      http = await HttpServer.bind(address, 0);
    }
    _http = http;
    final ip = bindAddress == null
        ? (await _lanIp() ?? '127.0.0.1')
        : bindAddress.address;
    _address = 'http://$ip:${http.port}/?t=$_token';
    http.listen(_handle, onError: (Object _) {});
    if (discovery && bindAddress == null) {
      unawaited(_startDiscovery());
    }
    return _address!;
  }

  Future<void> stop() async {
    _discovery?.close();
    _discovery = null;
    final http = _http;
    _http = null;
    _address = null;
    await http?.close(force: true);
  }

  /// Отвечаем на UDP-запрос телефона: «я ВетВойс на ПК, вот мой адрес».
  Future<void> _startDiscovery() async {
    try {
      final udp = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        LanDiscovery.discoverPort,
        reuseAddress: true,
      );
      _discovery = udp;
      udp.listen((event) {
        if (event != RawSocketEvent.read) return;
        final datagram = udp.receive();
        if (datagram == null) return;
        final message = utf8.decode(datagram.data, allowMalformed: true);
        if (message != LanDiscovery.whoTag) return;
        final reply =
            utf8.encode('${LanDiscovery.hereTag}|$deviceName|$_address');
        udp.send(reply, datagram.address, datagram.port);
      });
    } catch (_) {
      // Порт занят или сеть закрыта файрволом — останется ручной адрес.
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final path = request.uri.path;
      final authorized =
          _token.isNotEmpty && request.uri.queryParameters['t'] == _token;
      if (path == '/ping') {
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({
          'app': 'vetvoice',
          'kind': 'vetvoice-ping',
          'device': deviceName,
          'version': 1,
        }));
      } else if (path == '/') {
        response.headers.contentType = ContentType.html;
        if (authorized) {
          response.write(_htmlPage());
        } else {
          response.statusCode = HttpStatus.forbidden;
          response.write(_deniedPage);
        }
      } else if (path == '/export') {
        if (!authorized) {
          response.statusCode = HttpStatus.forbidden;
        } else {
          response.headers.contentType = ContentType.json;
          response.write(TransferService.exportJson(pretty: false));
        }
      } else if (path == '/import') {
        if (request.method != 'POST') {
          response.statusCode = HttpStatus.methodNotAllowed;
        } else if (!authorized) {
          response.statusCode = HttpStatus.forbidden;
        } else {
          await _import(request, response);
        }
      } else {
        response.statusCode = HttpStatus.notFound;
      }
    } catch (e) {
      try {
        response.statusCode = HttpStatus.internalServerError;
        response.write('$e');
      } catch (_) {}
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> _import(HttpRequest request, HttpResponse response) async {
    response.headers.contentType = ContentType.json;
    final body = await utf8.decoder.bind(request).join();
    try {
      final result = await TransferService.importJson(body);
      response.write(jsonEncode({
        'ok': true,
        'history': result.history,
        'favorites': result.favorites,
        'notes': result.notes,
      }));
    } on FormatException catch (e) {
      response.statusCode = HttpStatus.badRequest;
      response.write(jsonEncode({'ok': false, 'error': e.message}));
    }
  }

  /// IPv4 машины для телефона: сначала домашние Wi-Fi/Ethernet подсети
  /// (192.168 → 10 → 172.16-31), потом любой не-loopback. Виртуальные
  /// адаптеры (Hyper-V, VPN) обычно живут в 172.x, поэтому они в конце.
  static Future<String?> _lanIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
        includeLinkLocal: false,
      );
      final candidates = <String>[];
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          candidates.add(address.address);
        }
      }
      int rank(String ip) {
        if (ip.startsWith('192.168.')) return 0;
        if (ip.startsWith('10.')) return 1;
        if (_isPrivate172(ip)) return 2;
        return 3;
      }

      candidates.sort((a, b) => rank(a).compareTo(rank(b)));
      return candidates.isEmpty ? null : candidates.first;
    } catch (_) {
      return null;
    }
  }

  static bool _isPrivate172(String ip) {
    if (!ip.startsWith('172.')) return false;
    final parts = ip.split('.');
    if (parts.length < 2) return false;
    final second = int.tryParse(parts[1]);
    return second != null && second >= 16 && second <= 31;
  }

  static String _randomToken() {
    final random = Random.secure();
    return List.generate(8, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  String _htmlPage() => _htmlTemplate.replaceAll('__TOKEN__', _token);

  static const String _deniedPage = '<!doctype html><meta charset="utf-8">'
      '<title>ВетВойс</title>'
      '<p>Ссылка недействительна. Откройте адрес, который показан '
      'в приложении на ПК.</p>';

  // Страница для телефона (открывается по QR обычной камерой): забрать
  // данные с ПК и отправить свои. Токен подставляется в __TOKEN__.
  static const String _htmlTemplate = r'''<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>ВетВойс — обмен с ПК</title>
<style>
  body { font-family: system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; margin: 0; background: #f6f7f5; color: #1d241f; }
  main { max-width: 640px; margin: 0 auto; padding: 20px 16px 40px; }
  h1 { font-size: 20px; margin: 0 0 4px; }
  .sub { margin: 0 0 16px; color: #5c665e; font-size: 13px; }
  section { background: #fff; border-radius: 12px; padding: 14px; margin: 12px 0; box-shadow: 0 1px 3px rgba(0,0,0,.08); }
  h2 { font-size: 15px; margin: 0 0 10px; }
  textarea { width: 100%; box-sizing: border-box; min-height: 120px; font: 12px/1.4 ui-monospace, Consolas, monospace; border: 1px solid #cfd6d0; border-radius: 8px; padding: 8px; }
  button { border: 0; border-radius: 8px; padding: 10px 14px; font-size: 14px; font-weight: 600; background: #2f7d4f; color: #fff; margin: 8px 8px 0 0; }
  button.secondary { background: #e8efe9; color: #23553a; }
  #status { font-size: 13px; margin-top: 8px; color: #2f7d4f; }
  #status.err { color: #b3261e; }
</style>
</head>
<body>
<main>
  <h1>ВетВойс</h1>
  <p class="sub">Обмен данными между телефоном и ПК по локальной сети. В интернет ничего не уходит.</p>
  <section>
    <h2>Данные с ПК</h2>
    <button id="pull">Показать данные ПК</button>
    <button class="secondary" id="copy">Скопировать</button>
    <textarea id="out" readonly placeholder="Нажмите «Показать данные ПК»"></textarea>
  </section>
  <section>
    <h2>Отправить данные на ПК</h2>
    <textarea id="inp" placeholder="Вставьте JSON из приложения ВетВойс на телефоне"></textarea>
    <button id="send">Отправить на ПК</button>
    <div id="status"></div>
  </section>
</main>
<script>
var T = '__TOKEN__';
function $(id) { return document.getElementById(id); }
function status(msg, err) { var s = $('status'); s.textContent = msg; s.className = err ? 'err' : ''; }
$('pull').onclick = function () {
  status('Забираю…');
  fetch('/export?t=' + T).then(function (r) {
    if (!r.ok) throw new Error('HTTP ' + r.status);
    return r.text();
  }).then(function (text) {
    $('out').value = text;
    status('Готово — скопируйте текст в приложение');
  }).catch(function (e) { status('Ошибка: ' + e.message, true); });
};
$('copy').onclick = function () {
  var text = $('out').value;
  if (!text) { status('Сначала покажите данные ПК', true); return; }
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(text).then(function () { status('Скопировано'); });
  } else {
    $('out').select();
    document.execCommand('copy');
    status('Скопировано');
  }
};
$('send').onclick = function () {
  var body = $('inp').value.trim();
  if (!body) { status('Вставьте JSON', true); return; }
  status('Отправляю…');
  fetch('/import?t=' + T, { method: 'POST', body: body }).then(function (r) {
    return r.json().then(function (j) {
      if (!r.ok || !j.ok) throw new Error(j.error || ('HTTP ' + r.status));
      $('inp').value = '';
      status('Принято: история +' + j.history + ', избранное +' + j.favorites + ', заметки +' + j.notes);
    });
  }).catch(function (e) { status('Ошибка: ' + e.message, true); });
};
</script>
</body>
</html>''';
}

/// Клиент: телефон (или ПК) ходит на сервер другого устройства.
class LanTransferClient {
  static Uri parseAddress(String raw) {
    var text = raw.trim();
    if (text.isEmpty) {
      throw const FormatException('Пустой адрес ПК');
    }
    if (!text.contains('://')) text = 'http://$text';
    Uri uri;
    try {
      uri = Uri.parse(text);
    } on FormatException {
      throw const FormatException('Не похоже на адрес ПК');
    }
    if (uri.host.isEmpty) {
      throw const FormatException('Не похоже на адрес ПК');
    }
    return uri.hasPort ? uri : uri.replace(port: LanTransferServer.defaultPort);
  }

  static Uri _endpoint(Uri base, String path) => base.replace(path: path);

  /// Имя удалённого устройства (проверка связи).
  static Future<String> ping(String raw) async {
    final body = await _request(_endpoint(parseAddress(raw), '/ping'));
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic> &&
        decoded['kind'] == 'vetvoice-ping') {
      return (decoded['device'] as String?) ?? 'ПК';
    }
    throw const FormatException('Ответ не от ВетВойса');
  }

  /// Отправить свои данные на ПК. Возвращает, сколько добавилось там.
  static Future<TransferImportResult> sendTo(String raw) async {
    final body = await _request(
      _endpoint(parseAddress(raw), '/import'),
      method: 'POST',
      body: TransferService.exportJson(pretty: false),
    );
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic> && decoded['ok'] == true) {
      return TransferImportResult(
        history: (decoded['history'] as num?)?.toInt() ?? 0,
        favorites: (decoded['favorites'] as num?)?.toInt() ?? 0,
        notes: (decoded['notes'] as num?)?.toInt() ?? 0,
      );
    }
    final error = decoded is Map<String, dynamic> ? decoded['error'] : null;
    throw FormatException(error is String ? error : 'ПК не принял данные');
  }

  /// Забрать данные с ПК и слить их с текущими.
  static Future<TransferImportResult> fetchFrom(String raw) async {
    final body = await _request(_endpoint(parseAddress(raw), '/export'));
    return TransferService.importJson(body);
  }

  static Future<String> _request(
    Uri uri, {
    String method = 'GET',
    String? body,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = method == 'POST'
          ? await client.postUrl(uri)
          : await client.getUrl(uri);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(body);
      }
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      if (response.statusCode == HttpStatus.forbidden) {
        throw const FormatException(
            'ПК отклонил адрес: скопируйте ссылку целиком (с ?t=…)');
      }
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('ПК ответил ${response.statusCode}', uri: uri);
      }
      return text;
    } finally {
      client.close(force: true);
    }
  }
}

/// Поиск ПК в локальной сети: телефон спрашивает, ПК отвечает адресом.
class LanDiscovery {
  static const int discoverPort = 47777;
  static const String whoTag = 'VETVOICE_WHO';
  static const String hereTag = 'VETVOICE_HERE';

  static Future<List<LanPeer>> find(
      {Duration timeout = const Duration(seconds: 2)}) async {
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final peers = <String, LanPeer>{};
    final done = Completer<void>();
    try {
      socket.broadcastEnabled = true;
      socket.send(utf8.encode(whoTag), InternetAddress('255.255.255.255'),
          discoverPort);
      final subscription = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final datagram = socket.receive();
        if (datagram == null) return;
        final message = utf8.decode(datagram.data, allowMalformed: true);
        final parts = message.split('|');
        if (parts.length < 3 || parts[0] != hereTag) return;
        final peer =
            LanPeer(name: parts[1], address: parts.sublist(2).join('|'));
        peers[peer.address] = peer;
      });
      final timer = Timer(timeout, () {
        if (!done.isCompleted) done.complete();
      });
      await done.future;
      timer.cancel();
      await subscription.cancel();
    } finally {
      socket.close();
    }
    return peers.values.toList();
  }
}
