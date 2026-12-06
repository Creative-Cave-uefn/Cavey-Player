import 'package:flutter_test/flutter_test.dart';
import '../lib/mobile/mobile_design_logic.dart';

void main() {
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
