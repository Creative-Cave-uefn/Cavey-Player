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
}
