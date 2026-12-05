// Мобильная загрузка Deezer: полный трек по ARL-куке.
// Чистый Dart: ARL хранится в settings.view, стрим скачивается через нативный
// HTTP-стек Android (NativeHttpClient), MP3-музыкалент пишется в файл и
// загружается в общую библиотеку через тот же брокер, что и YouTube.
// Python-мост из Cavey-Downloader.exe не используется — на телефоне нет процессов.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';

import 'library.dart';
import 'native_download.dart';
import 'store.dart';
import 'upload_queue.dart';
import 'web_info.dart';

/// Результат скачанного трека Deezer: путь к локальному MP3 и метаданные.
class DeezerDownloadedTrack {
  const DeezerDownloadedTrack(this.file, this.artist, this.title, this.deezerId);
  final File file;
  final String artist, title, deezerId;
}

/// Состояние задания мобильной загрузки Deezer.
enum MobileDeezerState { queued, running, done, failed, cancelled }

class MobileDeezerJob {
  MobileDeezerJob({required this.id, required this.trackId, required this.title,
    required this.artist, this.state = MobileDeezerState.queued,
    this.status = 'В очереди', this.file, this.pendingId, this.trackLibId});
  final String id;
  final int trackId;
  final String title, artist;
  MobileDeezerState state;
  String status;
  String? file, pendingId, trackLibId;
  double progress = 0;

  bool get terminal => state == MobileDeezerState.done || state == MobileDeezerState.failed;
  bool get retryable => state == MobileDeezerState.failed || state == MobileDeezerState.cancelled;

  Map<String, Object?> toJson() => {
    'id': id, 'tid': trackId, 'title': title, 'artist': artist,
    'state': state.name, 'status': status, 'file': file, 'pending': pendingId,
    'lib': trackLibId,
  };

  static MobileDeezerJob? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] is! String || raw['tid'] is! num) return null;
    final saved = MobileDeezerState.values.firstWhere(
      (s) => s.name == raw['state'], orElse: () => MobileDeezerState.queued);
    final interrupted = saved == MobileDeezerState.running;
    return MobileDeezerJob(
      id: raw['id'] as String,
      trackId: (raw['tid'] as num).toInt(),
      title: '${raw['title'] ?? ''}',
      artist: '${raw['artist'] ?? ''}',
      state: interrupted ? MobileDeezerState.queued : saved,
      status: interrupted ? 'Прервано. Повторите загрузку.' : '${raw['status'] ?? ''}',
      file: raw['file'] is String ? raw['file'] as String : null,
      pendingId: raw['pending'] is String ? raw['pending'] as String : null,
      trackLibId: raw['lib'] is String ? raw['lib'] as String : null,
    );
  }
}

/// Мобильный загрузчик Deezer: очередь, ARL-авторизация, скачивание стрима,
/// запись MP3-музыкалента и передача в общую библиотеку.
///
/// Аудио берётся из того же CDN, что и 30-секундный превью
/// (https://cdns-preview-1.deezer.com/streamer/{id}.mp3). С ARL-заголовком
/// Deezer отдаёт полный файл, без — только первые 30 секунд.
class MobileDeezerService extends ChangeNotifier {
  final LibraryController library;
  final Directory work;
  final List<MobileDeezerJob> _jobs = [];
  MobileDeezerJob? _active;
  bool _pumping = false;
  String _error = '';

  List<MobileDeezerJob> get jobs => List.unmodifiable(_jobs);
  bool get busy => _active != null || _jobs.any((j) => j.state == MobileDeezerState.queued);
  MobileDeezerJob? get active => _active;
  double get progress => _active?.progress ?? 0;
  String get status => _error.isNotEmpty ? _error : (_active?.status ?? '');
  String? get error => _error.isNotEmpty ? _error : (_active?.state == MobileDeezerState.failed ? _active?.status : null);

  String get _arl => _settings.viewOf('deezer.arl', '');
  Settings get _settings => library.settings;

  bool get hasArl => _arl.isNotEmpty && _arl.length >= 20 &&
      _arl != 'PASTE_ARL_COOKIE_HERE' && !RegExp(r'^PASTE_').hasMatch(_arl);

  MobileDeezerService(this.library, this.work) {
    unawaited(_load());
  }

  Future<void> _load() async {
    final raw = await library.store.readJson('mobile_deezer_jobs.json');
    if (raw is List) {
      for (final item in raw) {
        final job = MobileDeezerJob.fromJson(item);
        if (job != null) _jobs.add(job);
      }
    }
    notifyListeners();
  }

  Future<void> _save() =>
      library.store.writeJson('mobile_deezer_jobs.json', [for (final j in _jobs) j.toJson()]);

  Future<void> _changed() async {
    notifyListeners();
    try {
      await _save();
    } catch (e) {
      _error = 'Не удалось сохранить очередь Deezer: $e';
      notifyListeners();
    }
  }

  void setArl(String arl) {
    _settings.view['deezer.arl'] = arl.trim();
    unawaited(library.saveSettings());
    _error = '';
    notifyListeners();
  }

  /// Ставит в очередь загрузку одного трека Deezer.
  /// Возвращает null, если трек уже в очереди или уже загружен в библиотеку.
  MobileDeezerJob? enqueue(WebTrack track) {
    if (_jobs.any((j) => j.trackId == track.id && !j.retryable)) return null;
    if (_jobs.length >= 200) return null;
    final job = MobileDeezerJob(
      id: '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}',
      trackId: track.id,
      title: track.title,
      artist: track.artist,
    );
    _jobs.add(job);
    _error = '';
    unawaited(_changed());
    unawaited(_pump());
    return job;
  }

