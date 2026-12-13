import 'dart:io';
import 'dart:typed_data';
import 'package:cave_player/core/beat_map.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bounded file analysis matches original byte analysis', () async {
    final dir = await Directory.systemTemp.createTemp('cavey-beat-');
    try {
      final raw = Uint8List(40 * 12 * 301 + 7);
      final data = ByteData.sublistView(raw);
      for (var i = 0; i + 4 <= raw.length; i += 4) {
        data.setFloat32(i, ((i ~/ 4) % 103) / 103.0, Endian.little);
      }
      final f = await File('${dir.path}/test.raw').writeAsBytes(raw);
      final original = BeatMap.fromBands(raw)!;
      final streamed = BeatMap.fromBandFile(f.path)!;
      expect(streamed.onset, orderedEquals(original.onset));
      expect(streamed.level, orderedEquals(original.level));
      expect(streamed.mid, orderedEquals(original.mid));
      expect(streamed.high, orderedEquals(original.high));
      expect(streamed.memoryBytes, 301 * 16);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
