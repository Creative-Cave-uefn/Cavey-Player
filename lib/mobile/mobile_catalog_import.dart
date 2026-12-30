import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../core/deezer_art.dart';
import '../core/web_info.dart';
import 'mobile_download_job.dart';

/// Explicitly selected local audio only. The catalog supplies descriptive tags.
class MobileCatalogImport {
  static const _channel = MethodChannel('cavey/local_audio_tags');

  static Future<String> prepare(String path, WebTrack track) async {
    Uint8List? cover;
    try {
      cover = (await DeezerArt.find(artist: track.artist, title: track.title,
          album: track.album).timeout(const Duration(seconds: 12)))?.bytes;
    } catch (_) {
      // Missing artwork must not prevent local import.
    }
    final date = DateTime.tryParse(track.releaseDate);
    final raw = await MobileDownloadGate.run(() => _channel.invokeMethod<String>('prepare', {
      'path': path,
      'tags': jsonEncode({
        'artist': track.artist, 'title': track.title, 'album': track.album,
        'albumartist': track.albumArtist,
        if (track.trackNumber > 0) 'tracknumber': '${track.trackNumber}',
        if (track.disc > 1) 'discnumber': '${track.disc}',
        if (date != null && date.year >= 1800 && date.year <= DateTime.now().year + 1)
          'date': '${date.year}',
      }),
      'expectedSeconds': track.seconds,
      if (cover != null && cover.length <= 8 * 1024 * 1024) 'cover': cover,
    }), timeout: const Duration(minutes: 5));
    final result = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
    switch (result['error']) {
      case 'duration':
        throw const FormatException('Длительность файла отличается от записи в каталоге. Проверьте, что выбрали нужный трек.');
      case 'format':
        throw const FormatException('Поддерживаются только исправные MP3 и FLAC.');
      case 'metadata':
        throw const FormatException('В каталоге недостаточно корректных метаданных.');
    }
    final out = result['path'];
    if (out is! String || out.isEmpty) throw const FormatException('Не удалось записать теги.');
    return out;
  }
}
