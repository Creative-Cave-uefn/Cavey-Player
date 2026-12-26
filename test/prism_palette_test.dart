import 'package:cave_player/core/store.dart';
import 'package:cave_player/ui/prism.dart';
import 'package:cave_player/ui/fields/palette.dart';
import 'package:cave_player/ui/fields/oklab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('prism form defaults to lenses independently of all palettes', () {
    final s = Settings();
    expect(PrismForm.of(s), PrismForm.lenses);
    expect(PrismForm.lenses.sharp, 1);
    expect(PrismForm.flare.sharp, lessThan(.3));
    for (final (id, _, _) in PrismPalette.choices) {
      s.view['ambient.prism'] = id;
      expect(PrismForm.of(s), PrismForm.lenses);
      expect(PrismPalette.idOf(s), id);
    }
    s.view[PrismForm.settingsKey] = 'unknown';
    expect(PrismForm.of(s), PrismForm.lenses);
  });

  test('prism form choice survives palette switches and settings round trip', () {
    final s = Settings();
    s.view[PrismForm.settingsKey] = PrismForm.flare.name;
    for (final (id, _, _) in PrismPalette.choices) {
      s.view['ambient.prism'] = id;
      final restored = Settings.fromJson(s.toJson());
      expect(PrismForm.of(restored), PrismForm.flare);
      expect(PrismPalette.idOf(restored), id);
      restored.view[PrismForm.settingsKey] = PrismForm.lenses.name;
      expect(PrismPalette.idOf(restored), id);
    }
  });

  test('neutral covers and small colored marks do not produce a vivid prism', () {
    final art = ArtworkInfo.synthetic([
      (const Lab(.35, 0, 0), .70),
      (const Lab(.7, 0, 0), .26),
      (Lab.lch(.5, .2, 25), .04),
    ], noise: 0);
    final p = PrismPalette.fromArtwork(art);
    expect(p.fringe, 0);
    for (final c in [p.bg, p.deep, p.body, p.core]) {
      expect(Lab.fromColor(c).chroma, lessThan(.025));
    }
  });

  test('cover palette follows distinct supported colors without invented rainbow', () {
    final art = ArtworkInfo(
      clusters: [Lab.lch(.6, .16, 145), Lab.lch(.55, .13, 240)],
      weights: [.7, .3], chroma: .15, lightness: .58, contrast: .1,
      detail: .1, brightX: 0, brightY: 0, symmetry: 1,
    );
    final p = PrismPalette.fromArtwork(art);
    expect(hueDelta(145, Lab.fromColor(p.body).hue).abs(), lessThan(5));
    expect(hueDelta(240, Lab.fromColor(p.deep).hue).abs(), lessThan(5));
    expect(p.fringe, 0);
  });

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
