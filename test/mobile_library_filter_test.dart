import 'package:cave_player/core/models.dart';
import 'package:cave_player/core/track_tags.dart';
import 'package:cave_player/mobile/mobile_library_filter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final tracks = [
    Track.fromJson('a', {'t': 'Morning', 'a': 'Alice', 'al': 'Sky', 'y': '2024', 'ca': '2024-01-01'}),
    Track.fromJson('b', {'t': 'Night', 'a': 'Bob', 'al': 'Stars', 'y': '2025', 'ca': '2025-01-01'}),
    Track.fromJson('c', {'t': 'Night', 'a': 'Alice', 'al': 'Sky', 'y': '2025', 'ca': '2025-02-01'}),
  ];
  final book = TagBook('me', {'tg:g1': 'focus', 'tg:g2': 'quiet', 'tt:a': 'g1:1', 'tt:c': 'g1:1,g2:2'}, (id) => id);
  List<String> ids(List<Track> tracks) => tracks.map((t) => t.id).toList();

  test('text, artist, year and personal tags combine', () {
    expect(ids(filterMobileTracks(tracks, tags: book, query: 'night #focus', artist: 'alice', year: '2025')), ['c']);
    expect(ids(filterMobileTracks(tracks, tags: book, query: '#focus -#quiet')), ['a']);
    expect(ids(filterMobileTracks(tracks, tags: book, query: '#quiet|#focus')), ['c', 'a']);
    expect(ids(filterMobileTracks(tracks, tags: book, likedOnly: true, isLiked: (id) => id == 'b')), ['b']);
  });
  test('sort is deterministic and reversible', () {
    expect(ids(filterMobileTracks(tracks, tags: book)), ['c','b','a']);
    expect(ids(filterMobileTracks(tracks, tags: book, reverse: true)), ['a','b','c']);
    expect(ids(filterMobileTracks(tracks, tags: book, sort: MobileTrackSort.title)), ['a','b','c']);
  });
  test('collection order and favourite addition times are respected', () {
    final ordered = [tracks[1], tracks[0], tracks[2]];
    expect(ids(filterMobileTracks(ordered, tags: book, preserveOrder: true)), ['b', 'a', 'c']);
    expect(ids(filterMobileTracks(ordered, tags: book, preserveOrder: true, reverse: true)), ['c', 'a', 'b']);
    expect(ids(filterMobileTracks(tracks, tags: book, addedAt: (t) => {'a': 12, 'b': 9, 'c': 1}[t.id]!)), ['a', 'b', 'c']);
  });
}
