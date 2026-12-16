import 'package:cave_player/ui/prism.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('prism transitions interpolate the final palette instead of switching hue', () {
    final from = PrismPalette.cobalt;
    final to = PrismPalette.ember;
    expect(PrismPalette.lerp(from, to, 0).same(from), isTrue);
    expect(PrismPalette.lerp(from, to, 1).same(to), isTrue);
    final middle = PrismPalette.lerp(from, to, .5);
    expect(middle.body, Color.lerp(from.body, to.body, .5));
    expect(middle.same(from), isFalse);
    expect(middle.same(to), isFalse);
    final interrupted = PrismPalette.lerp(middle, PrismPalette.amethyst, 0);
    expect(interrupted.same(middle), isTrue);
  });
}
