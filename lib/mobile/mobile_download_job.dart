import 'dart:async';

/// The two providers share one native Python executor. Queue native calls
/// rather than letting one provider fail with a spurious busy error.
class MobileDownloadGate {
  static Future<void> _tail = Future<void>.value();
  static Future<T> run<T>(Future<T> Function() task, {Duration? timeout}) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    final f = task();
    // Если задача зависла и мы отвалимся по таймауту, её поздняя ошибка
    // не должна всплыть как необработанная
    unawaited(f.then<void>((_) {}, onError: (_, __) {}));
    try {
      return await (timeout == null ? f : f.timeout(timeout));
    } finally {
      done.complete();
    }
  }
}

/// Durable Android job state. Compatible with the desktop concepts of a
/// queued/running/done/failed/cancelled job, plus the explicit Drive hand-off.
enum MobileDownloadState { queued, running, interrupted, done, failed, cancelled, deferred }

class MobileDownloadJob {
  MobileDownloadJob({required this.id, required this.url, required this.owner,
    required this.hub, this.folderId, this.title = '', this.artist = '', this.cover = '', this.sourceTitle = '', this.catalogId, this.state = MobileDownloadState.queued,
    this.status = 'В очереди', this.file, this.pendingId});
  final String id, url, owner, hub;
  final String? folderId;
  final String title, artist, cover, sourceTitle;
  final int? catalogId;
  MobileDownloadState state;
  String status;
  String? file, pendingId;
  double progress = 0;

  bool get terminal => state == MobileDownloadState.done || state == MobileDownloadState.deferred;
  bool get retryable => state == MobileDownloadState.interrupted ||
      state == MobileDownloadState.failed || state == MobileDownloadState.cancelled;

  Map<String, Object?> toJson() => {
    'id': id, 'url': url, 'owner': owner, 'hub': hub, 'folder': folderId,
    'title': title, 'artist': artist, 'cover': cover, 'sourceTitle': sourceTitle, 'catalogId': catalogId, 'state': state.name, 'status': status, 'file': file, 'pending': pendingId,
  };

  static MobileDownloadJob? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] is! String || raw['url'] is! String ||
        raw['owner'] is! String || raw['hub'] is! String) return null;
    final saved = MobileDownloadState.values.firstWhere(
      (s) => s.name == raw['state'], orElse: () => MobileDownloadState.interrupted);
    final interrupted = saved == MobileDownloadState.running || saved == MobileDownloadState.queued;
    return MobileDownloadJob(id: raw['id'] as String, url: raw['url'] as String,
      owner: raw['owner'] as String, hub: raw['hub'] as String,
      folderId: raw['folder'] is String ? raw['folder'] as String : null,
      title: raw['title'] is String ? raw['title'] as String : '',
      artist: raw['artist'] is String ? raw['artist'] as String : '',
      cover: raw['cover'] is String ? raw['cover'] as String : '',
      sourceTitle: raw['sourceTitle'] is String ? raw['sourceTitle'] as String : '',
      catalogId: raw['catalogId'] is int ? raw['catalogId'] as int : null,
      state: interrupted ? MobileDownloadState.interrupted : saved,
      status: interrupted ? 'Прервано. Проверьте библиотеку перед повтором.' : '${raw['status'] ?? ''}',
      file: raw['file'] is String ? raw['file'] as String : null,
      pendingId: raw['pending'] is String ? raw['pending'] as String : null);
  }
}

class MobileYoutubeEntry {
  const MobileYoutubeEntry(this.id, this.title, this.channel, this.seconds);
  final String id, title, channel;
  final int seconds;
  String get url => 'https://www.youtube.com/watch?v=$id';

  static MobileYoutubeEntry? fromJson(Object? value) {
    if (value is! Map || value['id'] is! String) return null;
    final id = value['id'] as String;
    if (!RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(id)) return null;
    return MobileYoutubeEntry(id, '${value['title'] ?? id}', '${value['channel'] ?? ''}',
      (value['seconds'] as num?)?.toInt() ?? 0);
  }
}

/// One canonical ID per video, irrespective of tracking/playlist parameters.
String? mobileYoutubeVideoId(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty || uri.port != 443) return null;
  final host = uri.host.toLowerCase(), parts = uri.pathSegments;
  String? id;
  if (host == 'youtu.be' || host == 'www.youtu.be') {
    if (parts.length == 1) id = parts.first;
  } else if (const {'youtube.com', 'www.youtube.com', 'm.youtube.com', 'music.youtube.com'}.contains(host)) {
    if (uri.path == '/watch') id = uri.queryParameters['v'];
    if (parts.length == 2 && const {'shorts','live'}.contains(parts.first)) id = parts[1];
  }
  return id != null && RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(id) ? id : null;
}

bool isMobileYoutubePlaylist(String input) {
  final u = Uri.tryParse(input.trim());
  return u != null && u.scheme == 'https' && u.userInfo.isEmpty && u.port == 443 &&
      const {'youtube.com','www.youtube.com','m.youtube.com','music.youtube.com'}.contains(u.host.toLowerCase()) &&
      u.path == '/playlist' && RegExp(r'^[A-Za-z0-9_-]{1,150}$').hasMatch(u.queryParameters['list'] ?? '');
}
