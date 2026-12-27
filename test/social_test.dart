import 'package:cave_player/core/social.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> status(DateTime updated, {bool playing = true, String? v}) => {
      'email': 'a@x.com',
      'name': 'A',
      'updated': updated.toUtc().toIso8601String(),
      if (v != null) 'v': v,
      'now': {'id': 't1', 't': 'Песня', 'a': 'Исполнитель', 'p': playing, 'pos': 1000, 'at': updated.toUtc().toIso8601String()},
    };

void main() {
  tearDown(() => Member.skew = Duration.zero);

  test('Свежий статус считается «слушает сейчас»', () {
    final m = Member.fromJson(status(DateTime.now().toUtc().subtract(const Duration(seconds: 20))));
    expect(m.live, isTrue);
  });

  test('Старый статус — не «слушает сейчас», но «недавно был»', () {
    final m = Member.fromJson(status(DateTime.now().toUtc().subtract(const Duration(minutes: 5))));
    expect(m.live, isFalse);
    expect(m.recent, isTrue);
  });

  test('Поправка на часы: если свои часы спешат на 5 минут, статус по времени Диска всё равно свежий', () {
    // Время Диска на 5 минут меньше нашего локального
    final serverNow = DateTime.now().toUtc().subtract(const Duration(minutes: 5));
    final m = Member.fromJson(status(serverNow));
    expect(m.live, isFalse);
    Member.skew = const Duration(minutes: -5);
    expect(m.live, isTrue);
  });

  test('Версия приложения читается из статуса; у старых версий её нет', () {
    expect(Member.fromJson(status(DateTime.now(), v: '0.2.51')).version, '0.2.51');
    expect(Member.fromJson(status(DateTime.now())).version, '');
  });

  test('status lasts until the track ends, then goes stale without a new record', () {
    Member at(int agoSec, {int len = 0, int pos = 0, bool playing = true}) {
      final t = DateTime.now().toUtc().subtract(Duration(seconds: agoSec)).toIso8601String();
      return Member.fromJson({
        'email': 'a@b', 'updated': t,
        'now': {'id': 'x', 't': 'T', 'a': 'A', 'p': playing, 'pos': pos * 1000, 'at': t, if (len > 0) 'len': len * 1000},
      });
    }

    expect(at(200, len: 240).live, isTrue); // трек ещё идёт
    expect(at(200, len: 240, pos: 200).live, isFalse); // давно кончился, нового нет
    expect(at(330, len: 3600).live, isFalse); // длинный трек, но подтверждения раз в 4 минуты нет
    expect(at(120).live, isFalse); // старая версия без длины: прежние 100 секунд
    expect(at(10, len: 240, playing: false).live, isFalse);
  });
}
