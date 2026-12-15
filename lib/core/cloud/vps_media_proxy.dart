// Локальный расшифровывающий прокси для проигрывателя (ПК и Android).
// Плеер (media_kit / ExoPlayer) открывает http://127.0.0.1:<порт>/<секрет>/<id> и перематывает
// обычными Range-запросами; прокси читает с сервера только нужные куски шифротекста,
// проверяет их подлинность и отдаёт расшифрованные байты. Наружу ничего не слушает.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../vps/e2ee.dart';
import 'vps_drive.dart';

class VpsMediaProxy {
  final VpsDriveApi drive;
  HttpServer? _server;
  Future<HttpServer>? _starting;
  final _readers = <String, Future<V2Reader>>{};
  final _order = <String>[];
  static const _keep = 24;

  VpsMediaProxy(this.drive);

  late final String _secret = () {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }();

  Future<HttpServer> _start() => _starting ??= () async {
        final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        s.listen(_handle, onError: (Object _) {});
        return _server = s;
      }();

  /// Адрес трека для проигрывателя
  Future<Uri> urlFor(String id) async {
    final s = await _start();
    return Uri.parse('http://127.0.0.1:${s.port}/$_secret/$id');
  }

  /// Заранее открыть трек (заголовок и первый кусок), чтобы старт был мгновенным
  Future<void> prefetch(String id) async {
    final r = await _reader(id);
    if (r.plainSize > 0) await r.read(0, min(r.plainSize, 64 * 1024)).drain<void>();
  }

  /// Аудио заменили под тем же ID — забыть старый размер и ключ
  void invalidate(String id) {
    _readers.remove(id);
    _order.remove(id);
  }

  Future<V2Reader> _reader(String id) {
    final cached = _readers[id];
    if (cached != null) return cached;
    final f = drive.openReader(id, warm: true);
    _readers[id] = f;
    _order.add(id);
    while (_order.length > _keep) {
      _readers.remove(_order.removeAt(0));
    }
    f.catchError((Object _) {
      invalidate(id);
      return f;
    });
    return f;
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final parts = req.uri.pathSegments;
      if (parts.length != 2 || parts[0] != _secret || (req.method != 'GET' && req.method != 'HEAD')) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final reader = await _reader(parts[1]);
      final size = reader.plainSize;
      var start = 0, end = size; // end — не включительно
      final range = req.headers.value(HttpHeaders.rangeHeader);
      final m = range == null ? null : RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range.trim());
      if (range != null) {
        if (m == null || (m[1]!.isEmpty && m[2]!.isEmpty)) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
          await res.close();
          return;
        }
        if (m[1]!.isEmpty) {
          start = max(0, size - int.parse(m[2]!));
        } else {
          start = int.parse(m[1]!);
          if (m[2]!.isNotEmpty) end = min(size, int.parse(m[2]!) + 1);
        }
        // Ровно с конца файла: mpv так переспрашивает после переподключения посреди трека, уже не зная
        // размера, и на 416 повторяет запрос по кругу — трек висит в конце. Отдаём последний байт:
        // из Content-Range он снова узнаёт размер и спокойно получает конец файла
        if (start == size && size > 0 && m[2]!.isEmpty) start = size - 1;
        if (start >= size || start >= end) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
          await res.close();
          return;
        }
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${end - 1}/$size');
      }
      res.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.contentTypeHeader, 'application/octet-stream')
        ..set(HttpHeaders.cacheControlHeader, 'no-store');
      res.contentLength = end - start;
      if (req.method == 'HEAD') {
        await res.close();
        return;
      }
      await res.addStream(reader.read(start, end));
      await res.close();
    } catch (e) {
      // Ошибка до начала ответа — честный код; после — просто обрываем соединение, плеер переспросит
      try {
        res.statusCode = HttpStatus.badGateway;
        await res.close();
      } catch (_) {
        req.response.detachSocket().then((s) => s.destroy(), onError: (Object _) {});
      }
    }
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
    _starting = null;
  }
}
