import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_player/core/amll_lyrics.dart';
import 'package:cave_player/core/models.dart';

final track = Track(id: 'id', source: 's', title: 'Song', artist: 'Artist',
    album: 'Album', albumArtist: '', no: null, year: '', pic: null,
    cover: null, modified: '', size: 0, by: '', path: '');
const ttml = '<tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body>'
    '<p begin="1s" end="3s"><span begin="1s" end="2s">One</span> '
    '<span begin="2s" end="3s">two</span>'
    '<span ttm:role="x-bg" begin="2s" end="3s">backing</span></p></body></tt>';

http.Response ok(Map data) => http.Response(jsonEncode({'status': 200, 'data': data}), 200);

Map item(int id, String album, {String title = 'Song'}) => {
  'id': id, 'musicNames': [title], 'artistNames': ['Artist'], 'albumNames': [album],
};

void main() {
  test('AMLL selects exact metadata and album, preserves timed words', () async {
    final client = MockClient((req) async {
      expect(req.url.host, 'api.amll.dev');
      if (req.url.path == '/v1/lyrics/search') {
        expect(req.url.queryParameters['musicName'], 'Song');
        expect(req.url.queryParameters['artistName'], 'Artist');
        return ok({'items': [item(1, 'Album', title: 'Song Live'), item(2, 'Other'), item(3, 'Album')]});
      }
      expect(req.url.path, '/v1/lyrics/get');
      expect(req.url.queryParameters['id'], '3');
      return ok({...item(3, 'Album'), 'lyrics': ttml});
    });
    final result = await AmllLyrics(client).fetch(track, const Duration(seconds: 10));
    expect(result?.lyrics.origin, 'amll');
    expect(result?.lyrics.lines.length, 2);
    expect(result?.lyrics.lines.first.text, 'One two');
    expect(result?.lyrics.lines.first.words?.length, 2);
    expect(result?.lyrics.lines.first.words?.last.start, const Duration(seconds: 2));
    expect(result?.lyrics.lines.last.background, isTrue);
    expect(result?.lyrics.activeIndicesAt(const Duration(milliseconds: 2500)), {0, 1});
    expect(result?.ttml, ttml);
  });

  test('AMLL rejects a different title without requesting its lyrics', () async {
    final client = MockClient((req) async {
      expect(req.url.path, '/v1/lyrics/search');
      return ok({'items': [item(1, 'Album', title: 'Song Live')]});
    });
    expect(await AmllLyrics(client).fetch(track, Duration.zero), isNull);
  });

  test('AMLL rejects timed lyrics extending past audio', () async {
    final client = MockClient((req) async => req.url.path == '/v1/lyrics/search'
        ? ok({'items': [item(1, 'Album')]})
        : ok({...item(1, 'Album'), 'lyrics': ttml.replaceAll('3s', '30s')}));
    expect(await AmllLyrics(client).fetch(track, const Duration(seconds: 5)), isNull);
  });

  test('AMLL transient HTTP failure is not a cache miss', () async {
    final client = MockClient((req) async => http.Response('', 429));
    final api = AmllLyrics(client);
    await expectLater(api.fetch(track, Duration.zero), throwsStateError);
    await expectLater(api.fetch(track, Duration.zero), throwsStateError);
  });
}
