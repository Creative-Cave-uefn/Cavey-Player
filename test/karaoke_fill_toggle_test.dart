import 'dart:ui' as ui;
import 'package:cave_player/core/lyrics.dart';
import 'package:cave_player/ui/karaoke_render.dart';
import 'package:cave_player/ui/live_lyrics_options.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('non-fluid karaoke paints the full line before and during syllables', () async {
    const words = [
      KWord(0, 2, Duration.zero, Duration(seconds: 1)),
      KWord(2, 5, Duration(seconds: 1), Duration(seconds: 2)),
    ];
    const opts = LiveLyricsOptions(true, 'custom', 1, {});
    final layout = KaraokeLayout.build('Hello', words,
      const TextStyle(fontFamily: 'Ahem', fontSize: 24), 160,
      TextDirection.ltr, TextScaler.noScaling, false, opts, false);
    final frame = ValueNotifier<int>(0);
    addTearDown(layout.dispose);
    addTearDown(frame.dispose);

    Future<List<int>> pixels(Duration t) async {
      final painter = KaraokePainter(layout, words, () => t, frame, opts, () => 0.0, () {});
      final recorder = ui.PictureRecorder();
      painter.paint(Canvas(recorder), const Size(160, 50));
      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(160, 50);
        try {
          final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes).toList();
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
      }
    }

    final start = await pixels(Duration.zero);
    final middle = await pixels(const Duration(milliseconds: 1250));
    expect(start.any((v) => v != 0), isTrue);
    expect(middle, orderedEquals(start));
  });
}
