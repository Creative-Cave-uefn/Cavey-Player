import 'dart:math' as math;
import 'dart:ui';

/// OKLab / OKLCH (Björn Ottosson): перцептивно ровное пространство. Палитры смешиваются здесь,
/// а не в sRGB — поэтому переходы между насыщенными цветами не проходят через грязно-серое и коричневое.

double srgbToLinear(double c) => c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
double linearToSrgb(double c) => c <= 0.0031308 ? c * 12.92 : 1.055 * math.pow(c, 1 / 2.4) - 0.055;

/// Цвет в OKLab: L — светлота 0..1, a/b — оттенок
class Lab {
  final double l, a, b;
  const Lab(this.l, this.a, this.b);

  double get chroma => math.sqrt(a * a + b * b);

  /// Оттенок в градусах 0..360
  double get hue => (math.atan2(b, a) * 180 / math.pi + 360) % 360;

  static Lab lch(double l, double c, double hueDeg) {
    final h = hueDeg * math.pi / 180;
    return Lab(l, c * math.cos(h), c * math.sin(h));
  }

  Lab withL(double v) => Lab(v, a, b);
  Lab withLch({double? l, double? c, double? h}) => lch(l ?? this.l, c ?? chroma, h ?? hue);

  static Lab lerp(Lab x, Lab y, double t) => Lab(x.l + (y.l - x.l) * t, x.a + (y.a - x.a) * t, x.b + (y.b - x.b) * t);

  double distance(Lab o) {
    final dl = l - o.l, da = a - o.a, db = b - o.b;
    return math.sqrt(dl * dl + da * da + db * db);
  }

  static Lab fromLinear(double r, double g, double bl) {
    final l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * bl;
    final m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * bl;
    final s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * bl;
    final l_ = _cbrt(l), m_ = _cbrt(m), s_ = _cbrt(s);
    return Lab(
      0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
      1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
      0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_,
    );
  }

  static Lab fromColor(Color c) => fromLinear(srgbToLinear(c.r), srgbToLinear(c.g), srgbToLinear(c.b));

  /// Линейный RGB (может выйти за 0..1 — см. [toLinearInGamut])
  (double, double, double) toLinearRaw() {
    final l_ = l + 0.3963377774 * a + 0.2158037573 * b;
    final m_ = l - 0.1055613458 * a - 0.0638541728 * b;
    final s_ = l - 0.0894841775 * a - 1.2914855480 * b;
    final l3 = l_ * l_ * l_, m3 = m_ * m_ * m_, s3 = s_ * s_ * s_;
    return (
      4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
      -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
      -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3,
    );
  }

  static bool _inGamut((double, double, double) c) {
    const e = 1e-4;
    return c.$1 >= -e && c.$1 <= 1 + e && c.$2 >= -e && c.$2 <= 1 + e && c.$3 >= -e && c.$3 <= 1 + e;
  }

  /// Gamut mapping: цвет вне sRGB теряет насыщенность (а не светлоту и не оттенок), пока не войдёт в охват
  Lab inGamut() {
    if (_inGamut(toLinearRaw())) return this;
    var lo = 0.0, hi = chroma;
    final h = hue;
    for (var i = 0; i < 18; i++) {
      final mid = (lo + hi) / 2;
      if (_inGamut(lch(l, mid, h).toLinearRaw())) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lch(l.clamp(0.0, 1.0), lo, h);
  }

  (double, double, double) toLinearInGamut() {
    final c = inGamut().toLinearRaw();
    return (c.$1.clamp(0.0, 1.0), c.$2.clamp(0.0, 1.0), c.$3.clamp(0.0, 1.0));
  }

  Color toColor() {
    final c = toLinearInGamut();
    return Color.from(alpha: 1, red: linearToSrgb(c.$1), green: linearToSrgb(c.$2), blue: linearToSrgb(c.$3));
  }

  @override
  String toString() => 'Lab(${l.toStringAsFixed(3)}, C=${chroma.toStringAsFixed(3)}, h=${hue.toStringAsFixed(0)})';
}

double _cbrt(double x) => x < 0 ? -math.pow(-x, 1 / 3).toDouble() : math.pow(x, 1 / 3).toDouble();

/// Кратчайшая разница оттенков в градусах (-180..180)
double hueDelta(double from, double to) => ((to - from + 540) % 360) - 180;