  /// Ставит в очередь несколько треков (альбом/плейлист).
  int enqueueMany(Iterable<WebTrack> tracks) {
    var added = 0;
    for (final t in tracks) {
      if (enqueue(t) != null) added++;
    }
    if (added > 0) unawaited(_changed());
    return added;
  }

  Future<void> retry(MobileDeezerJob job) async {
    if (!job.retryable) return;
    job.state = MobileDeezerState.queued;
    job.status = 'В очереди';
    job.progress = 0;
    _error = '';
    await _changed();
    unawaited(_pump());
  }

  Future<void> cancel(MobileDeezerJob job) async {
    if (identical(_active, job)) {
      job.status = 'Отмена…';
      notifyListeners();
    } else if (job.state == MobileDeezerState.queued) {
      job.state = MobileDeezerState.cancelled;
      job.status = 'Отменено';
      await _changed();
    }
  }

  Future<void> remove(MobileDeezerJob job) async {
    if (identical(_active, job) || job.state == MobileDeezerState.queued) return;
    _jobs.remove(job);
    await _changed();
  }

  void clearFinished() {
    _jobs.removeWhere((j) => j.terminal);
    notifyListeners();
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (true) {
        final job = _jobs.where((j) => j.state == MobileDeezerState.queued).firstOrNull;
        if (job == null) break;
        _active = job;
        job.state = MobileDeezerState.running;
        job.status = 'Подготовка…';
        await _changed();
        try {
          if (!hasArl) {
            throw StateError('Укажите ARL в настройках Deezer');
          }
          job.status = 'Скачиваю «${job.title}»…';
          notifyListeners();
          final downloaded = await _downloadTrack(job);
          job.file = downloaded.file.path;
          job.progress = 1;
          job.status = 'Файл сохранён. Загружаю в библиотеку…';
          await _changed();
          await _upload(job, downloaded);
        } catch (e) {
          if (job.state == MobileDeezerState.running) {
            job.state = MobileDeezerState.failed;
            job.status = e is StateError ? e.message : 'Ошибка: $e';
          }
        } finally {
          _active = null;
          await _changed();
        }
      }
    } finally {
      _pumping = false;
      notifyListeners();
    }
  }

  /// Скачивает полный трек из Deezer по ARL-куке:
  /// 1. Скачиваем MP3-музыкалент потоком в файл (нативный HTTP-стек Android)
  /// 2. Проверяем, что файл не пустой
  Future<DeezerDownloadedTrack> _downloadTrack(MobileDeezerJob job) async {
    final dir = Directory('${work.path}${Platform.pathSeparator}Deezer');
    await dir.create(recursive: true);
    final stem = '${job.artist} - ${job.title}';
    final clean = stem.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '');
    final name = clean.length > 120 ? clean.substring(0, 120) : clean;
    final file = File('${dir.path}${Platform.pathSeparator}${job.trackId}_$name.mp3');

    // Уже есть полный файл — не скачиваем заново
    if (await file.exists() && await file.length() > 1024) {
      return DeezerDownloadedTrack(file, job.artist, job.title, '${job.trackId}');
    }

    final url = Uri.parse('https://cdns-preview-1.deezer.com/streamer/${job.trackId}.mp3');
    final headers = {
      'User-Agent': 'CaveyPlayer/1.0',
      'Referer': 'https://www.deezer.com/',
      'Cookie': 'arl=$_arl',
    };
    final result = await NativeDownload.fetch(url, headers, file.path);
    if (result.status != 200 && result.status != 206) {
      await _deleteQuiet(file);
      throw StateError('Deezer ответил ${result.status}');
    }
    final size = await file.length();
    if (size < 1024) {
      await _deleteQuiet(file);
      throw StateError('Скачанный файл пустой');
    }
    return DeezerDownloadedTrack(file, job.artist, job.title, '${job.trackId}');
  }

  /// Загружает скачанный файл в общую библиотеку через того же брокера,
  /// что и YouTube. Повторяющиеся файлы (MD5 совпадает) пропускаются.
  Future<void> _upload(MobileDeezerJob job, DeezerDownloadedTrack downloaded) async {
    final folder = library.settings.hubId;
    if (folder == null) {
      job.state = MobileDeezerState.done;
      job.status = 'Аудио сохранено на телефоне (нет общей библиотеки)';
      return;
    }
    final size = await downloaded.file.length();
    final digest = (await crypto.md5.bind(downloaded.file.openRead()).first).toString();
    if (library.allTracks.any((t) => t.size == size && t.md5.isNotEmpty && t.md5.toLowerCase() == digest)) {
      job.state = MobileDeezerState.done;
      job.status = 'Идентичный файл уже есть в медиатеке';
      await _deleteQuiet(downloaded.file);
      return;
    }
    try {
      final track = await library.uploadOne(downloaded.file, sourceId: folder, folderId: folder,
          uploadSource: 'deezer',
          onProgress: (p) {
            job.progress = p.clamp(0.0, 1.0);
            notifyListeners();
          });
      job.trackLibId = track.id;
      job.state = MobileDeezerState.done;
      job.status = 'Сохранено в общей библиотеке';
      await _deleteQuiet(downloaded.file);
    } on UploadDeferred catch (e) {
      job.state = MobileDeezerState.done;
      job.pendingId = e.pendingId;
      job.status = 'Передано в очередь Google Drive';
    }
  }

  Future<void> _deleteQuiet(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

}
