import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'package:cave_player/mobile/mobile_ambient_pixels.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('red artwork stays red in all four existing shader textures', () {
    final input = Uint8List.fromList(List.generate(4 * 4, (_) => [230, 15, 20, 255]).expand((x) => x).toList());
    final layers = profileTexturePixels(input, 4, 4);
    expect(layers.length, 4);
    for (final layer in layers) {
      final at = (48 * profileTextureSide + 48) * 4;
      expect(layer[at], greaterThan(layer[at + 1]));
      expect(layer[at], greaterThan(layer[at + 2]));
      expect(layer[at + 3], greaterThan(240));
    }
    expect(layers.first[3], 255);
    expect(layers[1][3], 0);
    expect(ambientAverageRgb(input), '#E60F14');
    final prepared = prepareProfileTextures((bytes: input, width: 4, height: 4));
    expect(prepared.pngs.length, 4);
    for (final png in prepared.pngs) {
      final image = img.decodePng(png)!;
      final center = image.getPixel(48, 48);
      expect(center.r, greaterThan(center.g));
      expect(center.r, greaterThan(center.b));
    }
  });
  test('transparent source is composited, not interpreted as green RGB', () {
    final input = Uint8List.fromList([0, 255, 0, 0]);
    final base = profileTexturePixels(input, 1, 1).first;
    expect(base[1], lessThan(64));
    expect(base[3], 255);
  });
}
