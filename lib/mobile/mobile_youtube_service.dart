import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';

import '../core/library.dart';
import '../core/upload_queue.dart';
import '../core/web_info.dart';
import 'mobile_download_job.dart';
import 'mobile_download_foreground.dart';

Future<String> _downloadDigest(String path) async => (await crypto.md5.bind(File(path).openRead()).first).toString();

/// The native yt-dlp adapter is kept; only its scheduling and host integration
/// change. One worker prevents competing downloads and Python initialization.
class MobileYoutubeService extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel('cavey/youtube');
  final LibraryController library;
  final List<MobileDownloadJob> _jobs = [];
  List<MobileDownloadJob> get jobs => List.unmodifiable(_jobs);
  MobileDownloadJob? _active;
  bool _pumping = false, _resolving = false, _cancelRequested = false, _uploading = false;
  String? _queueError;
  bool _nativeDownloading = false;

  bool get busy => _active != null || _jobs.any((j) => j.state == MobileDownloadState.queued);
  bool get resolving => _resolving;
  bool get uploading => _uploading;
  MobileDownloadJob? get active => _active;
  MobileDownloadJob? get _latest => _active ?? (_jobs.isEmpty ? null : _jobs.last);
  double get progress => _latest?.progress ?? 0;
  String get status => _queueError ?? _latest?.status ?? '';
  String? get lastFile => _latest?.file;
  String? get queueError => _queueError;
  String? get error => _queueError ?? (_latest?.state == MobileDownloadState.failed ? _latest?.status : null);
  String get _owner => library.me ?? '';
  String get _hub => '${library.settings.hubId ?? ''}';
  static bool isYoutubeUrl(String input) => mobileYoutubeVideoId(input) != null;

  MobileYoutubeService(this.library) {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  Future<void> load() async {
    final raw = await library.store.readJson('mobile_download_jobs.json');
    if (raw is List) {
      for (final item in raw) {
        final job = MobileDownloadJob.fromJson(item);
        if (job != null && isYoutubeUrl(job.url)) {
          // Возобновляем прерванные при перезапуске: очередь не должна «молча умирать»
          if (job.state == MobileDownloadState.interrupted ||
              job.state == MobileDownloadState.running ||
              job.state == MobileDownloadState.queued) {
            job.state = MobileDownloadState.queued;
            job.status = 'В очереди';
            job.progress = 0;
          }
          _jobs.add(job);
        }
      }
    }
    try { await _save(); } catch (_) { _queueError = 'Не удалось сохранить очередь на диск'; }
    unawaited(_pump());
  }

  Future<void> _save() => library.store.writeJson('mobile_download_jobs.json',
    [for (final job in _jobs) job.toJson()]);

  Future<void> _changed() async {
    notifyListeners();
    try { await _save(); }
    catch (_) { _queueError = 'Не удалось сохранить очередь на диск'; notifyListeners(); rethrow; }
  }

  bool _sameAccount(MobileDownloadJob job) => job.owner == _owner && job.hub == _hub;
  bool _folderExists(String? id) => id == null || library.data.sources.any((s) => s.id == id);

  Future<void> _handleNativeCall(MethodCall call) async {
    final job = _active;
    if (call.method != 'progress' || job == null || !_nativeDownloading || _uploading || _cancelRequested) return;
    final args = call.arguments;
    if (args is! Map) return;
    final value = args['percent'];
    if (value is num) job.progress = (value.toDouble() / 100).clamp(0.0, 1.0);
    final message = args['message'];
    if (message is String && message.isNotEmpty) job.status = message;
    notifyListeners();
  }

  Future<List<MobileYoutubeEntry>> resolve(String input) async {
    final query = input.trim();
    if (_resolving) throw StateError('Поиск уже выполняется');
    final playlist = isMobileYoutubePlaylist(query);
    if (!playlist && !isYoutubeUrl(query) && (query.isEmpty || query.length > 200 ||
        query.contains('://') || Uri.tryParse(query)?.hasScheme == true)) {
      throw const FormatException('Введите название или полную ссылку YouTube-плейлиста');
    }
    _resolving = true;
    notifyListeners();
    try {
      final result = await MobileDownloadGate.run(() => _channel.invokeListMethod<dynamic>('resolve', {
        'input': query, 'playlist': playlist,
      }), timeout: const Duration(minutes: 10));
      return (result ?? const []).map(MobileYoutubeEntry.fromJson).whereType<MobileYoutubeEntry>().toList();
    } finally {
      _resolving = false;
      notifyListeners();
      unawaited(_pump());
    }
  }

  Future<void> download(String url, {String? uploadFolderId}) =>
      enqueue([(url: url, title: '')], uploadFolderId: uploadFolderId).then((_) {});

  Future<int> enqueue(Iterable<({String url, String title})> entries, {String? uploadFolderId,
    WebTrack? catalogTrack, Map<String, String> channels = const {}}) async {
    if (!_folderExists(uploadFolderId)) throw StateError('Папка библиотеки недоступна');
    if (uploadFolderId != null && _owner.isEmpty) throw StateError('Сначала войдите в аккаунт');
    final input = entries.toList();
    if (input.length > 100) throw const FormatException('Не более 100 треков за один раз');
    if (input.any((e) => !isYoutubeUrl(e.url))) throw const FormatException('Нужны ссылки на видео YouTube');
    final added = <MobileDownloadJob>[];
    final seen = {for (final j in _jobs) if (_sameAccount(j) && !j.retryable &&
      j.folderId == uploadFolderId) mobileYoutubeVideoId(j.url)};
    for (final e in input) {
      final video = mobileYoutubeVideoId(e.url)!;
      if (!seen.add(video)) continue;
      if (_jobs.length >= 500) break;
      final job = MobileDownloadJob(
        id: '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}',
        url: 'https://www.youtube.com/watch?v=$video', title: catalogTrack?.title ?? e.title,
        artist: catalogTrack?.artist ?? channels[video] ?? '', cover: catalogTrack?.cover ?? '',
        catalogId: catalogTrack?.id, sourceTitle: catalogTrack == null ? '' : e.title,
        owner: _owner, hub: _hub, folderId: uploadFolderId);
      _jobs.add(job);
      added.add(job);
    }
    _queueError = null;
    try { await _changed(); } catch (_) {
      _jobs.removeWhere(added.contains);
      notifyListeners();
      rethrow;
    }
    unawaited(_pump());
    return added.length;
  }

  Future<void> retry(MobileDownloadJob job) async {
    if (!_jobs.contains(job) || !job.retryable) return;
    if (_jobs.any((other) => !identical(other, job) && _sameAccount(other) && !other.retryable && other.folderId == job.folderId && other.url == job.url)) {
      throw StateError('Такое задание уже существует');
    }
    if (!_sameAccount(job) || !_folderExists(job.folderId)) throw StateError('Выберите исходную библиотеку и аккаунт');
    job.state = MobileDownloadState.queued;
    job.status = 'В очереди';
    job.progress = 0;
    _queueError = null;
    try { await _changed(); } catch (_) {
      job.state = MobileDownloadState.interrupted;
      job.status = 'Не удалось сохранить очередь. Повторите.';
      notifyListeners();
      rethrow;
    }
    unawaited(_pump());
  }

  Future<void> cancel(MobileDownloadJob job) async {
    if (identical(_active, job)) {
      if (_uploading) return; // once committed to the broker, don't pretend cancellation
      _cancelRequested = true;
      job.status = 'Отмена на ближайшей контрольной точке…';
      notifyListeners();
      if (_nativeDownloading) {
        try { await _channel.invokeMethod<void>('cancel'); } catch (_) {}
      }
    } else if (job.state == MobileDownloadState.queued) {
      job.state = MobileDownloadState.cancelled;
      job.status = 'Отменено';
      await _changed();
    }
  }

  Future<void> remove(MobileDownloadJob job) async {
    if (identical(_active, job) || job.state == MobileDownloadState.queued) return;
    // A local file or a deferred Drive transfer must not be deleted when
    // removing its history entry.
    _jobs.remove(job);
    await _changed();
  }

  Future<void> clearFinished() async {
    _jobs.removeWhere((j) => _sameAccount(j) && j.terminal && !identical(j, _active));
    await _changed();
  }

  Future<void> _pump() async {
    if (_pumping || _resolving) return;
    _pumping = true;
    var holdsForeground = false;
    try {
      while (true) {
        MobileDownloadJob? job;
        for (final item in _jobs) {
          if (item.state == MobileDownloadState.queued) { job = item; break; }
        }
        if (job == null) break;
        if (!holdsForeground) { holdsForeground = true; unawaited(MobileDownloadForeground.begin('Скачивание с YouTube')); }
        _active = job;
        _cancelRequested = false;
        try {
          if (!_sameAccount(job) || !_folderExists(job.folderId)) {
            job.state = MobileDownloadState.interrupted;
            job.status = 'Исходный аккаунт или папка недоступны';
            continue;
          }
          job.state = MobileDownloadState.running;
          unawaited(MobileDownloadForeground.note(job.title.isEmpty ? 'Скачивание с YouTube' : job.title));
          job.status = 'Подготовка загрузчика…';
          await _changed();
          await _run(job);
        } catch (e) {
          if (!job.terminal) {
            job.state = _cancelRequested ? MobileDownloadState.cancelled : MobileDownloadState.failed;
            job.status = _cancelRequested ? 'Отменено' :
                (e is PlatformException ? e.message ?? e.code : e.toString());
          }
        } finally {
          _active = null;
          _uploading = false;
          _cancelRequested = false;
          try { await _changed(); } catch (_) {
            for (final waiting in _jobs.where((j) => j.state == MobileDownloadState.queued)) {
              waiting.state = MobileDownloadState.interrupted;
              waiting.status = 'Не удалось сохранить очередь. Повторите.';
            }
            notifyListeners();
            break;
          }
        }
      }
    } finally {
      _pumping = false;
      if (holdsForeground) unawaited(MobileDownloadForeground.end());
      notifyListeners();
    }
  }

  File? _savedFile(MobileDownloadJob job) {
    final path = job.file;
    if (path == null) return null;
    final file = File(path);
    final parts = file.uri.pathSegments;
    if (parts.length < 3 || !parts[parts.length - 2].startsWith('download_') ||
        parts[parts.length - 3] != 'YouTube' || !path.toLowerCase().endsWith('.m4a')) return null;
    return file;
  }

  Future<void> _removeSource(MobileDownloadJob job, File file) async {
    try {
      await file.delete();
      if (await file.parent.list().isEmpty) await file.parent.delete();
      job.file = null;
    } catch (_) {}
  }

  Future<void> _run(MobileDownloadJob job) async {
    var file = _savedFile(job);
    if (file == null || !await file.exists() || await file.length() == 0) {
      job.file = null;
      if (_cancelRequested) throw StateError('Отменено');
      job.status = 'Ожидает загрузчик…';
      notifyListeners();
      final response = await MobileDownloadGate.run(() async {
        if (_cancelRequested) throw StateError('Отменено');
        if (!_sameAccount(job) || !_folderExists(job.folderId)) throw StateError('Аккаунт или папка изменились');
        _nativeDownloading = true;
        job.status = 'Скачиваю аудио…';
        notifyListeners();
        try {
          return await _channel.invokeMapMethod<String, dynamic>('download', {'url': job.url});
        } finally { _nativeDownloading = false; }
      }, timeout: const Duration(minutes: 30));
      final path = response?['path'];
      if (path is! String || path.isEmpty) throw StateError('Загрузчик не вернул путь к аудиофайлу');
      job.file = path;
      file = _savedFile(job);
      if (file == null || !await file.exists() || await file.length() == 0) {
        job.file = null;
        throw StateError('Получен пустой или недоступный аудиофайл');
      }
      job.progress = 1;
      job.status = 'Файл сохранён на телефоне';
      await _changed(); // durable checkpoint before any upload
    }
    if (_cancelRequested) throw StateError('Отменено');
    final downloaded = file;
    if (downloaded == null) throw StateError('Файл недоступен');
    final folder = job.folderId;
    if (folder != null) {
      if (!_sameAccount(job) || !_folderExists(folder)) throw StateError('Аккаунт или папка изменились');
      final size = await downloaded.length();
      job.status = 'Проверяю дубликаты…';
      notifyListeners();
      final digest = await compute(_downloadDigest, downloaded.path);
      if (_cancelRequested) throw StateError('Отменено');
      if (!_sameAccount(job) || !_folderExists(folder)) throw StateError('Аккаунт или папка изменились');
      if (library.allTracks.any((t) => t.size == size && t.md5.isNotEmpty && t.md5.toLowerCase() == digest)) {
        job.state = MobileDownloadState.done;
        job.status = 'Идентичный файл уже есть в медиатеке';
        job.progress = 1;
        await _changed();
        await _removeSource(job, downloaded);
        return;
      }
      _uploading = true;
      job.status = 'Загрузка в Google Drive…';
      job.progress = 0;
      await _changed();
      try {
        await library.uploadOne(downloaded, sourceId: folder, folderId: folder, uploadSource: 'youtube',
          onProgress: (p) { job.progress = p.clamp(0.0, 1.0); notifyListeners(); });
        job.state = MobileDownloadState.done;
        job.status = 'Сохранено в общей библиотеке';
      } on UploadDeferred catch (e) {
        job.state = MobileDownloadState.deferred;
        job.pendingId = e.pendingId;
        job.status = 'Передано в очередь Google Drive';
      }
      job.progress = 1;
      await _changed(); // record confirmed hand-off before removing original
      await _removeSource(job, downloaded);
    } else {
      job.state = MobileDownloadState.done;
      job.status = 'Аудио сохранено на телефоне';
      job.progress = 1;
    }
  }
}
