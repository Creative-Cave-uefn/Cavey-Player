import 'dart:io';

import 'package:cave_player/core/listen_history.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  var clock = DateTime(2027, 3, 1, 3);
  var end = '';
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('history');
    clock = DateTime(2027, 3, 1, 3);
    end = '';
  });
  tearDown(() => dir.delete(recursive: true));

  ListenHistory open() => ListenHistory(dir, now: () => clock);

  /// Проиграть с секунды [from] по [to]
  void play(ListenHistory h, String id, int opened, int from, int to) {
    void tick(int s, Duration step) => h.tick(
          id: id,
          opened: DateTime(2027, 1, 1, 0, 0, opened),
          pos: Duration(seconds: s),
          step: step,
          lyrics: false,
          takeEnd: () {
            final e = end;
            end = '';
            return e;
          },
          about: () => {'s': 'wave'},
        );
    tick(from, Duration.zero);
    for (var s = from + 1; s <= to; s++) {
      clock = clock.add(const Duration(seconds: 1));
      tick(s, const Duration(seconds: 1));
    }
  }

  test('each listen is a record with its start, length, source and ending', () async {
    final h = open();
    play(h, 'a', 1, 0, 20);
    end = 'skip';
    play(h, 'b', 2, 0, 5);
    end = 'end';
    play(h, 'b', 3, 0, 5); // повтор того же трека — новое прослушивание
    final all = await h.read(2027);
    expect([for (final x in all) (x.track, x.ms, x.end)], [('a', 20000, 'skip'), ('b', 5000, 'end'), ('b', 5000, '')]);
    expect(all.first.local.hour, 3);
    expect(all.first.about['s'], 'wave');
    expect(await h.read(2026), isEmpty);
  });

  test('the same track reopened in place is one listen, a rewind is counted', () async {
    final h = open();
    play(h, 'a', 1, 0, 30);
    play(h, 'a', 2, 30, 40); // обрыв связи: открыт заново на том же месте
    play(h, 'a', 2, 5, 10); // отмотали назад
    final x = (await h.read(2027)).single;
    expect((x.ms, x.rewinds), (45000, 1));
  });

  test('app killed while playing: the listen is recovered once', () async {
    final h = open();
    play(h, 'a', 1, 0, 20);
    await h.flush();
    final again = open()..recover();
    expect((await again.read(2027)).single.ms, 20000);
    final third = open()..recover();
    expect((await third.read(2027)).length, 1);
  });

  test('a torn line does not spoil the next one', () async {
    await File('${dir.path}/2027-03.jsonl').writeAsString('\n{"t":17');
    final h = open();
    play(h, 'a', 1, 0, 3);
    h.stop('');
    expect((await h.read(2027)).single.track, 'a');
  });
}
