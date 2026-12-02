import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// «Переливы»: GPU-шейдер shaders/aura.frag — размытые радужные дуги на тёмном фоне.
/// Им рисуется фон Cavey Wrapped и (если выбрано в «Внешнем виде») фон всего плеера.

/// Четыре цвета полос и цвет фона
@immutable
class AuraColors {
  final Color c0, c1, c2, c3, bg;
  const AuraColors(this.c0, this.c1, this.c2, this.c3, this.bg);

  /// Как в Spotify Wrapped 2026: лаванда, бирюза, коралл, зелень на почти чёрном зелёном
  static const wrapped = AuraColors(Color(0xFF9C8CFF), Color(0xFF5CE1FF), Color(0xFFFF4D5E), Color(0xFF7BD35A), Color(0xFF0B110B));

  static AuraColors lerp(AuraColors a, AuraColors b, double t) => AuraColors(
        Color.lerp(a.c0, b.c0, t)!,
        Color.lerp(a.c1, b.c1, t)!,
        Color.lerp(a.c2, b.c2, t)!,
        Color.lerp(a.c3, b.c3, t)!,
        Color.lerp(a.bg, b.bg, t)!,
      );

  /// Палитра из одного цвета (друг, профиль без картинки): соседние оттенки по кругу
  static AuraColors fromSeed(Color seed) {
    final h = HSLColor.fromColor(seed).hue;
    Color at(double dh) => HSLColor.fromAHSL(1, (h + dh) % 360, 0.85, 0.64).toColor();
    return AuraColors(at(0), at(48), at(160), at(-62), HSLColor.fromAHSL(1, h, 0.35, 0.055).toColor());
  }

  bool same(AuraColors o) => o.c0 == c0 && o.c1 == c1 && o.c2 == c2 && o.c3 == c3 && o.bg == bg;
}

/// Палитра по картинке (обложке): четыре самых заметных оттенка, сделанные сочными, и тёмный фон
/// в тон главному. Серую картинку красим фирменной палитрой Wrapped
Future<AuraColors> auraColorsOf(ui.Image img) async {
  try {
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return AuraColors.wrapped;
    const bins = 24;
    final weight = List<double>.filled(bins, 0);
    final hueSum = List<double>.filled(bins, 0);
    final w = img.width, h = img.height;
    final step = math.max(1, (w * h / 4000).floor());
    for (var i = 0; i < w * h; i += step) {
      final o = i * 4;
      final c = Color.fromARGB(255, data.getUint8(o), data.getUint8(o + 1), data.getUint8(o + 2));
      final hsv = HSVColor.fromColor(c);
      final k = hsv.saturation * hsv.saturation * hsv.value;
      if (k < 0.02) continue;
      final b = (hsv.hue / 360 * bins).floor() % bins;
      weight[b] += k;
      hueSum[b] += hsv.hue * k;
    }
    final total = weight.fold<double>(0, (a, b) => a + b);
    if (total < 3) return AuraColors.wrapped;
    final order = List<int>.generate(bins, (i) => i)..sort((a, b) => weight[b].compareTo(weight[a]));
    final hues = <double>[];
    for (final b in order) {
      if (weight[b] < total * 0.03) break;
      final hue = hueSum[b] / weight[b];
      // Слишком близкие оттенки не берём: нужна радуга, а не четыре одинаковых полосы
      if (hues.any((x) => ((x - hue).abs() % 360) < 28 || 360 - ((x - hue).abs() % 360) < 28)) continue;
      hues.add(hue);
      if (hues.length == 4) break;
    }
    // Не хватает оттенков — достраиваем по кругу от главного
    const extra = [52.0, 170.0, -64.0, 110.0];
    for (var i = 0; hues.length < 4; i++) {
      hues.add((hues.first + extra[i % extra.length]) % 360);
    }
    Color vivid(double hue) => HSLColor.fromAHSL(1, hue, 0.86, 0.64).toColor();
    return AuraColors(vivid(hues[0]), vivid(hues[1]), vivid(hues[2]), vivid(hues[3]), HSLColor.fromAHSL(1, hues[0], 0.38, 0.055).toColor());
  } catch (_) {
    return AuraColors.wrapped;
  }
}

/// Скомпилированный шейдер; null — ещё грузится или не загрузился (тогда рисуется запасной фон)
class AuraShader {
  static ui.FragmentProgram? program;
  static bool _asked = false;

  static void ensure() {
    if (_asked) return;
    _asked = true;
    _load();
  }

  static Future<void> _load() async {
    try {
      program = await ui.FragmentProgram.fromAsset('shaders/aura.frag');
    } catch (e) {
      debugPrint('Переливы: шейдер не загрузился: $e');
    }
  }
}

/// Рисует переливы. Всё, что меняется каждый кадр, читается через функции в момент отрисовки
class AuraPainter extends CustomPainter {
  final ValueListenable<double> clock;
  final AuraColors Function() colors;

  /// Удар и громкость музыки сейчас, 0..1
  final (double, double) Function() pulse;
  final double Function() swirl;
  final double seed;
  final double grain;
  final double glow;
  AuraPainter({
    required this.clock,
    required this.colors,
    required this.pulse,
    required this.swirl,
    this.seed = 0,
    this.grain = 1,
    this.glow = 1,
    required Listenable repaint,
  }) : super(repaint: repaint) {
    AuraShader.ensure();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final pal = colors();
    final program = AuraShader.program;
    if (program == null) {
      _fallback(canvas, size, pal);
      return;
    }
    final (beat, level) = pulse();
    final views = ui.PlatformDispatcher.instance.views;
    final dpr = views.isEmpty ? 1.0 : views.first.devicePixelRatio;
    final s = _shader ??= program.fragmentShader();
    var i = 0;
    void f(double v) => s.setFloat(i++, v);
    void c(Color col) {
      f(col.r);
      f(col.g);
      f(col.b);
    }

    f(size.width);
    f(size.height);
    f(clock.value);
    f(beat);
    f(level);
    c(pal.c0);
    c(pal.c1);
    c(pal.c2);
    c(pal.c3);
    c(pal.bg);
    f(grain);
    f(seed);
    f(swirl());
    f(dpr);
    f(glow);
    canvas.drawRect(Offset.zero & size, Paint()..shader = s);
  }

  /// Один шейдер на художника: значения uniform-ов меняются каждый кадр, сам объект — нет
  ui.FragmentShader? _shader;

  /// Пока шейдер грузится: фон и два мягких пятна
  void _fallback(Canvas canvas, Size size, AuraColors pal) {
    canvas.drawRect(Offset.zero & size, Paint()..color = pal.bg);
    final t = clock.value;
    for (final (col, y, ph) in [(pal.c0, 0.0, 0.0), (pal.c2, 1.0, 2.0)]) {
      final c = Offset(size.width * (0.5 + 0.2 * math.sin(t * 0.2 + ph)), size.height * y);
      final r = size.longestSide * 0.6;
      canvas.drawCircle(
        c,
        r,
        Paint()..shader = ui.Gradient.radial(c, r, [col.withValues(alpha: 0.45), col.withValues(alpha: 0)]),
      );
    }
  }

  @override
  bool shouldRepaint(AuraPainter old) => true;
}
