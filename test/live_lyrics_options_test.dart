import 'package:flutter_test/flutter_test.dart';
import 'package:cave_player/ui/live_lyrics_options.dart';
import 'package:cave_player/ui/adaptive_lyrics.dart';
import 'package:cave_player/core/lyrics.dart';

void main() {
  test('preset and custom effect selections persist', () {
    final view = <String, String>{};
    const options = LiveLyricsOptions(true, 'custom', 0.4, {'scale', 'duet'});
    options.write(view);
    final read = LiveLyricsOptions.read(view);
    expect(read.has('scale'), isTrue);
    expect(read.has('depth'), isFalse);
    expect(read.intensity, 0.4);
    expect(LiveLyricsOptions.read(view, reducedMotion: true).has('scale'), isFalse);
  });
  test('spring reaches exact endpoints without reversing', () {
    const curve = LyricsSpringCurve();
    var prior = 0.0;
    for (var i = 0; i <= 100; i++) {
      final value = curve.transform(i / 100);
      expect(value, greaterThanOrEqualTo(prior));
      expect(value, inInclusiveRange(0.0, 1.0));
      prior = value;
    }
    expect(prior, 1.0);
  });
  test('Bloom is a separate preset and tunings persist independently', () {
    final view = <String,String>{};
    final tuning = const AdaptiveLyricsTuning().copyWith(key: 'scale', value: 19, keepPace: false);
    LiveLyricsOptions(true, 'bloom', 1, LiveLyricsOptions.defaults('bloom'), tuning: tuning).write(view);
    final opts = LiveLyricsOptions.read(view);
    expect(opts.has('adaptive'), isTrue);
    expect(opts.has('rhythm'), isFalse);
    expect(opts.tuning.get('scale'), 19);
    expect(opts.tuning.keepPace, isFalse);
    expect(opts.tuning.strength(1000), 0);
    expect(opts.tuning.strength(1500), 0.5);
    expect(opts.tuning.strength(2000), 1);
  });
  test('word groups retain syllable timing, Unicode and release envelope', () {
    const tuning = AdaptiveLyricsTuning();
    const words = [
      KWord(0, 2, Duration(seconds: 1), Duration(milliseconds: 1500)),
      KWord(2, 5, Duration(milliseconds: 1500), Duration(seconds: 3)),
    ];
    final plan = planAdaptiveGlyphs('Hello', words, tuning);
    expect(plan.values.expand((x) => x).length, 5);
    final g = plan[1]!.first;
    expect(g.groupMs, 2000);
    expect(g.start, const Duration(milliseconds: 1500));
    expect(g.fillAt(const Duration(milliseconds: 1500)), 0);
    expect(g.fillAt(const Duration(seconds: 3)), 1);
    expect(g.envelopeAt(const Duration(milliseconds: 3100), tuning), greaterThan(0));
    expect(g.envelopeAt(const Duration(milliseconds: 3450), tuning), 0);
    expect(planAdaptiveGlyphs('Hello', words, tuning, background: true), isEmpty);
    expect(planAdaptiveGlyphs('Hello', words, tuning.copyWith(key: 'minMs', value: 2400)), isEmpty);
    final composed = planAdaptiveGlyphs('e\u0301x', const [
      KWord(0, 3, Duration.zero, Duration(seconds: 2)),
    ], tuning);
    expect(composed[0]!.length, 2);
    expect(composed[0]!.first.to, 2);
  });

  test('depth saturates symmetrically without distant rows becoming sharp or larger', () {
    for (final strength in [0.0, 0.65, 1.0]) {
      var lastBlur = 0.0;
      var lastScale = 1.0;
      for (var i = 0; i <= 40; i++) {
        final d = LyricsDepth.distance(i);
        final blur = LyricsDepth.sigma(d, strength);
        final scale = LyricsDepth.scale(d, strength);
        expect(blur, greaterThanOrEqualTo(lastBlur));
        expect(scale, lessThanOrEqualTo(lastScale));
        expect(LyricsDepth.distance(-i), d);
        if (i >= 4) {
          expect(blur, LyricsDepth.sigma(4, strength));
          expect(scale, LyricsDepth.scale(4, strength));
        }
        lastBlur = blur;
        lastScale = scale;
      }
    }
    expect(LyricsDepth.sigma(0, 1), 0);
    expect(LyricsDepth.scale(0, 1), 1);
    expect(LyricsDepth.sigma(0.5, 1), closeTo(0.4, 0.0001));
    expect(LyricsDepth.scale(0.001, 1), closeTo(1, 0.001));
  });

}
