import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Prepare straight RGBA textures on the CPU, independently of GPU readback
/// and color filters. The existing native shader still draws all four layers.
const profileTextureSide = 96;

String ambientAverageRgb(Uint8List rgba) {
  int r = 0, g = 0, b = 0, weight = 0;
  for (int i = 0; i + 3 < rgba.length; i += 4) {
    final a = rgba[i + 3];
    r += rgba[i] * a; g += rgba[i + 1] * a; b += rgba[i + 2] * a; weight += a;
  }
  if (weight == 0) return '#000000';
  String hex(int n) => (n / weight).round().clamp(0, 255).toInt().toRadixString(16).padLeft(2, '0');
  return '#${hex(r)}${hex(g)}${hex(b)}'.toUpperCase();
}

List<Uint8List> profileTexturePixels(Uint8List source, int width, int height) {
  if (width <= 0 || height <= 0 || source.length != width * height * 4) {
    throw ArgumentError('Invalid RGBA artwork');
  }
  const n = profileTextureSide;
  const crops = <List<double>>[
    [0, 0, 1, 1], [0, 0, .55, .55], [.45, .45, .55, .55], [.45, 0, .55, .55],
  ];
  final result = <Uint8List>[];
  for (var k = 0; k < crops.length; k++) {
    final crop = crops[k];
    var rgb = Uint8List(n * n * 3);
    for (var y = 0; y < n; y++) {
      final sy = ((crop[1] + (y + .5) / n * crop[3]) * height).floor().clamp(0, height - 1).toInt();
      for (var x = 0; x < n; x++) {
        final sx = ((crop[0] + (x + .5) / n * crop[2]) * width).floor().clamp(0, width - 1).toInt();
        final p = (sy * width + sx) * 4, q = (y * n + x) * 3;
        final a = source[p + 3] / 255;
        rgb[q] = (source[p] * a + 14 * (1 - a)).round();
        rgb[q + 1] = (source[p + 1] * a + 17 * (1 - a)).round();
        rgb[q + 2] = (source[p + 2] * a + 34 * (1 - a)).round();
      }
    }
    final radius = k == 0 ? 8 : 6;
    for (var pass = 0; pass < 3; pass++) {
      rgb = _blurAxis(_blurAxis(rgb, n, radius, true), n, radius, false);
    }
    final rgba = Uint8List(n * n * 4);
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final p = (y * n + x) * 3, q = (y * n + x) * 4;
        final l = .2126 * rgb[p] + .7152 * rgb[p + 1] + .0722 * rgb[p + 2];
        for (var c = 0; c < 3; c++) {
          rgba[q + c] = ((l + (rgb[p + c] - l) * 1.45 - 128) * 1.15 + 128).round().clamp(0, 255).toInt();
        }
        final dx = (x + .5 - n / 2) / (n / 2), dy = (y + .5 - n / 2) / (n / 2);
        final t = math.sqrt(dx * dx + dy * dy).clamp(0.0, 1.0);
        rgba[q + 3] = k == 0 ? 255 : (255 * (1 - t * t * (3 - 2 * t))).round();
      }
    }
    result.add(rgba);
  }
  return result;
}

Uint8List _blurAxis(Uint8List src, int n, int radius, bool horizontal) {
  final dst = Uint8List(src.length);
  for (int line = 0; line < n; line++) {
    for (int c = 0; c < 3; c++) {
      int at(int p) {
        final q = p.clamp(0, n - 1).toInt();
        return horizontal ? (line * n + q) * 3 + c : (q * n + line) * 3 + c;
      }
      int sum = 0;
      for (int k = -radius; k <= radius; k++) sum += src[at(k)];
      for (int p = 0; p < n; p++) {
        dst[at(p)] = (sum / (radius * 2 + 1)).round();
        sum += src[at(p + radius + 1)] - src[at(p - radius)];
      }
    }
  }
  return dst;
}

({List<Uint8List> pngs, String sourceColor, String textureColor}) prepareProfileTextures(
  ({Uint8List bytes, int width, int height}) job,
) {
  final layers = profileTexturePixels(job.bytes, job.width, job.height);
  return (
    pngs: [for (final layer in layers) Uint8List.fromList(img.encodePng(
      img.Image.fromBytes(width: profileTextureSide, height: profileTextureSide,
        bytes: layer.buffer, numChannels: 4),
    ))],
    sourceColor: ambientAverageRgb(job.bytes),
    textureColor: ambientAverageRgb(layers.first),
  );
}
