import 'dart:convert';
import 'dart:io';

import 'package:cave_player/core/lastfm_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  Map api(int uts, String artist, String track, {String album = '', bool nowPlaying = false}) => {
        'artist': {'name': artist},
        'name': track,
        'album': {'#text': album},
        if (!nowPlaying) 'date': {'uts': '$uts'},
        if (nowPlaying) '@attr': {'nowplaying': 'true'},
      };

  test('разбор ответа: «сейчас играет» и записи без даты пропускаются, имя и альбом читаются', () {
    expect(Scrobble.fromApi(api(1700000000, 'NF', 'Paralyzed', album: 'Perception'))!.artist, 'NF');
    expect(Scrobble.fromApi(api(0, 'A', 'B', nowPlaying: true)), isNull);
    // без extended исполнитель лежит в «#text»
    expect(Scrobble.fromApi({'artist': {'#text': 'X'}, 'name': 'Y', 'date': {'uts': '5'}})!.artist, 'X');
    expect(Scrobble.fromApi({'name': 'Y'}), isNull);
  });

  /// Сервер Last.fm с [all] скробблами (новые первыми), постранично по [perPage]
  MockClient server(List<Map> all, {int perPage = 200, List<int>? pagesAsked, List<int>? fromAsked}) =>
      MockClient((r) async {
        final from = int.parse(r.url.queryParameters['from']!);
        final page = int.parse(r.url.queryParameters['page']!);
        pagesAsked?.add(page);
        if (page == 1) fromAsked?.add(from);
        final matched = all.where((m) => int.parse('${(m['date'] as Map)['uts']}') >= from).toList();
        final pages = (matched.length / perPage).ceil().clamp(1, 1 << 30);
        final slice = matched.skip((page - 1) * perPage).take(perPage).toList();
        return http.Response(jsonEncode({'recenttracks': {'track': slice, '@attr': {'totalPages': '$pages', 'page': '$page'}}}), 200,
            headers: {'content-type': 'application/json'});
      });

  Future<Directory> dir() => Directory.systemTemp.createTemp('lastfm');

  LastfmSync make(Directory d, http.Client c, {required int Function() cursor, required void Function(int) setCursor, String user = 'me'}) =>
      LastfmSync(dir: d, user: () => user, cursor: cursor, saveCursor: (v) async => setCursor(v), client: c, gap: Duration.zero);

  test('берёт только новое: курсор двигается, второй проход запрашивает from = последнее + 1, дублей нет', () async {
    final d = await dir();
    addTearDown(() => d.delete(recursive: true));
    var cur = 0;
    final from = <int>[];
    final all = [api(300, 'C', 'c'), api(200, 'B', 'b'), api(100, 'A', 'a')]; // новые первыми
    final sync = make(d, server(all, fromAsked: from), cursor: () => cur, setCursor: (v) => cur = v);
    await sync.syncNow();
    expect(cur, 300);
    expect((await sync.read()).map((s) => s.track), ['a', 'b', 'c']); // по времени

    all.insert(0, api(400, 'D', 'd'));
    await sync.syncNow();
    expect(from, [1, 301]); // второй проход — с 301
    expect(cur, 400);
    expect((await sync.read()).length, 4); // c/b/a не задвоились
  });

  test('многостраничная выдача собирается целиком', () async {
    final d = await dir();
    addTearDown(() => d.delete(recursive: true));
    var cur = 0;
    final all = [for (var i = 250; i >= 1; i--) api(i, 'Artist $i', 'Track $i')];
    final pages = <int>[];
    final sync = make(d, server(all, perPage: 100, pagesAsked: pages), cursor: () => cur, setCursor: (v) => cur = v);
    await sync.syncNow();
    expect(pages, [1, 2, 3]);
    expect((await sync.read()).length, 250);
    expect(cur, 250);
  });

  test('нет сети: курсор не двигается, падения нет, данные целы', () async {
    final d = await dir();
    addTearDown(() => d.delete(recursive: true));
    var cur = 0;
    final good = make(d, server([api(100, 'A', 'a')]), cursor: () => cur, setCursor: (v) => cur = v);
    await good.syncNow();
    expect(cur, 100);
    final off = make(d, MockClient((_) async => throw const SocketException('нет сети')), cursor: () => cur, setCursor: (v) => cur = v);
    await off.syncNow();
    expect(cur, 100); // не сдвинулся
    expect((await off.read()).single.track, 'a'); // накопленное на месте
  });

  test('итоги считаются по нужному году; оборванная строка в файле не ломает чтение', () async {
    final d = await dir();
    addTearDown(() => d.delete(recursive: true));
    final year = DateTime(DateTime.now().year, 6, 1).millisecondsSinceEpoch ~/ 1000;
    final old = DateTime(2000, 6, 1).millisecondsSinceEpoch ~/ 1000;
    var cur = 0;
    final sync = make(d, server([api(year, 'A', 'now'), api(old, 'B', 'old')]), cursor: () => cur, setCursor: (v) => cur = v);
    await sync.syncNow();
    await File('${d.path}/scrobbles.jsonl').writeAsString('\n{"t":123', mode: FileMode.append);
    expect((await sync.read()).map((s) => s.track).toSet(), {'now', 'old'});
    expect((await sync.yearScrobbles(DateTime.now().year)).map((s) => s.track), ['now']);
  });
}
