import 'package:flutter_test/flutter_test.dart';
import 'package:cave_player/core/extra_lyrics.dart';
import 'package:cave_player/core/models.dart';

final track = Track(id: 'id', source: 's', title: 'Song', artist: 'Artist',
    album: 'Album', albumArtist: '', no: null, year: '', pic: null,
    cover: null, modified: '', size: 0, by: '', path: '');
void main() {
  test('QRC reads XML with absolute native timings and preserves spacing', () {
    final ly = ExtraLyrics.parseQrc('<QrcInfos><LyricInfo LyricContent="[1000,2000]One (1000,500)two(1800,800)"/></QrcInfos>')!;
    expect(ly.lines.single.text, 'One two');
    expect(ly.lines.single.words!.last.start.inMilliseconds, 1800);
    expect(ly.lines.single.words!.last.end.inMilliseconds, 2600);
    expect(ly.lines.single.words!.last.from, 4);
  });
  test('LiriQo chooses native timing and preserves provider', () {
    final result = ExtraLyrics.parseLiriqo({
      'metadata': {'title': 'Song', 'artist': 'Artist', 'duration': 10},
      'tracks': [
        {'provider': 'lrclib', 'timed': [{'text': 'One two', 'start': 1000}]},
        {'provider': 'netease', 'upstreamProvider': 'NetEase Cloud Music', 'timed': [
          {'text': 'One two', 'start': 1000, 'words': [
            {'text': 'One ', 'start': 1000, 'end': 1400},
            {'text': 'two', 'start': 1600, 'end': 2200}
          ]}
        ]}
      ]
    }, track, const Duration(seconds: 10))!;
    expect(result.lyrics.origin, 'liriqo:NetEase Cloud Music');
    expect(result.lyrics.lines.single.words!.last.start.inMilliseconds, 1600);
    expect(ExtraLyrics.fromCache(result.cache, const Duration(seconds: 10))!.lyrics.origin, result.lyrics.origin);
  });
  test('cleans credits and vocalist heading but keeps words and concurrent ends', () {
    final result = ExtraLyrics.fromCache({'provider': 'liriqo', 'track': {
      'provider': 'qq', 'timed': [
        {'text': 'Lyrics by : A', 'start': 0, 'end': 100},
        {'text': 'Joji :', 'start': 100, 'end': 200},
        {'text': 'Hello', 'start': 1000, 'end': 4000, 'words': [
          {'text': 'Hello', 'start': 1000, 'end': 4000}]},
        {'text': 'Echo', 'start': 2000, 'end': 3500, 'isBackground': true},
        {'text': 'Why?', 'start': 5000}
      ]
    }}, const Duration(seconds: 10))!;
    final ly = result.lyrics;
    expect(ly.lines.map((l) => l.text), ['Hello', 'Echo', 'Why?']);
    expect(ly.lines.first.speaker, 'Joji');
    expect(ly.lines.first.words!.single.end.inMilliseconds, 4000);
    expect(ly.lines[1].background, isTrue);
    expect(ly.activeIndicesAt(const Duration(milliseconds: 2500)), {0, 1});
    expect(ly.activeIndicesAt(const Duration(milliseconds: 3500)), {0});
    expect(ly.activeIndicesAt(const Duration(milliseconds: 4500)), isEmpty);
  });
  test('rejects mismatched recording duration', () {
    expect(ExtraLyrics.parseLiriqo({'metadata': {'title': 'Song', 'artist': 'Artist', 'duration': 50}}, track, const Duration(seconds: 10)), isNull);
  });
  test('incomplete word timing remains line-only', () {
    final result = ExtraLyrics.fromCache({'provider': 'liriqo', 'track': {
      'provider': 'netease', 'timed': [{'text': 'One two', 'start': 1000,
      'words': [{'text': 'One', 'start': 1000, 'end': 1500}]}]
    }}, const Duration(seconds: 10))!;
    expect(result.lyrics.lines.single.words, isNull);
    expect(ExtraLyrics.quality(result.lyrics), 2);
  });
  test('rejects timing beyond track duration', () {
    expect(ExtraLyrics.fromCache({'provider': 'qq', 'raw': '[9000,5000]word(9000,5000)'}, const Duration(seconds: 5)), isNull);
  });
}
