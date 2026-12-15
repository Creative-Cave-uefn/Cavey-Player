import 'package:cave_player/core/perf.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(RenderDiagnostics.reset);
  tearDown(RenderDiagnostics.reset);

  test('diagnostic toggles are independent and reset to normal', () {
    for (final feature in RenderFeature.values) {
      expect(RenderDiagnostics.enabled(feature), isTrue);
    }
    RenderDiagnostics.setEnabled(RenderFeature.opticalGlass, false);
    RenderDiagnostics.setEnabled(RenderFeature.grain, false);
    expect(RenderDiagnostics.enabled(RenderFeature.opticalGlass), isFalse);
    expect(RenderDiagnostics.enabled(RenderFeature.grain), isFalse);
    expect(RenderDiagnostics.enabled(RenderFeature.backgroundMotion), isTrue);
    RenderDiagnostics.setEnabled(RenderFeature.opticalGlass, true);
    expect(RenderDiagnostics.enabled(RenderFeature.opticalGlass), isTrue);
    expect(RenderDiagnostics.enabled(RenderFeature.grain), isFalse);
    RenderDiagnostics.reset();
    expect(RenderDiagnostics.disabled.value, isEmpty);
  });

  test('idempotent diagnostic changes do not request extra frames', () {
    var changes = 0;
    void listener() => changes++;
    RenderDiagnostics.disabled.addListener(listener);
    addTearDown(() => RenderDiagnostics.disabled.removeListener(listener));
    RenderDiagnostics.setEnabled(RenderFeature.smoothProgress, true);
    expect(changes, 0);
    RenderDiagnostics.setEnabled(RenderFeature.smoothProgress, false);
    RenderDiagnostics.setEnabled(RenderFeature.smoothProgress, false);
    expect(changes, 1);
    RenderDiagnostics.reset();
    RenderDiagnostics.reset();
    expect(changes, 2);
  });

  test('offscreen glass is opt-in and does not persist after reset', () {
    expect(RenderDiagnostics.cachedGlass.value, isFalse);
    RenderDiagnostics.cachedGlass.value = true;
    expect(RenderDiagnostics.enabled(RenderFeature.opticalGlass), isTrue);
    RenderDiagnostics.reset();
    expect(RenderDiagnostics.cachedGlass.value, isFalse);
  });

}
