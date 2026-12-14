// Task 293: обмен телефон↔ПК по локальному Wi-Fi.
// Проверяем HTTP-сервер на loopback: ping/export/import, токен и страницу.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vetvoice_ai/services/favorites_service.dart';
import 'package:vetvoice_ai/services/history_service.dart';
import 'package:vetvoice_ai/services/lan_transfer_service.dart';
import 'package:vetvoice_ai/services/notes_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LanTransferServer server;
  late Uri base;
  late HttpClient client;

  setUp(() async {
    // flutter_test по умолчанию подменяет HttpClient заглушкой (400 на всё):
    // для проверки настоящего HTTP-сервера на loopback возвращаем реальный.
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    await HistoryService().init();
    await FavoritesService().init();
    await NotesService().init();
    server = LanTransferServer();
    final address = await server.start(
      bindAddress: InternetAddress.loopbackIPv4,
      port: 0,
      discovery: false,
    );
    base = Uri.parse(address);
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
  });

  Future<(int, String)> request(Uri uri, {String? body}) async {
    final req =
        body == null ? await client.getUrl(uri) : await client.postUrl(uri);
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(body);
    }
    final res = await req.close();
    final text = await res.transform(utf8.decoder).join();
    return (res.statusCode, text);
  }

  Uri bare(String path) =>
      Uri(scheme: base.scheme, host: base.host, port: base.port, path: path);

  test('ping отвечает без токена', () async {
    final (code, body) = await request(bare('/ping'));
    expect(code, HttpStatus.ok);
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    expect(decoded['app'], 'vetvoice');
    expect(decoded['kind'], 'vetvoice-ping');
  });

  test('export требует токен и отдаёт перенос ВетВойса', () async {
    final (denied, _) = await request(bare('/export'));
    expect(denied, HttpStatus.forbidden);
    final (code, body) = await request(base.replace(path: '/export'));
    expect(code, HttpStatus.ok);
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    expect(decoded['kind'], 'vetvoice-transfer');
  });

  test('import сливает данные и отвечает счётчиками', () async {
    final payload = jsonEncode({
      'app': 'vetvoice',
      'kind': 'vetvoice-transfer',
      'version': 1,
      'history': <Object>[],
      'favorites': [3, 5],
      'notes': <Object>[],
    });
    final (code, body) =
        await request(base.replace(path: '/import'), body: payload);
    expect(code, HttpStatus.ok);
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    expect(decoded['ok'], true);
    expect(decoded['favorites'], 2);
  });

  test('import отвергает чужой JSON', () async {
    final (code, body) = await request(base.replace(path: '/import'),
        body: '{"kind":"other"}');
    expect(code, HttpStatus.badRequest);
    expect((jsonDecode(body) as Map<String, dynamic>)['ok'], false);
  });

  test('страница обмена отдаётся только по токену', () async {
    final (denied, _) = await request(bare('/'));
    expect(denied, HttpStatus.forbidden);
    final (code, html) = await request(base.replace(path: '/'));
    expect(code, HttpStatus.ok);
    expect(html, contains('ВетВойс'));
    expect(html, isNot(contains('__TOKEN__')));
  });

  test('parseAddress добавляет схему и порт по умолчанию', () {
    expect(LanTransferClient.parseAddress('192.168.1.5').toString(),
        'http://192.168.1.5:8787');
    expect(
        LanTransferClient.parseAddress('http://192.168.1.5:9000/?t=abc')
            .toString(),
        'http://192.168.1.5:9000/?t=abc');
    expect(() => LanTransferClient.parseAddress('   '),
        throwsFormatException);
  });

  test('клиент ходит на сервер: sendTo и fetchFrom', () async {
    final address = base.toString();
    final sent = await LanTransferClient.sendTo(address);
    expect(sent.total, 0);
    final fetched = await LanTransferClient.fetchFrom(address);
    expect(fetched.total, 0);
  });
}
