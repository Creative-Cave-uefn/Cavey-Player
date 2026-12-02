import 'package:cave_player/ui/capped_ticker.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Тикер с ограничением тикает реже обычного', (tester) async {
    var capped = 0, plain = 0;
    final a = CappedTicker((_) => capped++, interval: const Duration(milliseconds: 50))..start();
    final b = Ticker((_) => plain++)..start();
    // 30 кадров по 16 мс ≈ полсекунды
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    a.dispose();
    b.dispose();
    expect(plain, greaterThanOrEqualTo(28));
    expect(capped, inInclusiveRange(5, 12));
  });

  testWidgets('Остановленный тикер не тикает, запущенный снова — сразу', (tester) async {
    var n = 0;
    final t = CappedTicker((_) => n++, interval: const Duration(milliseconds: 50))..start();
    await tester.pump(const Duration(milliseconds: 16));
    expect(n, 1);
    t.stop();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(n, 1);
    t.start();
    await tester.pump(const Duration(milliseconds: 16));
    expect(n, 2);
    t.dispose();
  });
}
