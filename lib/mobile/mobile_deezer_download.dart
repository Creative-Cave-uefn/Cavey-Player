import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Мост для скачивания полного трека с Deezer через Python (Chaquopy).
class MobileDeezerDownload {
  static const _channel = MethodChannel('cavey/deezer');

  /// Скачает полный трек с Deezer.
  /// @return Путь к скачанному файлу.
  static Future<String> download(
    String arl,
    int trackId, {
    String quality = 'mp3',
    String? outputDir,
  }) async {
    final dir = outputDir ??
        (await getApplicationDocumentsDirectory())
            .path
            .split(Platform.pathSeparator)
            .take(4)
            .join(Platform.pathSeparator) +
            Platform.pathSeparator +
            'DeezerDownloads';
    final raw = await _channel.invokeMethod<String>('download', {
      'arl': arl,
      'trackId': trackId,
      'quality': quality,
      'outputDir': dir,
    });
    final result = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
    final error = result['error'];
    if (error is String && error.isNotEmpty) {
      throw FormatException('Deezer: $error');
    }
    final path = result['path'];
    if (path is! String || path.isEmpty) {
      throw const FormatException('Deezer: не удалось получить путь к файлу.');
    }
    return path;
  }
}
