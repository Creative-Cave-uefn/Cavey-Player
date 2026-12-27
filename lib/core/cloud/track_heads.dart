// Начала треков на диске.
//
// Google Диск отвечает на любой запрос около секунды, поэтому нескачанный трек не может заиграть сразу, как его ни проси.
// Храним заранее первые секунды (и последний кусок: проигрыватель читает там теги и индекс) — звук идёт с диска,
// а продолжение тем временем приходит. Лежит тот же шифротекст, что и в хранилище: без ключа библиотеки он бесполезен.

import 'dart:io';
import 'dart:typed_data';

import '../log.dart';

class TrackHead {
  final Uint8List head, tail;
  const TrackHead(this.head, this.tail);
}

class TrackHeads {
  final Directory dir;
  final int maxBytes;
  final _sizes = <String, int>{}; // порядок — от давно нужных к свежим
  int _total = 0;
  Future<void>? _loading;

  TrackHeads(this.dir, this.maxBytes);

  static const _prefix = 24;

  Future<void> _load() => _loading ??= () async {
        try {
          final found = <(String, int, DateTime)>[];
          await for (final f in dir.list()) {
            if (f is! File) continue;
            final name = f.uri.pathSegments.last;
            if (name.endsWith('.tmp')) {
              await f.delete();
              continue;
            }
            final st = await f.stat();
            found.add((name, st.size, st.modified));
          }
          found.sort((a, b) => a.$3.compareTo(b.$3));
          for (final f in found) {
            _sizes[f.$1] = f.$2;
            _total += f.$2;
          }
        } catch (e) {
          AppLog.warn('Начала треков: папка не прочиталась', e);
        }
      }();

  File _file(String id) => File('${dir.path}${Platform.pathSeparator}$id');

  /// Место для фоновой подгрузки ещё есть (запас оставляем тому, что нужно прямо сейчас)
  Future<bool> hasRoom() async {
    await _load();
    return _total < maxBytes * 0.8;
  }

  Future<bool> has(String id) async {
    await _load();
    return _sizes.containsKey(id);
  }

  /// Начало трека, если оно от этой же версии файла
  Future<TrackHead?> read(String id, int total, int version) async {
    await _load();
    if (!_sizes.containsKey(id)) return null;
    try {
      final f = _file(id);
      final b = await f.readAsBytes();
      final d = ByteData.sublistView(b, 0, _prefix);
      final n = d.getInt64(16);
      if (d.getInt64(0) != total || d.getInt64(8) != version || n <= 0 || _prefix + n > b.length || (n < total && _prefix + n == b.length)) {
        await _drop(id);
        return null;
      }
      _sizes[id] = _sizes.remove(id)!;
      f.setLastModified(DateTime.now()).ignore();
      return TrackHead(Uint8List.sublistView(b, _prefix, _prefix + n), Uint8List.sublistView(b, _prefix + n));
    } catch (_) {
      await _drop(id);
      return null;
    }
  }

  Future<void> write(String id, int total, int version, Uint8List head, Uint8List tail) async {
    await _load();
    try {
      final b = BytesBuilder(copy: false)
        ..add((ByteData(_prefix)
              ..setInt64(0, total)
              ..setInt64(8, version)
              ..setInt64(16, head.length))
            .buffer
            .asUint8List())
        ..add(head)
        ..add(tail);
      final tmp = File('${_file(id).path}.tmp');
      await tmp.writeAsBytes(b.takeBytes());
      await tmp.rename(_file(id).path);
      final size = _prefix + head.length + tail.length;
      _total += size - (_sizes.remove(id) ?? 0);
      _sizes[id] = size;
      while (_total > maxBytes && _sizes.length > 1) {
        await _drop(_sizes.keys.first);
      }
    } catch (e) {
      AppLog.warn('Начало трека не сохранилось', e);
    }
  }

  Future<void> _drop(String id) async {
    _total -= _sizes.remove(id) ?? 0;
    try {
      await _file(id).delete();
    } catch (_) {}
  }
}

/// Сколько байт файла нужно, чтобы пошёл звук и его хватило до ответа хранилища: перед звуком лежат теги с обложкой
int bytesToSound(Uint8List b) {
  if (b.length > 10 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) {
    return 10 + (b[6] << 21 | b[7] << 14 | b[8] << 7 | b[9]) + 96 * 1024;
  }
  if (b.length > 8 && b[0] == 0x66 && b[1] == 0x4C && b[2] == 0x61 && b[3] == 0x43) {
    var at = 4;
    while (at + 4 <= b.length) {
      final last = b[at] & 0x80 != 0;
      at += 4 + (b[at + 1] << 16 | b[at + 2] << 8 | b[at + 3]);
      if (last) break;
    }
    return at + 384 * 1024;
  }
  return 96 * 1024;
}
