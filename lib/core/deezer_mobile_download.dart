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
import '../mobile/mobile_download_foreground.dart';

import '../mobile/mobile_deezer_download.dart';
import '../mobile/mobile_download_job.dart';
import 'library.dart';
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
enum MobileDeezerState { queued, running, done, failed, cancelled, deferred, interrupted }

class MobileDeezerJob {
  MobileDeezerJob({required this.id, required this.trackId, required this.title,
    required this.artist, this.cover = '', this.owner, this.hub, this.folderId, this.state = MobileDeezerState.queued,
    this.status = 'В очереди', this.file, this.pendingId, this.trackLibId});
  final String id;
  final int trackId;
  final String title, artist, cover;
  String? owner, hub, folderId;
  MobileDeezerState state;
  String status;
  String? file, pendingId, trackLibId;
  double progress = 0;

  bool get terminal => state == MobileDeezerState.done || state == MobileDeezerState.deferred;
  bool get retryable => state == MobileDeezerState.failed || state == MobileDeezerState.cancelled || state == MobileDeezerState.interrupted;

  Map<String, Object?> toJson() => {
    'id': id, 'tid': trackId, 'title': title, 'artist': artist, 'cover': cover,
    'owner': owner, 'hub': hub, 'folder': folderId,
    'state': state.name, 'status': status, 'file': file, 'pending': pendingId,
    'lib': trackLibId,
  };

