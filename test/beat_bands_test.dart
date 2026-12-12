import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cave_player/core/beat_map.dart';
import 'package:flutter_test/flutter_test.dart';

/// Три полосы из ffmpeg (f32le, три канала квадратов сигнала): удары в низах находятся,
/// громкость середины и верхов идёт своей жизнью
void main() {
  test('fromBands finds bass hits and separates mid/high levels', () {
    const rate = 2000, secs = 10;
    final n = rate * secs;
    final raw = ByteData(n * 12);
    for (var i = 0; i < n; i++) {
      final t = i / rate;
      // Бочка раз в полсекунды: короткая вспышка энергии на фоне тихого баса
      final kick = (t % 0.5) < 0.04 ? 0.5 : 0.002;
      // Середина ровная, верха нарастают ко второй половине
      final mid = 0.05;
      final high = t < secs / 2 ? 0.0005 : 0.05;
      raw.setFloat32((i * 3) * 4, kick, Endian.little);
      raw.setFloat32((i * 3 + 1) * 4, mid, Endian.little);
      raw.setFloat32((i * 3 + 2) * 4, high, Endian.little);
    }
    final m = BeatMap.fromBands(raw.buffer.asUint8List())!;
    expect(m.onset.length, secs * 1000 ~/ BeatMap.frameMs);
    expect(m.mid.length, m.onset.length);
    // На ударах — вспышка, между ними — тихо
    expect(m.pulseAt(2000 + 10), greaterThan(0.5));
    expect(m.pulseAt(2000 + 300), lessThan(0.1));
    // Верха тихие в начале и громкие в конце
    expect(m.highAt(1000), lessThan(0.4));
    expect(m.highAt(9000), greaterThan(0.9));
    expect(m.midAt(5000), closeTo(1.0, 0.01));
    expect(math.max(0, m.levelAt(2010)), greaterThan(m.levelAt(2300)));
  });
}
