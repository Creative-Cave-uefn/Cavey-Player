import 'package:cave_player/mobile/mobile_sleep_timer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('sleep timer replaces previous timer and fires once', (tester) async {
    int pauses = 0;
    bool allowed = true;
    final timer = MobileSleepTimer(pause: () async { pauses++; }, canPause: () => allowed);
    expect(timer.start(const Duration(seconds: 1)), isTrue);
    expect(timer.start(const Duration(seconds: 2)), isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(pauses, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(pauses, 1);
    expect(timer.active, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(pauses, 1);
    expect(timer.start(const Duration(seconds: 1)), isTrue);
    timer.cancel();
    await tester.pump(const Duration(seconds: 2));
    expect(pauses, 1);
    allowed = false;
    expect(timer.start(const Duration(seconds: 1)), isFalse);
    timer.dispose();
  });
  testWidgets('a jam started after scheduling is not interrupted', (tester) async {
    bool allowed = true;
    int pauses = 0;
    final timer = MobileSleepTimer(pause: () async { pauses++; }, canPause: () => allowed);
    timer.start(const Duration(seconds: 1));
    allowed = false;
    await tester.pump(const Duration(seconds: 1));
    expect(pauses, 0);
    expect(timer.active, isFalse);
    timer.dispose();
  });
}