  static MobileDeezerJob? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] is! String || raw['tid'] is! num) return null;
    final saved = MobileDeezerState.values.firstWhere(
      (s) => s.name == raw['state'], orElse: () => MobileDeezerState.queued);
    final interrupted = saved == MobileDeezerState.running || saved == MobileDeezerState.queued;
    return MobileDeezerJob(
      id: raw['id'] as String,
      trackId: (raw['tid'] as num).toInt(),
      title: '${raw['title'] ?? ''}',
      artist: '${raw['artist'] ?? ''}',
      cover: '${raw['cover'] ?? ''}',
      owner: raw['owner'] is String ? raw['owner'] as String : null,
      hub: raw['hub'] is String ? raw['hub'] as String : null,
      folderId: raw['folder'] is String ? raw['folder'] as String : null,
      state: interrupted ? MobileDeezerState.interrupted : saved,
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
  bool _pumping = false, _cancelRequested = false, _uploading = false;
  late final Future<void> ready;
  bool get uploading => _uploading;
  String get _owner => library.me ?? '';
  String get _hub => library.settings.hubId ?? '';
  bool _folderExists(String? id) => id == null || library.data.sources.any((s) => s.id == id);
  bool _sameAccount(MobileDeezerJob j) => j.owner == _owner && j.hub == _hub;
  bool visible(MobileDeezerJob j) => j.owner == null || _sameAccount(j);
  String? get _defaultFolder {
    final sources = library.data.sources;
    final preferred = _settings.viewOf('mobile.uploadFolder', '');
    return sources.any((s) => s.id == preferred) ? preferred : sources.firstOrNull?.id;
  }
  String _error = '';

  List<MobileDeezerJob> get jobs => List.unmodifiable(_jobs);
  bool get busy => _active != null || _jobs.any((j) => j.state == MobileDeezerState.queued);
  MobileDeezerJob? get active => _active;
  double get progress => _active?.progress ?? 0;
  String get status => _error.isNotEmpty ? _error : (_active?.status ?? '');
  String? get queueError => _error.isEmpty ? null : _error;
  String? get error => _error.isNotEmpty ? _error : (_active?.state == MobileDeezerState.failed ? _active?.status : null);

  String get _arl => _settings.viewOf('deezer.arl', '');
  Settings get _settings => library.settings;

  bool get hasArl => _arl.isNotEmpty && _arl.length >= 20 &&
      _arl != 'PASTE_ARL_COOKIE_HERE' && !RegExp(r'^PASTE_').hasMatch(_arl);

  MobileDeezerService(this.library, this.work) {
    ready = _load();
  }

  Future<void> _load() async {
    final raw = await library.store.readJson('mobile_deezer_jobs.json');
    if (raw is List) {
      for (final item in raw) {
        final job = MobileDeezerJob.fromJson(item);
        if (job != null) {
          // Возобновляем прерванные при перезапуске
          if (job.state == MobileDeezerState.interrupted ||
              job.state == MobileDeezerState.running ||
              job.state == MobileDeezerState.queued) {
            job.state = MobileDeezerState.queued;
            job.status = 'В очереди';
            job.progress = 0;
          }
          _jobs.add(job);
        }
      }
    }
    notifyListeners();
    unawaited(_pump());
  }

  Future<void> _save() =>
      library.store.writeJson('mobile_deezer_jobs.json', [for (final j in _jobs) j.toJson()]);

  Future<bool> _changed() async {
    notifyListeners();
    try {
      await _save();
      return true;
    } catch (_) {
      _error = 'Не удалось сохранить очередь Deezer';
      notifyListeners();
      return false;
    }
  }

  void setArl(String arl) {
    _settings.view['deezer.arl'] = arl.trim();
    unawaited(library.saveSettings());
    _error = '';
    notifyListeners();
  }

  /// Persist a whole batch before starting the worker, not once per track.
  Future<MobileDeezerJob?> enqueue(WebTrack track, {String? uploadFolderId, bool localOnly = false}) async {
    final added = await _enqueue([track], uploadFolderId: uploadFolderId, localOnly: localOnly);
    return added.firstOrNull;
  }

  Future<int> enqueueMany(Iterable<WebTrack> tracks, {String? uploadFolderId, bool localOnly = false}) async =>
      (await _enqueue(tracks, uploadFolderId: uploadFolderId, localOnly: localOnly)).length;

  Future<List<MobileDeezerJob>> _enqueue(Iterable<WebTrack> tracks, {String? uploadFolderId, bool localOnly = false}) async {
    await ready;
    final folder = localOnly ? null : (uploadFolderId ?? _defaultFolder);
    if (!_folderExists(folder) || (folder != null && _owner.isEmpty)) throw StateError('Папка или аккаунт недоступны');
    final seen = {for (final j in _jobs) if (_sameAccount(j) && j.folderId == folder && !j.retryable) j.trackId};
    final added = <MobileDeezerJob>[];
    for (final track in tracks) {
      if (_jobs.length >= 200) break;
      if (!seen.add(track.id)) continue;
      final job = MobileDeezerJob(
        id: '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}',
        trackId: track.id, title: track.title, artist: track.artist, cover: track.cover,
        owner: _owner, hub: _hub, folderId: folder,
      );
      _jobs.add(job);
      added.add(job);
    }
    if (added.isEmpty) return added;
    _error = '';
    if (!await _changed()) {
      _jobs.removeWhere(added.contains);
      notifyListeners();
      throw StateError(_error);
    }
    unawaited(_pump());
    return added;
  }

  Future<void> retry(MobileDeezerJob job) async {
    if (!_jobs.contains(job) || !job.retryable) return;
    if (job.owner == null) {
      // Legacy records did not store their destination; adopt only on explicit retry.
      job.owner = _owner;
      job.hub = _hub;
      job.folderId = _defaultFolder;
    }
    if (!_sameAccount(job) || !_folderExists(job.folderId) || (job.folderId != null && _owner.isEmpty)) {
      throw StateError('Выберите исходную библиотеку и аккаунт');
    }
    if (_jobs.any((j) => !identical(j, job) && _sameAccount(j) && j.folderId == job.folderId &&
        j.trackId == job.trackId && !j.retryable)) throw StateError('Такое задание уже существует');
    job.state = MobileDeezerState.queued;
    job.status = 'В очереди';
    job.progress = 0;
    _error = '';
    if (await _changed()) { unawaited(_pump()); }
    else { job.state = MobileDeezerState.failed; job.status = _error; notifyListeners(); }
  }

  Future<void> cancel(MobileDeezerJob job) async {
    if (identical(_active, job)) {
      if (_uploading) return;
      _cancelRequested = true;
      job.status = 'Отмена на ближайшей контрольной точке…';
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

  Future<void> clearFinished() async {
    _jobs.removeWhere((j) => visible(j) && j.terminal && !identical(j, _active));
    await _changed();
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    var holdsForeground = false;
    try {
      while (true) {
        final job = _jobs.where((j) => j.state == MobileDeezerState.queued).firstOrNull;
        if (job == null) break;
        if (!holdsForeground) { holdsForeground = true; unawaited(MobileDownloadForeground.begin('Скачивание из Deezer')); }
        _active = job;
        _cancelRequested = false;
        job.state = MobileDeezerState.running;
        job.status = 'Подготовка…';
        unawaited(MobileDownloadForeground.note(job.title.isEmpty ? 'Скачивание из Deezer' : job.title));
        try {
          if (!await _changed()) throw StateError(_error);
          if (!_sameAccount(job) || !_folderExists(job.folderId)) throw StateError('Исходный аккаунт или папка недоступны');
          if (_cancelRequested) throw StateError('Отменено');
          job.status = 'Ожидает загрузчик…';
          notifyListeners();
          final downloaded = await _downloadTrack(job);
          job.file = downloaded.file.path;
          job.progress = 1;
          job.status = 'Файл сохранён. Загружаю в библиотеку…';
          if (!await _changed()) throw StateError(_error);
          if (_cancelRequested) throw StateError('Отменено');
          if (!_sameAccount(job) || !_folderExists(job.folderId)) throw StateError('Аккаунт или папка изменились');
          await _upload(job, downloaded);
        } catch (e) {
          if (job.state == MobileDeezerState.running) {
            job.state = _cancelRequested ? MobileDeezerState.cancelled : MobileDeezerState.failed;
            job.status = _cancelRequested ? 'Отменено' : (e is StateError ? e.message : 'Ошибка загрузки Deezer: $e');
          }
        } finally {
          _active = null;
          _cancelRequested = false;
          _uploading = false;
          await _changed();
        }
      }
    } finally {
      _pumping = false;
      if (holdsForeground) unawaited(MobileDownloadForeground.end());
      notifyListeners();
    }
  }

  /// Скачивает полный трек из Deezer через Python-мост (Chaquopy).
  /// 1. Вызываем MobileDeezerDownload.download (Python + pycryptodome)
  /// 2. Получаем путь к скачанному файлу
  /// 3. Проверяем, что файл не пустой
  Future<DeezerDownloadedTrack> _downloadTrack(MobileDeezerJob job) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(job.id)) throw StateError('Некорректный ID задания');
    final root = Directory('${work.path}${Platform.pathSeparator}Deezer');
    final dir = Directory('${root.path}${Platform.pathSeparator}download_${job.id}');
    await dir.create(recursive: true);

    // Kotlin creates an additional deezer-UUID directory. Reuse only the
    // checkpoint of this job, never another job's local-only audio file.
    final saved = job.file == null ? null : File(job.file!);
    if (saved != null && saved.parent.parent.path == dir.path &&
        saved.parent.uri.pathSegments.where((p) => p.isNotEmpty).last.startsWith('deezer-') &&
        await saved.exists() && await saved.length() > 1024) {
      return DeezerDownloadedTrack(saved, job.artist, job.title, '${job.trackId}');
    }

    // Скачиваем через Python-мост
    final path = await MobileDownloadGate.run(() async {
      if (_cancelRequested) throw StateError('Отменено');
      if (!_sameAccount(job) || !_folderExists(job.folderId)) throw StateError('Аккаунт или папка изменились');
      if (!hasArl) throw StateError('Укажите ARL в настройках Deezer');
      job.status = 'Скачиваю «${job.title}»…';
      notifyListeners();
      return MobileDeezerDownload.download(_arl, job.trackId,
        quality: _quality, outputDir: dir.path);
    }, timeout: const Duration(minutes: 30));
    final file = File(path);
    if (file.parent.parent.path != dir.path || !await file.exists()) {
      throw StateError('Файл не найден после скачивания');
    }
    final size = await file.length();
    if (size < 1024) {
      await _deleteQuiet(file);
      throw StateError('Скачанный файл пустой');
    }
    return DeezerDownloadedTrack(file, job.artist, job.title, '${job.trackId}');
  }

  /// Качество из настроек (mp3 или flac).
  String get _quality => _settings.viewOf('deezer.quality', 'mp3');

  /// Загружает скачанный файл в общую библиотеку через того же брокера,
  /// что и YouTube. Повторяющиеся файлы (MD5 совпадает) пропускаются.
  Future<void> _upload(MobileDeezerJob job, DeezerDownloadedTrack downloaded) async {
    final folder = job.folderId;
    if (folder == null) {
      job.state = MobileDeezerState.done;
      job.status = 'Аудио сохранено на телефоне';
      return;
    }
    final size = await downloaded.file.length();
    final digest = (await crypto.md5.bind(downloaded.file.openRead()).first).toString();
    if (_cancelRequested) throw StateError('Отменено');
    if (!_sameAccount(job) || !_folderExists(folder)) throw StateError('Аккаунт или папка изменились');
    if (library.allTracks.any((t) => t.size == size && t.md5.isNotEmpty && t.md5.toLowerCase() == digest)) {
      job.state = MobileDeezerState.done;
      job.status = 'Идентичный файл уже есть в медиатеке';
      if (await _changed()) { await _deleteQuiet(downloaded.file); job.file = null; }
      return;
    }
    _uploading = true;
    job.progress = 0;
    job.status = 'Загрузка в Google Drive…';
    notifyListeners();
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
      job.progress = 1;
      if (await _changed()) { await _deleteQuiet(downloaded.file); job.file = null; }
    } on UploadDeferred catch (e) {
      job.state = MobileDeezerState.deferred;
      job.pendingId = e.pendingId;
      job.status = 'Передано в очередь Google Drive';
      job.progress = 1;
      if (await _changed()) { await _deleteQuiet(downloaded.file); job.file = null; }
    }
  }

  Future<void> _deleteQuiet(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

}
