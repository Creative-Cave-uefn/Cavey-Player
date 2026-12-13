import 'package:flutter_test/flutter_test.dart';
import 'package:cave_player/ui/live_lyrics_options.dart';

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
}
