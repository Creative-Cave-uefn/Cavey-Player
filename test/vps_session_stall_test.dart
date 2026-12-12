import 'dart:convert';
import 'dart:io';

import 'package:cave_player/core/cloud/vps_session.dart';
import 'package:flutter_test/flutter_test.dart';

/// Запрос попал в зависшее соединение (сервер не отвечает): с [firstByte] сессия обрывает его
/// и повторяет — трек открывается за секунды, а не после 30-секундного таймаута mpv
void main() {
  test('stalled read is aborted after firstByte and retried', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var contentHits = 0;
    final hung = <HttpResponse>[];
    server.listen((req) async {
      if (req.uri.path == '/v1/auth/refresh') {
        req.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'accessToken': 'a', 'refreshToken': 'r2', 'expiresIn': 900}));
        await req.response.close();
        return;
      }
      contentHits++;
      if (contentHits == 1) {
        hung.add(req.response); // первый запрос висит без ответа
        return;
      }
      req.response.write('ok');
      await req.response.close();
    });
    final session = await VpsSession.resume(
        VpsCredentials('http://127.0.0.1:${server.port}', 'r1', const VpsUser('u', 'u', '', '', 'member')));
    final watch = Stopwatch()..start();
    final res = await session.send('GET', '/v1/files/x/content', firstByte: const Duration(seconds: 1));
    watch.stop();
    expect(res.body, 'ok');
    expect(contentHits, 2);
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    for (final r in hung) {
      try {
        await r.close();
      } catch (_) {}
    }
    await server.close(force: true);
  });

  test('body frozen after 16 KB is aborted and retried on a new connection', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var contentHits = 0;
    final payload = List<int>.generate(200 * 1024, (i) => i % 251);
    server.listen((req) async {
      if (req.uri.path == '/v1/auth/refresh') {
        req.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'accessToken': 'a', 'refreshToken': 'r2', 'expiresIn': 900}));
        await req.response.close();
        return;
      }
      contentHits++;
      req.response.contentLength = payload.length;
      if (contentHits == 1) {
        // Как «заморозка»: заголовки и первые 16 КБ приходят, дальше соединение молчит
        req.response.add(payload.sublist(0, 16 * 1024));
        await req.response.flush();
        return;
      }
      req.response.add(payload);
      await req.response.close();
    });
    final session = await VpsSession.resume(
        VpsCredentials('http://127.0.0.1:${server.port}', 'r1', const VpsUser('u', 'u', '', '', 'member')));
    final watch = Stopwatch()..start();
    final res = await session.send('GET', '/v1/files/x/content', firstByte: const Duration(seconds: 1));
    watch.stop();
    expect(res.bodyBytes.length, payload.length);
    expect(res.bodyBytes, payload);
    expect(contentHits, 2);
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    await server.close(force: true);
  });
}
