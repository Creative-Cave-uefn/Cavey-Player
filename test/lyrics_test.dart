import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_player/core/lyrics.dart';
import 'package:cave_player/core/models.dart';

Track track(String title, String artist, [String album = '']) => Track(
      id: 'id',
      source: 's',
      title: title,
      artist: artist,
      album: album,
      albumArtist: '',
      no: null,
      year: '',
      pic: null,
      cover: null,
      modified: '',
      size: 0,
      by: '',
      path: '',
    );

void main() {
  group('разбор LRC', () {
    test('строки сортируются, индекс по позиции', () {
      final ly = Lyrics.fromLrclib({
        'syncedLyrics': '[ar:Кто-то]\n[00:10.00]Вторая\n[00:05.50]Первая\n[01:02.3]Третья',
      })!;
      expect(ly.synced, isTrue);
      expect(ly.lines.map((l) => l.text), ['Первая', 'Вторая', 'Третья']);
      expect(ly.indexAt(const Duration(seconds: 1)), -1);
      expect(ly.indexAt(const Duration(seconds: 6)), 0);
      expect(ly.indexAt(const Duration(seconds: 10)), 1);
      expect(ly.indexAt(const Duration(minutes: 5)), 2);
    });

    test('учитывается [offset:]', () {
      final ly = Lyrics.fromLrclib({'syncedLyrics': '[offset:+500]\n[00:10.00]Строка'})!;
      expect(ly.lines.single.at, const Duration(milliseconds: 9500));
    });

    test('без синхронного — обычный текст', () {
      final ly = Lyrics.fromLrclib({'syncedLyrics': '', 'plainLyrics': 'Раз\nДва'})!;
      expect(ly.synced, isFalse);
      expect(ly.lines.length, 2);
    });
  });

  group('выбор версии', () {
    final long = {'duration': 245.0, 'syncedLyrics': '[00:01.00]a', 'id': 1};
    final closePlain = {'duration': 200.0, 'plainLyrics': 'a', 'id': 2};
    final closeSynced = {'duration': 202.0, 'syncedLyrics': '[00:01.00]a', 'id': 3};
    final empty = {'duration': 200.0, 'id': 4};

    test('близкий по длительности синхронный важнее точного обычного', () {
      expect(LyricsService.pickBest([long, closePlain, closeSynced], const Duration(seconds: 200))?['id'], 3);
    });

    test('слишком разная длительность — не подходит', () {
      expect(LyricsService.pickBest([long], const Duration(seconds: 200)), isNull);
    });

    test('без текста не выбираем', () {
      expect(LyricsService.pickBest([empty], const Duration(seconds: 200)), isNull);
    });

    test('длительность неизвестна — берём синхронный', () {
      expect(LyricsService.pickBest([closePlain, closeSynced], Duration.zero)?['id'], 3);
    });
  });

  group('очистка запроса', () {
    test('название', () {
      expect(LyricsService.cleanTitle('Song (Official Video)'), 'Song');
      expect(LyricsService.cleanTitle('Песня [Клип]'), 'Песня');
      expect(LyricsService.cleanTitle('Song (feat. X) [HD]'), 'Song');
      expect(LyricsService.cleanTitle('Song - 2011 Remaster'), 'Song');
      expect(LyricsService.cleanTitle('Song feat. Somebody'), 'Song');
      expect(LyricsService.cleanTitle('Song (Live)'), 'Song (Live)');
      expect(LyricsService.cleanTitle('(Official Video)'), '(Official Video)');
    });

    test('исполнитель', () {
      expect(LyricsService.firstArtist('A, B'), 'A');
      expect(LyricsService.firstArtist('A feat. B'), 'A');
      expect(LyricsService.firstArtist('A & B'), 'A');
      expect(LyricsService.firstArtist('A x B'), 'A');
      expect(LyricsService.firstArtist('Malcolm X'), 'Malcolm X');
    });

    test('ключ кэша меняется после правки названия', () {
      expect(LyricsService.keyFor(track('A', 'B')), isNot(LyricsService.keyFor(track('A2', 'B'))));
      expect(LyricsService.keyFor(track('A', 'B')), LyricsService.keyFor(track(' a ', 'b')));
    });
  });

  group('сервис текстов', () {
    test('сообщает, когда текст появился, и отдаёт его из памяти', () async {
      final dir = await Directory.systemTemp.createTemp('lyrics');
      final service = LyricsService(dir);
      final t = track('Песня', 'Группа');
      File('${dir.path}${Platform.pathSeparator}${LyricsService.keyFor(t)}.json')
          .writeAsStringSync(jsonEncode({'syncedLyrics': '[00:01.00]Раз',
            'qualityRetryAfter': DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
            'qualityDurationMs': 100000}));
      var calls = 0;
      service.addListener(() => calls++);
      expect(service.known(t), isFalse);
      final f = service.forTrack(t, const Duration(seconds: 100));
      expect(service.loading(t), isTrue);
      final ly = await f;
      expect(ly?.lines.single.text, 'Раз');
      expect(service.known(t), isTrue);
      expect(service.loading(t), isFalse);
      expect(service.cached(t)?.synced, isTrue);
      expect(calls, greaterThanOrEqualTo(2)); // начал искать и нашёл
      await dir.delete(recursive: true);
    });
  });
  test('Cached AMLL TTML preserves source and word timing', () async {
    final dir = await Directory.systemTemp.createTemp('amll-cache');
    try {
      final service = LyricsService(dir);
      final t = track('Example', 'Artist', 'Album');
      const xml = '<tt><body><p begin="1s" end="3s"><span begin="1s" end="2s">a</span> <span begin="2s" end="3s">b</span></p></body></tt>';
      final file = File([dir.path, LyricsService.keyFor(t) + '.json'].join(Platform.pathSeparator));
      await file.writeAsString(jsonEncode({'amllTtml': xml}));
      final result = await service.forTrack(t, const Duration(seconds: 100));
      expect(result?.origin, 'amll');
      expect(result?.lines.single.text, 'a b');
      expect(result?.lines.single.words?.last.start.inSeconds, 2);
    } finally { await dir.delete(recursive: true); }
  });

  test('Cached Better Lyrics TTML preserves syllable timing', () async {
    final dir = await Directory.systemTemp.createTemp('better-cache');
    try {
      final service = LyricsService(dir);
      final t = track('Example', 'Artist', 'Album');
      const xml = '<tt><body><p begin="0:01" end="0:03"><span begin="0:01" end="0:02">a</span> <span begin="0:02" end="0:03">b</span></p></body></tt>';
      await File('${dir.path}/${LyricsService.keyFor(t)}.json').writeAsString(jsonEncode({'betterLyrics': xml}));
      final result = await service.forTrack(t, const Duration(seconds: 100));
      expect(result?.origin, 'betterlyrics');
      expect(result?.lines.single.text, 'a b');
      expect(result?.lines.single.words?.last.start.inSeconds, 2);
    } finally { await dir.delete(recursive: true); }
  });

  test('legacy line cache is displayed then upgraded automatically', () async {
    final dir = await Directory.systemTemp.createTemp('lyrics-upgrade');
    final t = track('Example', 'Artist', 'Album');
    final client = MockClient((req) async {
      if (req.url.host == 'api.betterlyrics.org') {
        return http.Response(jsonEncode({'ttml':
          '<tt><body><p begin="1s" end="3s"><span begin="1s" end="3s">New</span></p></body></tt>'}), 200);
      }
      return http.Response('{}', 404);
    });
    try {
      final service = LyricsService(dir, client: client);
      await File('${dir.path}/${LyricsService.keyFor(t)}.json')
          .writeAsString(jsonEncode({'syncedLyrics': '[00:01.00]Old'}));
      final seen = <String>[];
      service.addListener(() {
        final text = service.cached(t)?.lines.firstOrNull?.text;
        if (text != null) seen.add(text);
      });
      final result = await service.forTrack(t, const Duration(seconds: 10));
      expect(seen, contains('Old'));
      expect(result?.lines.single.text, 'New');
      expect(result?.lines.single.words, isNotEmpty);
      expect(service.cached(t)?.lines.single.text, 'New');
    } finally { client.close(); await dir.delete(recursive: true); }
  });

  test('line-only Better Lyrics does not block higher-quality LiriQo', () async {
    final dir = await Directory.systemTemp.createTemp('lyrics-provider-upgrade');
    final t = track('Example', 'Artist', 'Album');
    final client = MockClient((req) async {
      if (req.url.host == 'api.betterlyrics.org' && req.url.path == '/getLyrics') {
        return http.Response(jsonEncode({'ttml':
          '<tt><body><p begin="1s" end="3s">Old</p></body></tt>'}), 200);
      }
      if (req.url.host == 'api.liriqo-alfarrizi.my.id') {
        expect(req.url.queryParameters.containsKey('fast'), isFalse);
        return http.Response(jsonEncode({
          'metadata': {'title': 'Example', 'artist': 'Artist', 'duration': 10},
          'primary': {'provider': 'qq', 'timed': [
            {'text': 'New', 'start': 1000, 'end': 3000, 'words': [
              {'text': 'New', 'start': 1000, 'end': 3000}]}]}
        }), 200);
      }
      return http.Response('{}', 404);
    });
    try {
      final service = LyricsService(dir, client: client);
      final result = await service.forTrack(t, const Duration(seconds: 10));
      expect(result?.lines.single.text, 'New');
      expect(result?.lines.single.words, isNotEmpty);
    } finally { client.close(); await dir.delete(recursive: true); }
  });

  test('Joji credits, compact headings and inline names are removed without shifting timing', () {
    final source = Lyrics([
      const LyricLine(Duration.zero, 'Lyrics by: Author'),
      const LyricLine(Duration(milliseconds: 100), 'Joji:'),
      const LyricLine(Duration(seconds: 1), 'Joji : Hello', [
        KWord(0, 4, Duration(seconds: 1), Duration(milliseconds: 1200)),
        KWord(7, 12, Duration(milliseconds: 1200), Duration(seconds: 2)),
      ]),
      const LyricLine(Duration(seconds: 3), 'Listen: I am here'),
      const LyricLine(Duration(seconds: 4), '[Joji]'),
      const LyricLine(Duration(seconds: 5), 'Next'),
    ], synced: true, origin: 'betterlyrics');
    final cleaned = source.withoutCredits(['Joji']);
    expect(cleaned.lines.map((l) => l.text), ['Hello', 'Listen: I am here', 'Next']);
    expect(cleaned.lines.first.speaker, 'Joji');
    expect(cleaned.lines.first.words!.single.from, 0);
    expect(cleaned.lines.first.words!.single.to, 5);
    expect(cleaned.lines.first.words!.single.start, const Duration(milliseconds: 1200));
    expect(source.lines.length, 6);
  });

  test('technical metadata and section headings are not vocal lines', () {
    final source=Lyrics([
      const LyricLine(Duration.zero,'[ar:Joji]'),
      const LyricLine(Duration.zero,'作詞：Writer'),
      const LyricLine(Duration.zero,'Artist: Joji'),
      const LyricLine(Duration.zero,'Lyrics by Writer'),
      const LyricLine(Duration(seconds:1),'[Verse 1: Joji]'),
      const LyricLine(Duration(seconds:2),'Listen: I am here',[
        KWord(0,6,Duration(seconds:2),Duration(seconds:3)),
      ]),
      const LyricLine(Duration(seconds:3),'(I am here)'),
    ],synced:true);
    final clean=source.withoutCredits(['Joji']);
    expect(clean.lines.map((l)=>l.text),['Listen: I am here','(I am here)']);
    expect(clean.lines.first.words!.single.start,const Duration(seconds:2));
    expect(identical(clean.withoutCredits(['Joji']),clean),isTrue);
  });

  test('old cached TTML is cleaned on first display, no manual refresh needed', () async {
    final dir = await Directory.systemTemp.createTemp('lyrics-credits-cache');
    final t = track('Example', 'Joji', 'Album');
    final client = MockClient((req) async => throw StateError('cached text must not fetch'));
    try {
      final service = LyricsService(dir, client: client);
      final file = File('${dir.path}/${LyricsService.keyFor(t)}.json');
      await file.writeAsString(jsonEncode({'betterLyrics':
        '<tt><body><p begin="0s" end="1s">Composed by: Writer</p>'
        '<p begin="1s" end="2s">Joji:</p>'
        '<p begin="2s" end="4s">Joji : <span begin="2s" end="4s">Hello</span></p>'
        '</body></tt>'}));
      final result = await service.forTrack(t, const Duration(seconds: 10));
      expect(result?.lines.single.text, 'Hello');
      expect(result?.lines.single.words?.single.from, 0);
      expect(result?.lines.single.words?.single.end.inSeconds, 4);
      expect(await file.readAsString(), contains('Composed by'));
    } finally { client.close(); await dir.delete(recursive: true); }
  });

}
