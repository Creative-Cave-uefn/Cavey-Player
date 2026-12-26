import 'dart:math' as math;

import 'package:cave_player/ui/fields/engine.dart';
import 'package:cave_player/ui/fields/oklab.dart';
import 'package:cave_player/ui/fields/palette.dart';
import 'package:cave_player/ui/fields/states.dart';
import 'package:cave_player/ui/fields/composition.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Живой свет»: палитра, ДНК, состояния и непрерывность морфинга (без отрисовки)
void main() {
  group('палитра', () {
    test('нет обложки — фирменная палитра Cavey', () {
      expect(FieldPalette.fromArtwork(null).primary.distance(FieldPalette.brand.primary), lessThan(1e-9));
    });

    test('чёрно-белая, почти чёрная и почти белая обложки остаются нейтральными', () {
      for (final name in ['Чёрно-белая', 'Почти чёрная', 'Почти белая']) {
        final p = FieldPalette.fromArtwork(ArtworkInfo.samples[name]);
        for (final r in p.roles) {
          expect(r.chroma, lessThan(0.05), reason: '$name: $r');
        }
      }
    });

    test('prominent blue and pink remain independent despite dark majority', () {
      const n = 32;
      final dark = Lab.lch(.15, .005, 260);
      final pink = Lab.lch(.65, .19, 350).inGamut();
      final blue = Lab.lch(.57, .19, 255).inGamut();
      final grid = List<Lab>.filled(n*n, dark);
      for (var y = 5; y < 24; y++) {
        for (var x = 4; x < 15; x++) { grid[y*n+x] = pink; }
      }
      for (var y = 10; y < 16; y++) {
        for (var x = 22; x < 27; x++) { grid[y*n+x] = blue; }
      }
      final info = ArtworkInfo.fromGrid(grid, n);
      final p = FieldPalette.fromArtwork(info);
      expect(info.accents.length, greaterThanOrEqualTo(2));
      for (final expected in [pink, blue]) {
        expect([p.primary, p.secondary].any((c) => hueDelta(c.hue, expected.hue).abs() < 12), isTrue);
      }
    });

    test('deep vivid blue and pink retain observed hue and chroma', () {
      final info = ArtworkInfo.samples['Синий и розовый на чёрном']!;
      final palette = FieldPalette.fromArtwork(info);
      expect(info.accents.length, greaterThanOrEqualTo(2));
      for (final swatch in info.accents.take(2)) {
        final anchors = [palette.primary,palette.secondary];
        anchors.sort((a,b) => hueDelta(a.hue,swatch.hue).abs()
          .compareTo(hueDelta(b.hue,swatch.hue).abs()));
        final anchor=anchors.first;
        expect(hueDelta(anchor.hue,swatch.hue).abs(),lessThan(12));
        expect(anchor.chroma,greaterThanOrEqualTo(swatch.chroma*.85));
      }
      expect(palette.highlight.l,lessThan(.85));
    });

    test('monochrome covers do not invent complementary chromatic accents', () {
      final p = FieldPalette.fromArtwork(ArtworkInfo.samples['Зелёная моно']);
      expect(hueDelta(p.primary.hue, p.secondary.hue).abs(), lessThan(12));
      expect(hueDelta(p.primary.hue, p.accent.hue).abs(), lessThan(12));
    });

    test('основной цвет узнаваемо из обложки', () {
      final p = FieldPalette.fromArtwork(ArtworkInfo.samples['Оранжевый и бирюза']);
      expect(hueDelta(p.primary.hue, 55).abs(), lessThan(20));
      final g = FieldPalette.fromArtwork(ArtworkInfo.samples['Зелёная моно']);
      expect(hueDelta(g.primary.hue, 140).abs(), lessThan(20));
    });

    test('тени тёплых оттенков уведены от коричневого', () {
      for (final name in ['Оранжевый и бирюза', 'Красно-жёлтая']) {
        final p = FieldPalette.fromArtwork(ArtworkInfo.samples[name]);
        // Коричневое — оранжево-жёлтый оттенок (около 40–100°) при малой светлоте
        for (final r in [p.shadow, p.ambient]) {
          final brownish = r.hue > 40 && r.hue < 100 && r.l < 0.45 && r.chroma > 0.02;
          expect(brownish, isFalse, reason: '$name: $r');
        }
      }
    });

    test('все роли в охвате sRGB', () {
      for (final info in ArtworkInfo.samples.values) {
        for (final r in FieldPalette.fromArtwork(info).roles) {
          final (lr, lg, lb) = r.toLinearRaw();
          for (final v in [lr, lg, lb]) {
            expect(v, inInclusiveRange(-1e-3, 1.001), reason: '$r');
          }
        }
      }
    });

    test('переход между противоположными палитрами не проходит через серое', () async {
      final e = FieldsEngine();
      e.setTrack(albumKey: 'a', trackKey: 'orange', art: ArtworkInfo.samples['Оранжевый и бирюза']);
      e.debugJump();
      e.setTrack(albumKey: 'b', trackKey: 'teal', art: ArtworkInfo.samples['Розово-фиолетовая']);
      var minChroma = double.infinity;
      for (var i = 0; i < 120; i++) {
        e.step(1 / 30, speed: 1, playing: false);
        minChroma = math.min(minChroma, e.paletteNow.primary.chroma);
      }
      final a = FieldPalette.fromArtwork(ArtworkInfo.samples['Оранжевый и бирюза']).primary.chroma;
      final b = FieldPalette.fromArtwork(ArtworkInfo.samples['Розово-фиолетовая']).primary.chroma;
      expect(minChroma, greaterThan(math.min(a, b) * 0.7));
    });
  });

  group('ДНК и состояния', () {
    test('один и тот же трек — одна и та же ДНК и первое состояние', () {
      final a = FieldDna.of(albumKey: 'x', trackKey: 'y', art: ArtworkInfo.samples['Кислотная']);
      final b = FieldDna.of(albumKey: 'x', trackKey: 'y', art: ArtworkInfo.samples['Кислотная']);
      expect(a.signature, b.signature);
      expect(makeState(a.signature, a, 0), makeState(b.signature, b, 0));
    });

    test('weighted random signatures cover all six families across tracks', () {
      final seen = <FieldKind>{};
      for (var i = 0; i < 300; i++) {
        final dna = FieldDna.of(albumKey: 'same-album', trackKey: 'track-$i');
        seen.add(dna.signature);
      }
      expect(seen, FieldKind.values.toSet());
      final dna = FieldDna.of(albumKey: 'a', trackKey: 'b');
      final rng = math.Random(33);
      final picks = [for (var i = 0; i < 500; i++) dna.choose(rng, recent: [FieldKind.fold])];
      expect(picks, contains(FieldKind.fold)); // no forbidden/forced family
      expect(picks.toSet(), FieldKind.values.toSet());
    });

    test('hybrid layouts include continuous curves and asymmetric masses', () {
      final dna = FieldDna.of(albumKey: 'a', trackKey: 'b');
      var curves = 0, masses = 0;
      for (final k in FieldKind.values) {
        for (var v = 0; v < 50; v++) {
          final p = makeState(k,dna,v);
          expect(p.length,P.count);
          expect(p.every((x) => x.isFinite),isTrue);
          if (p[P.curve(0)] > .9) curves++;
          if (p[P.curve(0)] < .4) masses++;
        }
      }
      expect(curves, greaterThan(20));
      expect(masses, greaterThan(20));
    });

    test('composition selection is deterministic and metrics are bounded', () {
      final dna = FieldDna.of(albumKey: 'a', trackKey: 'b');
      final (a, fa) = chooseComposition(FieldKind.fold,dna,7,[]);
      final (b, fb) = chooseComposition(FieldKind.fold,dna,7,[]);
      expect(a,b);
      expect(fa.distance(fb),closeTo(0,1e-9));
      expect(fa.coverage,inInclusiveRange(0,1));
      expect(fa.components,greaterThanOrEqualTo(0));
      final (_, next) = chooseComposition(FieldKind.terrain,dna,8,[fa]);
      expect(next.density.every((x) => x.isFinite),isTrue);
    });

    test('all 30 directed family transitions preserve finite curve parameters', () {
      final dna = FieldDna.of(albumKey: 'a',trackKey:'b');
      for (final a in FieldKind.values) {
        for (final b in FieldKind.values) {
          if (a == b) continue;
          final from = makeState(a,dna,3);
          final to = alignTarget(from,makeState(b,dna,9));
          for (var step=0;step<=20;step++) {
            final p=lerpParams(from,to,step/20);
            expect(p.every((x)=>x.isFinite),isTrue);
            for (var i=0;i<3;i++) {
              expect(p[P.curve(i)],inInclusiveRange(0,1));
            }
          }
        }
      }
    });

    test('шесть состояний заметно отличаются друг от друга', () {
      final dna = FieldDna.of(albumKey: 'x', trackKey: 'y');
      final states = {for (final k in FieldKind.values) k: makeState(k, dna, 0)};
      for (final a in FieldKind.values) {
        for (final b in FieldKind.values) {
          if (a.index >= b.index) continue;
          var d = 0.0;
          for (var i = 0; i < P.count; i++) {
            if (P.isAngle(i)) continue;
            d += (states[a]![i] - states[b]![i]).abs();
          }
          expect(d, greaterThan(1.0), reason: '$a ~ $b');
        }
      }
    });

    test('масса переезжает к ближайшей цели, а не меняется местами', () {
      final dna = FieldDna.of(albumKey: 'x', trackKey: 'y');
      final cur = makeState(FieldKind.islands, dna, 0);
      // Та же композиция, но источники перечислены в другом порядке
      final shuffled = makeState(FieldKind.islands, dna, 0);
      for (var k = 0; k < 8; k++) {
        final t = shuffled[P.src(0) + k];
        shuffled[P.src(0) + k] = shuffled[P.src(1) + k];
        shuffled[P.src(1) + k] = t;
      }
      for (var k = 0; k < 4; k++) {
        final t = shuffled[P.curve(0) + k];
        shuffled[P.curve(0) + k] = shuffled[P.curve(1) + k];
        shuffled[P.curve(1) + k] = t;
      }
      final aligned = alignTarget(cur, shuffled);
      for (var i = 0; i < P.count; i++) {
        expect(aligned[i], closeTo(cur[i], 1e-9));
      }
    });
  });

  group('морфинг', () {
    double maxJump(FieldsEngine e, int steps, {void Function(int)? at}) {
      var prev = e.frameParams();
      var worst = 0.0;
      for (var i = 0; i < steps; i++) {
        at?.call(i);
        e.step(1 / 30, speed: 1, playing: true);
        final now = e.frameParams();
        for (var k = 0; k < P.count; k++) {
          // Невидимый источник (вес около нуля) переставляется туда, где появится, — на экране этого не видно
          if (k < 24 && now[(k ~/ 8) * 8 + P.w] < 0.02 && prev[(k ~/ 8) * 8 + P.w] < 0.02) continue;
          worst = math.max(worst, (now[k] - prev[k]).abs());
        }
        prev = now;
      }
      return worst;
    }

    test('смена трека не даёт скачка, быстрые переключения перенаправляют переход', () {
      final e = FieldsEngine();
      e.setTrack(albumKey: 'a', trackKey: '1', art: ArtworkInfo.samples['Кислотная']);
      e.debugJump();
      // Три трека подряд с интервалом 0,7 с — посреди незаконченного перехода
      final worst = maxJump(e, 300, at: (i) {
        if (i == 30) e.setTrack(albumKey: 'b', trackKey: '2', art: ArtworkInfo.samples['Зелёная моно']);
        if (i == 51) e.setTrack(albumKey: 'c', trackKey: '3', art: ArtworkInfo.samples['Почти белая']);
        if (i == 72) e.setTrack(albumKey: 'd', trackKey: '4', art: null);
      });
      // За кадр (1/30 с) ни один параметр не прыгает больше чем на 0,05 (центры — доли экрана)
      expect(worst, lessThan(0.05));
    });

    test('preview engine is detached from the live composition', () {
      final e = FieldsEngine();
      e.setTrack(albumKey:'a',trackKey:'preview');
      e.debugJump();
      final before = e.frameParams();
      final preview = e.createPreviewEngine();
      expect(preview.dna.track,e.dna.track);
      preview.debugSetState(FieldKind.fold);
      preview.debugJump();
      expect(e.frameParams(),before);
      expect(fieldProfileFor('accounts'),FieldProfile.settings);
      expect(fieldProfileFor('album'),FieldProfile.album);
    });

    test('смена профиля экрана не сбрасывает форму', () {
      final e = FieldsEngine();
      e.setTrack(albumKey: 'a', trackKey: '1', art: null);
      e.debugJump();
      final worst = maxJump(e, 120, at: (i) {
        if (i == 10) e.setProfile(FieldProfile.wrapped);
        if (i == 40) e.setProfile(FieldProfile.library);
      });
      expect(worst, lessThan(0.05));
    });

    test('grain uses the background clock and freezes with reduced motion', () {
      final e = FieldsEngine()..quality = FieldQuality.balanced;
      e.time = 1;
      expect(e.grainFrame, 12);
      e.time = 1.1;
      expect(e.grainFrame, 13);
      e.quality = FieldQuality.still;
      expect(e.grainFrame, 0);
      e.quality = FieldQuality.balanced;
      e.reducedMotion = true;
      expect(e.grainFrame, 0);
    });

    test('photographic controls and adaptive raster hysteresis', () {
      final e = FieldsEngine();
      e.appearance.value = (1.0, 0.0, 1.0, 1.0);
      expect(e.grainAmount, 0.0);
      e.appearance.value = (1.0, 2.0, 1.0, 1.0);
      expect(e.grainAmount, closeTo(0.44, 0.001));
      for (var i = 0; i < 12; i++) {
        e.reportRasterMicros(14000);
      }
      expect(e.adaptiveDown, greaterThan(1.0));
      for (var i = 0; i < 240; i++) {
        e.reportRasterMicros(4000);
      }
      expect(e.adaptiveDown, closeTo(1.0, 0.001));
      for (var i = 0; i < 12; i++) { e.reportRasterMicros(14000); }
      e.quality = FieldQuality.high;
      expect(e.adaptiveDown, 1.0);
      e.quality = FieldQuality.still;
      for (var i = 0; i < 50; i++) { e.reportRasterMicros(14000); }
      expect(e.adaptiveDown, 1.0);
    });

    test('в статичном режиме движение плавно замирает, звук не действует', () {
      final e = FieldsEngine()..quality = FieldQuality.still;
      e.setTrack(albumKey: 'a', trackKey: '1', art: null);
      e.debugJump();
      for (var i = 0; i < 180; i++) {
        e.step(1 / 30, speed: 1, playing: true, bands: (1, 1, 1, 1));
      }
      final t0 = e.time;
      for (var i = 0; i < 30; i++) {
        e.step(1 / 30, speed: 1, playing: true, bands: (1, 1, 1, 1));
      }
      expect(e.time - t0, lessThan(0.02));
      expect(e.bass, 0);
    });

    test('music reaction zero ignores audio, lyrics uses a protected profile', () {
      final e = FieldsEngine();
      e.setTrack(albumKey: 'a', trackKey: '1');
      e.debugJump();
      for (var i = 0; i < 60; i++) { e.step(1/30, speed: 1, playing: true, bands: (1,1,1,1)); }
      expect(e.bass, 0);
      e.musicReaction.value = 1;
      for (var i = 0; i < 60; i++) { e.step(1/30, speed: 1, playing: true, bands: (1,1,1,1)); }
      expect(e.bass, greaterThan(0));
      expect(fieldProfileFor('cinema'), FieldProfile.lyrics);
    });

    test('звук — только добавка: даже на максимуме он ограничен', () {
      final e = FieldsEngine()..setProfile(FieldProfile.wrapped);
      e.musicReaction.value = 2.0;
      e.setTrack(albumKey: 'a', trackKey: '1', art: null);
      e.debugJump();
      for (var i = 0; i < 120; i++) {
        e.step(1 / 30, speed: 1, playing: true, bands: (5, 5, 5, 5));
      }
      expect(e.bass, lessThanOrEqualTo(1));
      expect(e.level, lessThanOrEqualTo(1));
    });
  });
}
