import 'package:cave_player/core/listen_ledger.dart';
import 'package:flutter_test/flutter_test.dart';

/// Файл статуса, каким его пишет устройство: итог в старых полях и свои счётчики в dv
({ListenCounts total, Object? dv}) file(ListenLedger l) =>
    (total: l.total.copy(), dv: l.devicesJson());

void main() {
  const day = '2026-12-05';

  test('Прослушивания одного трека на ПК и телефоне складываются', () {
    final pc = ListenLedger('pc1');
    final phone = ListenLedger('ph1');
    for (var i = 0; i < 3; i++) {
      pc.addPlay(day, 't');
    }
    phone.addPlay(day, 't');
    phone.addPlay(day, 't');
    pc.addTime(day, 't', 1000);
    phone.addTime(day, 't', 500);

    final f = file(pc);
    phone.merge(f.total, f.dv);
    expect(phone.total.plays[day]!['t'], 5);
    expect(phone.total.playTotals['t'], 5);
    expect(phone.total.time[day]!['t'], 1500);
    expect(phone.total.timeTotals['t'], 1500);

    // ПК читает файл телефона: тоже 5, а не 8
    final g = file(phone);
    pc.merge(g.total, g.dv);
    expect(pc.total.plays[day]!['t'], 5);
  });

  test('Повторное чтение одного и того же файла ничего не удваивает', () {
    final pc = ListenLedger('pc1')..addPlay(day, 't');
    final phone = ListenLedger('ph1')..addPlay(day, 't');
    final f = file(pc);
    phone.merge(f.total, f.dv);
    phone.merge(f.total, f.dv);
    final g = file(phone);
    phone.merge(g.total, g.dv);
    expect(phone.total.plays[day]!['t'], 2);
  });

  test('История до разделения сохраняется как база и не теряется', () {
    // Старый файл: только общий итог, без dv
    final old = ListenCounts({
      day: {'t': 7}
    }, {}, {'t': 40});
    final phone = ListenLedger('ph1')..merge(old, null);
    phone.addPlay(day, 't');
    expect(phone.total.plays[day]!['t'], 8);
    expect(phone.total.playTotals['t'], 41);

    // ПК читает новый файл: база 7 + телефон 1
    final pc = ListenLedger('pc1');
    final f = file(phone);
    pc.merge(f.total, f.dv);
    pc.addPlay(day, 't');
    expect(pc.total.plays[day]!['t'], 9);
    expect(pc.total.playTotals['t'], 42);
  });

  test('Файл, переписанный старой версией, не задваивает счётчики устройств', () {
    final phone = ListenLedger('ph1')..merge(ListenCounts({day: {'t': 2}}), null);
    phone.addPlay(day, 't'); // 3 = база 2 + свой 1
    // Старая версия на ПК прочла 3, послушала ещё 1 и записала итог 4 без dv
    final oldWrite = ListenCounts({day: {'t': 4}});
    phone.merge(oldWrite, null);
    expect(phone.total.plays[day]!['t'], 4);
  });

  test('Старые дни обрезаются, итоги за всё время остаются', () {
    final l = ListenLedger('ph1')
      ..addPlay('2024-01-01', 't')
      ..addPlay(day, 't');
    l.prune('2025-01-01');
    expect(l.total.plays.containsKey('2024-01-01'), isFalse);
    expect(l.total.playTotals['t'], 2);
  });

  test('Прослушанное до загрузки сохранённой копии прибавляется к ней, а не поглощается', () {
    final saved = file(ListenLedger('ph1')..addTime(day, 't', 60000));
    final l = ListenLedger('ph1')..addTime(day, 't', 900);
    final early = l.takeMine();
    l.merge(saved.total, saved.dv);
    l.addMine(early);
    expect(l.total.time[day]!['t'], 60900);
    expect(l.total.timeTotals['t'], 60900);
  });

  test('По файлу видно, что его переписали без наших прослушиваний', () {
    final phone = ListenLedger('ph1')..addPlay(day, 't');
    final pc = ListenLedger('pc1')..addPlay(day, 't');
    expect(phone.sizeInFile(phone.devicesJson()), phone.mineSize);
    expect(phone.sizeInFile(pc.devicesJson()), 0);
    expect(phone.sizeInFile(null), 0);
  });
}
