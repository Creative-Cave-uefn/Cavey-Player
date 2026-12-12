import 'package:cave_player/ui/fields/glass.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('glass transmission spans a visible range without losing the profile default', () {
    for (final m in [GlassMaterial.player, GlassMaterial.sidebar, GlassMaterial.menu]) {
      expect(glassTransmission(m.transmission, 0), 0);
      expect(glassTransmission(m.transmission, 1), closeTo(m.transmission, .00001));
      expect(glassTransmission(m.transmission, 1.25), closeTo(.96, .00001));
      expect(glassFallbackOpacity(.6, 0), 1);
      expect(glassFallbackOpacity(.6, 1), closeTo(.6, .00001));
      expect(glassFallbackOpacity(.6, 1.25), closeTo(.09, .00001));
    }
  });
}
