import 'dart:async';

import 'package:cave_player/core/deezer_mobile_download.dart';
import 'package:cave_player/mobile/mobile_download_job.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('canonical video IDs deduplicate URL variants', () {
    expect(mobileYoutubeVideoId('https://youtu.be/abc123?si=xyz'), 'abc123');
    expect(mobileYoutubeVideoId('https://music.youtube.com/watch?v=abc123&list=PLabc'), 'abc123');
    expect(mobileYoutubeVideoId('https://www.youtube.com/shorts/abc123'), 'abc123');
    expect(mobileYoutubeVideoId('https://www.youtube.com:444/watch?v=abc123'), isNull);
    expect(mobileYoutubeVideoId('https://youtu.be/abc123/other'), isNull);
    expect(isMobileYoutubePlaylist('https://www.youtube.com/playlist?list=PLabc'), isTrue);
    expect(isMobileYoutubePlaylist('https://evil.youtube.com/playlist?list=PLabc'), isFalse);
  });
  test('running and queued jobs restore as interrupted, retaining the file', () {
    final original = MobileDownloadJob(id: '1', url: 'https://youtu.be/abc123',
      owner: 'owner', hub: 'hub', folderId: 'folder', file: '/music/YouTube/download_1/song.m4a',
      state: MobileDownloadState.running);
    final restored = MobileDownloadJob.fromJson(original.toJson())!;
    expect(restored.state, MobileDownloadState.interrupted);
    expect(restored.retryable, isTrue);
    expect(restored.file, original.file);
    expect(restored.folderId, 'folder');
    expect(restored.owner, 'owner');
    original.state = MobileDownloadState.queued;
    expect(MobileDownloadJob.fromJson(original.toJson())!.state, MobileDownloadState.interrupted);
  });
  test('Drive handoff persists without scheduling a duplicate upload', () {
    final original = MobileDownloadJob(id: '1', url: 'https://youtu.be/abc123', owner: 'o', hub: 'h',
      state: MobileDownloadState.deferred, pendingId: 'pending-id');
    final restored = MobileDownloadJob.fromJson(original.toJson())!;
    expect(restored.terminal, isTrue);
    expect(restored.retryable, isFalse);
    expect(restored.pendingId, 'pending-id');
    expect(MobileDownloadJob.fromJson({'url': 'bad'}), isNull);
  });
  test('native download gate serializes providers and releases on failure', () async {
    final release = Completer<void>();
    final started = Completer<void>();
    final calls = <String>[];
    final first = MobileDownloadGate.run<void>(() async {
      calls.add('youtube');
      started.complete();
      await release.future;
      throw StateError('native error');
    });
    final failed = expectLater(first, throwsStateError);
    final second = MobileDownloadGate.run<int>(() async {
      calls.add('deezer');
      return 42;
    });
    await started.future;
    expect(calls, ['youtube']);
    release.complete();
    await failed;
    expect(await second, 42);
    expect(calls, ['youtube', 'deezer']);
  });

  test('catalog metadata survives YouTube queue serialization', () {
    final job = MobileDownloadJob(id: '1', url: 'https://youtu.be/abc123',
      owner: 'o', hub: 'h', title: 'Catalog song', artist: 'Artist',
      cover: 'https://example.com/cover.jpg', catalogId: 123, sourceTitle: 'Video title');
    final restored = MobileDownloadJob.fromJson(job.toJson())!;
    expect(restored.title, job.title);
    expect(restored.artist, job.artist);
    expect(restored.cover, job.cover);
    expect(restored.catalogId, 123);
    expect(restored.sourceTitle, 'Video title');
    final legacy = MobileDownloadJob.fromJson({'id':'old','url':job.url,'owner':'o','hub':'h'})!;
    expect(legacy.cover, isEmpty);
    expect(legacy.catalogId, isNull);
  });

  test('Deezer restores metadata, checkpoint and original destination', () {
    final job = MobileDeezerJob(id: 'dz', trackId: 1, title: 'Song', artist: 'Artist',
      cover: 'https://example.com/cover.jpg', owner: 'o', hub: 'h', folderId: 'folder',
      state: MobileDeezerState.running, file: '/music/Deezer/download_dz/deezer-task/song.mp3');
    final restored = MobileDeezerJob.fromJson(job.toJson())!;
    expect(restored.state, MobileDeezerState.interrupted);
    expect(restored.retryable, isTrue);
    expect(restored.cover, job.cover);
    expect(restored.artist, job.artist);
    expect(restored.owner, 'o');
    expect(restored.hub, 'h');
    expect(restored.folderId, 'folder');
    expect(restored.file, job.file);
    job.state = MobileDeezerState.queued;
    expect(MobileDeezerJob.fromJson(job.toJson())!.state, MobileDeezerState.interrupted);
    job.state = MobileDeezerState.deferred;
    job.pendingId = 'drive';
    final deferred = MobileDeezerJob.fromJson(job.toJson())!;
    expect(deferred.terminal, isTrue);
    expect(deferred.retryable, isFalse);
    expect(deferred.pendingId, 'drive');
  });

  test('legacy Deezer records require explicit retry and never invent a folder', () {
    final job = MobileDeezerJob.fromJson({'id':'old','tid':123,'title':'Song','artist':'Artist','state':'queued'})!;
    expect(job.state, MobileDeezerState.interrupted);
    expect(job.owner, isNull);
    expect(job.folderId, isNull);
    expect(job.cover, isEmpty);
  });

}
