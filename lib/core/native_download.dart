import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// Ответ нативной загрузки: код, заголовки (имена в нижнем регистре), сколько байт записано в файл
class NativeDownloadResult {
  const NativeDownloadResult(this.status, this.headers, this.written, this.body);
  final int status;
  final Map<String, String> headers;
  final int written;

  /// Текст ответа, если сервер вернул ошибку
  final String body;

  int? get contentLength => int.tryParse(headers['content-length'] ?? '');
}

/// Скачивание в файл силами Android (CaveyNet.kt). Защищённое соединение в Dart расшифровывается
/// в главном изоляте и пересылает каждый кусок в служебный поток: скачивание трека съедало больше
/// половины главного потока и тормозило интерфейс. В нативном коде байты в Dart не попадают вовсе
class NativeDownload {
  static const _channel = MethodChannel('cavey/net');

  static bool get available => Platform.isAndroid;

  /// GET [url] в файл [path] (с дозаписью, если [append] и сервер ответил 206).
  /// Обрыв сети — [SocketException], как у обычного клиента
  static Future<NativeDownloadResult> fetch(Uri url, Map<String, String> headers, String path, {bool append = false}) async {
    final r = await _channel.invokeMapMethod<String, Object?>('download', {
      'url': url.toString(),
      'headers': headers,
      'path': path,
      'append': append,
      'timeoutMs': 30000,
    });
    if (r == null) throw const SocketException('Нет ответа от загрузчика');
    final error = r['error'];
    if (error != null) throw SocketException('$error');
    return NativeDownloadResult(
      (r['status'] as num).toInt(),
      (r['headers'] as Map? ?? const {}).map((k, v) => MapEntry('$k', '$v')),
      (r['written'] as num? ?? 0).toInt(),
      r['body'] as String? ?? '',
    );
  }
}

/// HTTP-клиент поверх сетевого стека Android (CaveyNet.kt): шифрование и приём идут в нативном потоке,
/// в Dart приходит готовое тело ответа одним куском. Для Диска: файл библиотеки — 4 МБ, и в Dart его
/// скачивание и выгрузка занимали секунды главного потока
class NativeHttpClient extends http.BaseClient {
  static const _channel = MethodChannel('cavey/net');

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = await request.finalize().toBytes();
    final r = await _channel.invokeMapMethod<String, Object?>('request', {
      'method': request.method,
      'url': request.url.toString(),
      'headers': request.headers,
      if (body.isNotEmpty) 'body': body,
      'timeoutMs': 60000,
    });
    if (r == null) throw http.ClientException('Нет ответа от сетевого стека', request.url);
    final error = r['error'];
    if (error != null) throw http.ClientException('$error', request.url);
    final bytes = r['body'] as Uint8List? ?? Uint8List(0);
    return http.StreamedResponse(
      Stream.value(bytes),
      (r['status'] as num).toInt(),
      contentLength: bytes.length,
      request: request,
      headers: (r['headers'] as Map? ?? const {}).map((k, v) => MapEntry('$k', '$v')),
    );
  }
}
