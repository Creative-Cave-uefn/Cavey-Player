import 'package:cave_player/core/beat_map.dart';
import 'package:cave_player/core/models.dart';
import 'package:cave_player/core/wrapped.dart';
import 'package:cave_player/ui/aura.dart';
import 'package:cave_player/ui/wrapped_view.dart' show wrappedSeason, wrappedYearFor;
import 'package:flutter/material.dart' show Color, HSLColor;
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';

Track tr(String id, String artist, {String album = '', String year = ''}) => Track(
      id: id,
      source: 's',
      title: 'T$id',
      artist: artist,
      album: album,
      albumArtist: '',
      no: null,
      year: year,
      pic: null,
      cover: null,
      modified: '',
      size: 1,
      by: '',
      path: '',
    );

void main() {
  final lib = {
    'a1': tr('a1', 'Alpha', album: 'First', year: '2008'),
    'a2': tr('a2', 'Alpha', album: 'First', year: '2008'),
    'b1': tr('b1', 'Beta', album: 'Second', year: '2010'),
    'c1': tr('c1', 'Gamma', year: '2024'),
  };
  Track? track(String id) => lib[id];
  const min = 60000;

  final me = ListenLog({
    '2025-12-31': {'c1': 50}, // прошлый год не считается
    '2026-01-03': {'b1': 1},
    '2026-02-10': {'a1': 3, 'a2': 1},
    '2026-11-20': {'a1': 2, 'gone': 4},
  }, {
    '2025-12-31': {'c1': 500 * min},
    '2026-01-03': {'b1': 3 * min},
    '2026-02-10': {'a1': 9 * min, 'a2': 4 * min},
    '2026-11-20': {'a1': 6 * min, 'gone': 10 * min},
  });

  test('Итоги года: время, дни, первый трек и топы', () {
    final s = computeWrapped(year: 2026, me: me, track: track, now: DateTime(2026, 12, 2));
    expect(s.totalMs, 32 * min);
    expect(s.minutes, 32);
    expect(s.daysListened, 3);
    expect(s.bestDay, '2026-11-20');
    expect(s.byMonth[0], 3 * min);
    expect(s.byMonth[1], 13 * min);
    expect(s.byMonth[10], 16 * min);
    expect(s.intro?.track.id, 'b1');
    expect(s.introDay, '2026-01-03');
    expect([for (final t in s.topTracks) t.track.id], ['a1', 'a2', 'b1']);
    expect(s.topTracks.first.plays, 5);
    expect(s.topArtists.first.name, 'Alpha');
    expect(s.topArtists.first.ms, 19 * min);
    expect(s.topAlbum?.title, 'First');
    expect(s.topAlbum?.tracksHeard, 2);
    expect(s.uniqueArtists, 2);
    // Alpha — больше половины всего времени
    expect(s.status.id, 'taken');
    expect(s.eraYear, 2008);
    expect(s.listeningAge, 2026 - 2008 + 18);
    expect(s.rank, isNull);
    expect(s.enough, isTrue);
  });

  test('Двойник из компании и место по минутам', () {
    final s = computeWrapped(
      year: 2026,
      me: me,
      others: {
        'twin@x': ListenLog({
          '2026-05-01': {'a1': 1, 'b1': 2}
        }, {
          '2026-05-01': {'a1': 2 * min, 'b1': 1 * min, 'a2': 1 * min}
        }),
        'far@x': ListenLog({
          '2026-05-01': {'c1': 9}
        }, {
          '2026-05-01': {'c1': 90 * min}
        }),
      },
      track: track,
      now: DateTime(2026, 12, 2),
    );
    expect(s.twin?.email, 'twin@x');
    expect(s.twin!.shared, contains('Alpha'));
    expect(s.people, 3);
    expect(s.rank, 2);
    expect(s.topFan, isTrue);
  });

  test('Объединённые дубликаты считаются вместе', () {
    final s = computeWrapped(
      year: 2026,
      me: const ListenLog({
        '2026-03-01': {'old': 2, 'a1': 1}
      }, {}),
      track: track,
      resolve: (id) => id == 'old' ? 'a1' : id,
      now: DateTime(2026, 12, 2),
    );
    expect(s.topTracks.single.plays, 3);
  });

  test('Подписи', () {
    expect(plural(1, 'минута', 'минуты', 'минут'), 'минута');
    expect(plural(3, 'минута', 'минуты', 'минут'), 'минуты');
    expect(plural(11, 'минута', 'минуты', 'минут'), 'минут');
    expect(plural(25, 'минута', 'минуты', 'минут'), 'минут');
    expect(groupDigits(1234567), '1 234 567');
    expect(wrappedDate('2026-03-14'), '14 марта');
  });

  test('Удары находятся там, где громкость резко растёт', () {
    // 20 мс на кадр: фон -30 дБ, каждые 25 кадров (500 мс) — удар -6 дБ
    final db = [for (var i = 0; i < 500; i++) i % 25 == 0 ? -6.0 : -30.0];
    final m = BeatMap.fromEnergyDb(db);
    expect(m.onset[25], greaterThan(0.9));
    expect(m.onset[30], 0);
    expect(m.pulseAt(25 * 20), greaterThan(0.9));
    expect(m.pulseAt(25 * 20 + 60), lessThan(m.pulseAt(25 * 20)));
    expect(m.pulseAt(25 * 20 + 200), 0);
  });

  test('Фон плеера: у каждой зоны свой цвет, а не общее среднее', () {
    // 6×4: слева красный, справа синий, посередине поровну — средний цвет был бы фиолетово-серым
    const w = 6, h = 4;
    final px = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        final red = x < 3;
        px[o] = red ? 220 : 20;
        px[o + 1] = 30;
        px[o + 2] = red ? 30 : 210;
        px[o + 3] = 255;
      }
    }
    final m = meshColorsFromPixels(ByteData.sublistView(px), w, h);
    double hue(Color c) => HSLColor.fromColor(c).hue;
    expect(hue(m.c[0]), anyOf(lessThan(15), greaterThan(345)));
    expect(hue(m.c[3]), anyOf(lessThan(15), greaterThan(345)));
    expect(hue(m.c[2]), closeTo(237, 15));
    expect(hue(m.c[5]), closeTo(237, 15));
  });

  test('Сезон Wrapped и год итогов', () {
    expect(wrappedSeason(DateTime(2026, 12, 2)), isTrue);
    expect(wrappedSeason(DateTime(2027, 1, 15)), isTrue);
    expect(wrappedSeason(DateTime(2027, 1, 16)), isFalse);
    expect(wrappedSeason(DateTime(2027, 6, 1)), isFalse);
    expect(wrappedYearFor(DateTime(2026, 12, 2)), 2026);
    expect(wrappedYearFor(DateTime(2027, 1, 10)), 2026);
  });
}
