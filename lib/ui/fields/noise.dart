import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Готовый шум для «Живого света». Раньше шейдер считал случайное число заново для каждого узла: больше 50 раз
/// на пиксель поля и 4 раза на пиксель окна. Теперь это чтения из двух маленьких текстур.
/// Альфа всегда 255: так данные не зависят от того, умножает ли движок цвет на прозрачность
class FieldsNoise {
  FieldsNoise._();
  static const size = 256;

  /// Узлы решётки от -64 до 191 с теми же значениями, что у прежней формулы: R — узел (x, y), G — сосед (x + 1, y)
  static ui.Image? lattice;

  /// Белый шум зерна: три независимых канала
  static ui.Image? grain;

  static Future<void> load() async {
    lattice ??= await _image((x, y) => (_hash(_at(x), _at(y)), _hash(_at((x + 1) % size), _at(y)), 0));
    final r = math.Random(7);
    grain ??= await _image((_, __) => (r.nextDouble(), r.nextDouble(), r.nextDouble()));
  }

  static double _at(int i) => (i < 192 ? i : i - size).toDouble();

  static Future<ui.Image> _image((double, double, double) Function(int x, int y) f) {
    final b = Uint8List(size * size * 4);
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final (r, g, bl) = f(x, y);
        final i = (y * size + x) * 4;
        b[i] = (r * 255).round();
        b[i + 1] = (g * 255).round();
        b[i + 2] = (bl * 255).round();
        b[i + 3] = 255;
      }
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(b, size, size, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }

  static final _f = Float32List(1);
  static double _r(double v) {
    _f[0] = v;
    return _f[0];
  }

  /// hash12 из шейдера с той же точностью float32
  static double _hash(double x, double y) {
    double fract(double v) => _r(v - v.floorToDouble());
    final k = _r(0.1031), a = fract(_r(x * k)), b = fract(_r(y * k));
    // p3 = (a, b, a); dot(p3, p3.yzx + 33.33)
    final m = _r(33.33), bm = _r(b + m), am = _r(a + m);
    final d = _r(_r(_r(a * bm) + _r(b * am)) + _r(a * am));
    final p = _r(a + d), q = _r(b + d);
    return fract(_r(_r(p + q) * p));
  }
}
