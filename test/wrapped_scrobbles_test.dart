import 'package:flutter_test/flutter_test.dart';
import 'package:cave_player/core/models.dart';
import 'package:cave_player/core/wrapped.dart';

void main() {
  Track mk(String id, String artist, String title, {int ms = 180000}) =>
      Track.fromJson(id, {'t': title, 'a': artist})..durationMs = ms;

  group('mergeScrobbles', () {
    test('совпавший с библиотекой скроббл складывается с локальными прослушиваниями', () {
      final lib = {'t1': mk('t1', 'Boards of Canada', 'Roygbiv', ms: 120000)};
      final base = ListenLog(
        {'2027-03-01': {'t1': 2}},
        {'2027-03-01': {'t1': 240000}},
      );
      final match = buildLibMatch(lib, const <String>{}, (id) => id);
      final m = mergeScrobbles(
        base: base,
        scrobbles: [(artist: 'Boards of Canada', title: 'Roygbiv', album: '', uts: _uts(2027, 3, 2))],
        match: match,
        libTrack: (id) => lib[id],
      );
      // скроббл ушёл на тот же id, синтетических треков нет
      expect(m.synthetic, isEmpty);
      expect(m.log.plays['2027-03-02']!['t1'], 1);
      expect(m.log.time['2027-03-02']!['t1'], 120000); // длительность из библиотеки
      // локальные данные не потеряны
      expect(m.log.plays['2027-03-01']!['t1'], 2);
    });

    test('несовпавший скроббл даёт синтетический трек и всё равно считается', () {
      final match = buildLibMatch(const <String, Track>{}, const <String>{}, (id) => id);
      final m = mergeScrobbles(
        base: const ListenLog({}, {}),
        scrobbles: [
          (artist: 'Aphex Twin', title: 'Xtal', album: 'SAW 85-92', uts: _uts(2027, 1, 5)),
          (artist: 'Aphex Twin', title: 'Xtal', album: 'SAW 85-92', uts: _uts(2027, 1, 6)),
        ],
        match: match,
        libTrack: (_) => null,
        defaultMs: 200000,
      );
      expect(m.synthetic.length, 1);
      final id = m.synthetic.keys.first;
      expect(m.synthetic[id]!.title, 'Xtal');
      expect(m.synthetic[id]!.artist, 'Aphex Twin');
      expect(m.log.plays['2027-01-05']![id], 1);
      expect(m.log.plays['2027-01-06']![id], 1);
      expect(m.log.time['2027-01-05']![id], 200000);
    });
  });

  group('computeWrappedWith', () {
    test('скроббли Spotify попадают в итоги 2027 — минуты и исполнители', () {
      final scrobbles = <ScrobbleInput>[
        for (var d = 1; d <= 10; d++)
          (artist: 'Burial', title: 'Archangel', album: 'Untrue', uts: _uts(2027, 2, d)),
      ];
      final stats = computeWrappedWith(
        year: 2027,
        me: const ListenLog({}, {}),
        libTrack: (_) => null,
        resolve: (id) => id,
        scrobbles: scrobbles,
      );
      expect(stats.year, 2027);
      expect(stats.totalPlays, 10);
      expect(stats.totalMs, greaterThan(0));
      expect(stats.topArtists.first.name, 'Burial');
      expect(stats.topTracks.first.track.title, 'Archangel');
    });

    test('без скробблов ведёт себя как обычный computeWrapped', () {
      final me = ListenLog(
        {'2027-05-01': {'x': 3}},
        {'2027-05-01': {'x': 600000}},
      );
      final lib = {'x': mk('x', 'Four Tet', 'Angel Echoes')};
      final a = computeWrappedWith(
        year: 2027, me: me, libTrack: (id) => lib[id], resolve: (id) => id,
      );
      final b = computeWrapped(
        year: 2027, me: me, track: (id) => lib[id], resolve: (id) => id,
      );
      expect(a.totalPlays, b.totalPlays);
      expect(a.totalMs, b.totalMs);
    });
  });
}

int _uts(int y, int m, int d) => DateTime(y, m, d, 12).millisecondsSinceEpoch ~/ 1000;
