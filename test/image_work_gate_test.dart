import 'dart:async';
import 'package:cave_player/core/image_work_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('image jobs are bounded and failure releases the next slot', () async {
    final gate = ImageWorkGate(2);
    final first = Completer<void>(), second = Completer<void>();
    final a = gate.run(() => first.future);
    final b = gate.run(() => second.future);
    final c = gate.run(() async => 42);
    expect(gate.active, 2);
    expect(gate.waiting, 1);
    final failure = expectLater(a, throwsStateError);
    first.completeError(StateError('decode failed'));
    await failure;
    expect(await c, 42);
    second.complete();
    await b;
    expect(gate.active, 0);
    expect(gate.waiting, 0);
  });
}
