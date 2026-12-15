import 'dart:ui' as ui;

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

  test('large adaptive accents do not widen individual letter slots', () {
    const options = LiveLyricsOptions(true, 'custom', 1,
      {'scale', 'emphasis', 'adaptive', 'glow'},
      tuning: AdaptiveLyricsTuning(values: {'minMs': 300, 'fullMs': 500,
        'scale': 35, 'stagger': 40}));
    final layout = layoutFor(options);
    final repaint = ValueNotifier<int>(0);
    addTearDown(layout.dispose);
    addTearDown(repaint.dispose);
    final painter = KaraokePainter(layout, words, () => Duration.zero,
      repaint, options, () => 0, () {});
    final regions = painter.motionRegionsAt(const Duration(milliseconds: 1400));
    expect(regions, isNotEmpty);
    expect(regions.any((r) => r.$2 > 1), isTrue);
    for(final region in regions) {
      expect(painter.horizontalScale(region.$1, region.$2, glyph: true), 1.0);
    }
  });

  test('word growth reserves room for adjacent words even at extreme scale', () {
    const options = LiveLyricsOptions(true, 'custom', 1, {'scale'});
    final layout = layoutFor(options);
    final repaint = ValueNotifier<int>(0);
    addTearDown(layout.dispose);
    addTearDown(repaint.dispose);
    final painter = KaraokePainter(layout, words, () => Duration.zero,
      repaint, options, () => 0, () {});
    final first = layout.wordGroups.first.$3.single.toRect();
    final second = layout.wordGroups.last.$3.single.toRect();
    Rect expanded(Rect r) => Rect.fromCenter(center:r.center,
      width:r.width*painter.horizontalScale(r,1.35,glyph:false),height:r.height);
    expect(expanded(first).overlaps(expanded(second)),isFalse);
  });


  test('rasterizing an animated word leaves the earlier word pixel-identical', () async {
    const normal = LiveLyricsOptions(true, 'custom', 1, {'fluid'});
    const animated = LiveLyricsOptions(true, 'custom', 1,
      {'fluid', 'scale', 'emphasis', 'adaptive', 'glow'},
      tuning: AdaptiveLyricsTuning(values: {'minMs': 300, 'fullMs': 500, 'scale': 35}));
    final repaint=ValueNotifier<int>(0);
    addTearDown(repaint.dispose);
    final baseline=layoutFor(normal), motion=layoutFor(animated);
    addTearDown(baseline.dispose);
    addTearDown(motion.dispose);
    const time=Duration(milliseconds: 3200);
    Future<List<int>> raster(KaraokeLayout layout,LiveLyricsOptions options) async {
      final recorder=ui.PictureRecorder();
      final canvas=Canvas(recorder)..translate(24,40);
      KaraokePainter(layout,words,()=>time,repaint,options,()=>0,() {})
        .paint(canvas,Size(layout.width,layout.height));
      final picture=recorder.endRecording();
      final image=picture.toImageSync(448,112);
      try {
        final bytes=await image.toByteData(format:ui.ImageByteFormat.rawRgba);
        return bytes!.buffer.asUint8List().toList();
      } finally {
        image.dispose();
        picture.dispose();
      }
    }
    final original=await raster(baseline,normal);
    final updated=await raster(motion,animated);
    final first=baseline.wordGroups.first.$3.single.toRect().shift(const Offset(24,40));
    // Keep away from the adjacent word's legitimate soft glow.
    final lastX=(first.right-12).floor();
    var nonzero=0;
    for(var y=first.top.floor();y<first.bottom.ceil();y++){
      for(var x=first.left.ceil();x<lastX;x++){
        final i=(y*448+x)*4;
        if(original[i+3]>0)nonzero++;
        expect(updated[i+3],original[i+3],reason:'unrelated word alpha at $x,$y');
      }
    }
    expect(nonzero,greaterThan(0));
    expect(updated, isNot(equals(original)));
  });

}
