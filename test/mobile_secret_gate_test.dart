import 'package:flutter_test/flutter_test.dart';
import '../lib/mobile/mobile_secret_gate.dart';

void main() {
  test('opens on exactly the fifth tap and resets', () {
    final gate = MobileSecretTapGate();
    for (var i = 0; i < 4; i++) {
      expect(gate.tap(Duration(milliseconds: i * 250)), isFalse);
    }
    expect(gate.tap(const Duration(seconds: 1)), isTrue);
    expect(gate.tap(const Duration(milliseconds: 1250)), isFalse);
  });
  test('old taps expire', () {
    final gate = MobileSecretTapGate();
    for (var i = 0; i < 4; i++) {
      expect(gate.tap(Duration(seconds: i)), isFalse);
    }
    expect(gate.tap(const Duration(seconds: 6)), isFalse);
    for (var i = 7; i <= 9; i++) {
      expect(gate.tap(Duration(seconds: i)), isFalse);
    }
    expect(gate.tap(const Duration(seconds: 10)), isTrue);
  });
}
