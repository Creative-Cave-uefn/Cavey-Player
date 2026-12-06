import 'package:flutter_test/flutter_test.dart';
import '../lib/mobile/mobile_design_logic.dart';

void main() {
  test('large phone album grid leaves room for titles and artists', () {
    for (final width in [320.0, 480.0, 600.0]) {
      final cell = (width - 8) / 2;
      for (final scale in [1.0, 1.2]) {
        final height = albumGridRowExtent(width, 2, 8, scale);
        final cover = albumCoverSide(cell, height, scale);
        expect(cover, closeTo(cell - 10, .001));
        expect(height - cover, greaterThanOrEqualTo(60 * scale));
      }
    }
  });
  test('constrained album cover never exceeds the available cell', () {
    expect(albumCoverSide(240, 236, 1.0), 176);
    expect(albumCoverSide(20, 30, 1.0), 0);
  });
  test('favorites use latest like date, not artist or title', () {
    final values = [(id: 'a', time: 12), (id: 'b', time: 28), (id: 'c', time: 3)];
    expect(newestFirst(values, (v) => v.id, (v) => v.time).map((v) => v.id), ['b', 'a', 'c']);
  });

  test('pinned playlist keeps its slot; auto fill has no duplicates', () {
    expect(homePlaylistSlots(['a', 'b', 'c', 'd'], ['', 'd', 'd', 'missing']),
        ['a', 'd', 'b', 'c', null, null]);
  });
  test('empty library still has six available playlist slots', () {
    expect(homePlaylistSlots([], ['removed']), List<String?>.filled(6, null));
  });
  test('progress morph preserves fraction instead of pixel count', () {
    expect(progressWidth(.4, 300), closeTo(120, .001));
    expect(progressWidth(.4, 180), closeTo(72, .001));
    expect(progressWidth(1.2, 180), 180);
    expect(progressWidth(-1, 180), 0);
    expect(progressWidth(double.nan, 180), 0);
  });
}
