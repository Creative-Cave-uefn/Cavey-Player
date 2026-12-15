import 'package:cave_player/core/lyrics.dart';
import 'package:cave_player/ui/karaoke_render.dart';
import 'package:cave_player/ui/live_lyrics_options.dart';
import 'package:cave_player/ui/adaptive_lyrics.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final words = [
    KWord(0, 2, Duration.zero, const Duration(milliseconds: 500)),
    KWord(2, 5, const Duration(milliseconds: 500), const Duration(seconds: 2)),
    KWord(6, 11, const Duration(seconds: 2), const Duration(seconds: 4)),
  ];
  KaraokeLayout layoutFor(LiveLyricsOptions options) => KaraokeLayout.build(
    'Hello world', words, const TextStyle(fontFamily: 'Ahem', fontSize: 20),
    400, TextDirection.ltr, TextScaler.noScaling, false, options, false,
  );
  test('word scale targets only the active lexical word, not its syllables or line', () {
    const options = LiveLyricsOptions(true, 'custom', 1, {'scale', 'emphasis', 'glow'});
    final layout = layoutFor(options);
    final repaint = ValueNotifier<int>(0);
    addTearDown(layout.dispose);
    addTearDown(repaint.dispose);
    final painter = KaraokePainter(layout, words, () => Duration.zero,
      repaint, options, () => 0, () {});
    expect(layout.wordGroups.length, 2);
    final first = painter.motionRegionsAt(const Duration(seconds: 1));
    expect(first, hasLength(1));
    expect(first.single.$1, layout.wordGroups.first.$3.single.toRect());
    expect(first.single.$2, greaterThan(1.0));
    expect(first.single.$3, lessThan(0.0));
    final next = painter.motionRegionsAt(const Duration(seconds: 3));
    expect(next, hasLength(1));
    expect(next.single.$1, layout.wordGroups.last.$3.single.toRect());
    expect(painter.motionRegionsAt(const Duration(seconds: 5)), isEmpty);
  });

  test('adaptive word motion honors glyph stagger and never moves the next word', () {
    const options = LiveLyricsOptions(true, 'custom', 1,
      {'scale', 'emphasis', 'adaptive'},
      tuning: AdaptiveLyricsTuning(values: {'minMs': 300, 'fullMs': 1000, 'stagger': 100}));
    final layout = layoutFor(options);
    final repaint = ValueNotifier<int>(0);
    addTearDown(layout.dispose);
    addTearDown(repaint.dispose);
    final painter = KaraokePainter(layout, words, () => Duration.zero,
      repaint, options, () => 0, () {});
    final regions = painter.motionRegionsAt(const Duration(milliseconds: 350));
    expect(regions, isNotEmpty);
    expect(regions.length, lessThan(5));
    final nextWord = layout.wordGroups.last.$3.single.toRect();
    expect(regions.every((r) => !r.$1.overlaps(nextWord)), isTrue);
  });
}
