import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/store.dart';
import 'aura.dart';
import 'theme.dart';

/// Тема «Призма»: фон shaders/prism.frag — свет, прошедший через стекло: две огромные световые линзы
/// на почти чёрном, радужная кайма по кромке и плёночное зерно поверх. Палитры — по мотивам
/// шумовых градиентов: Кобальт (линзы с радугой), Аметист (фиолетово-розовое облако), Жар (красно-оранжевое
/// на чёрном) и «По обложке» — та же форма в оттенках текущей обложки.

@immutable
class PrismPalette {
  final Color bg, deep, body, core;

  /// Сила радужной каймы 0..1 и резкость кромки (1 — линза, 0 — облако)
  final double fringe, sharp;

  /// Акцент темы — если человек не выбрал свой
  final Color accent;

  const PrismPalette(this.bg, this.deep, this.body, this.core, this.fringe, this.sharp, this.accent);

  static const cobalt = PrismPalette(
      Color(0xFF05060E), Color(0xFF1A2470), Color(0xFF4A6BEA), Color(0xFFE6ECFF), 1, 1, Color(0xFF8FA8FF));
  static const amethyst = PrismPalette(
      Color(0xFF0B0914), Color(0xFF2B2290), Color(0xFF6A63F0), Color(0xFFE7C9F2), 0.25, 0.15, Color(0xFFC6A8FF));
  static const ember = PrismPalette(
      Color(0xFF050302), Color(0xFF5A0E06), Color(0xFFF0300F), Color(0xFFFF8A3D), 0.35, 0.35, Color(0xFFFF7A45));

  /// Варианты для настроек: id, подпись, палитра (null — по обложке)
  static const choices = <(String, String, PrismPalette?)>[
    ('cobalt', 'Кобальт', cobalt),
    ('amethyst', 'Аметист', amethyst),
    ('ember', 'Жар', ember),
    ('cover', 'По обложке', null),
  ];

  static String idOf(Settings s) {
    final id = s.viewOf('ambient.prism', 'cobalt');
    return choices.any((c) => c.$1 == id) ? id : 'cobalt';
  }

  /// Готовая палитра по id; для «По обложке» — null
  static PrismPalette? fixed(String id) => choices.firstWhere((c) => c.$1 == id, orElse: () => choices.first).$3;

  /// Та же форма в цветах обложки: самый сочный цвет зон — основной свет, фон — почти чёрный в его тон
  static PrismPalette fromMesh(MeshColors m) {
    var best = m.c.first;
    var score = -1.0;
    for (final c in m.c) {
      final h = HSVColor.fromColor(c);
      final s = h.saturation * (0.4 + h.value);
      if (s > score) {
        score = s;
        best = c;
      }
    }
    final h = HSLColor.fromColor(best);
    // Серая обложка — свет остаётся кобальтовым, а не грязно-серым
    if (h.saturation < 0.12) return cobalt;
    HSLColor at(double dh, double s, double l) => HSLColor.fromAHSL(1, (h.hue + dh) % 360, s, l);
    return PrismPalette(
      at(0, 0.45, 0.03).toColor(),
      at(-8, 0.7, 0.22).toColor(),
      at(0, 0.8, 0.58).toColor(),
      at(12, 0.9, 0.93).toColor(),
      0.8,
      0.85,
      at(0, 0.85, 0.72).toColor(),
    );
  }

  static PrismPalette lerp(PrismPalette a, PrismPalette b, double t) => PrismPalette(
        Color.lerp(a.bg, b.bg, t)!,
        Color.lerp(a.deep, b.deep, t)!,
        Color.lerp(a.body, b.body, t)!,
        Color.lerp(a.core, b.core, t)!,
        ui.lerpDouble(a.fringe, b.fringe, t)!,
        ui.lerpDouble(a.sharp, b.sharp, t)!,
        Color.lerp(a.accent, b.accent, t)!,
      );

  bool same(PrismPalette o) =>
      o.bg == bg && o.deep == deep && o.body == body && o.core == core && o.fringe == fringe && o.sharp == sharp;
}

/// Акцент с учётом темы: свой выбранный — всегда главнее; иначе у «Призмы» с готовой палитрой — её акцент
Color themeAccent(Settings s) {
  final own = C.parseAccent(s.view['accent']);
  if (own != null) return own;
  if (s.viewOf('ambient.style', 'aura') == 'prism') {
    final p = PrismPalette.fixed(PrismPalette.idOf(s));
    if (p != null) return p.accent;
  }
  return C.defaultAccent;
}

/// Загрузка шейдера и текстуры зерна — один раз на всё приложение
class PrismShader {
  static ui.FragmentProgram? program;
  static ui.Image? grain;
  static bool _asked = false;

  static void ensure() {
    if (_asked) return;
    _asked = true;
    _load();
  }

  static Future<void> _load() async {
    try {
      program = await ui.FragmentProgram.fromAsset('shaders/prism.frag');
    } catch (e) {
      debugPrint('Призма: шейдер не загрузился: $e');
    }
    try {
      grain = await _makeGrain();
    } catch (e) {
      debugPrint('Призма: зерно не создалось: $e');
    }
  }

  /// Плёночное зерно 256×256 вокруг середины серого: в режиме «перекрытие» серый не меняет картинку,
  /// светлее/темнее — добавляют зерно. Каналы чуть расходятся — зерно цветное, как на плёнке
  static Future<ui.Image> _makeGrain() {
    const n = 256;
    final rnd = math.Random(7);
    final px = Uint8List(n * n * 4);
    for (var i = 0; i < n * n; i++) {
      final mono = rnd.nextDouble();
      for (var ch = 0; ch < 3; ch++) {
        final v = mono * 0.8 + rnd.nextDouble() * 0.2;
        px[i * 4 + ch] = (127.5 + (v - 0.5) * 2 * 0.22 * 127.5).round().clamp(0, 255);
      }
      px[i * 4 + 3] = 255;
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, n, n, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }
}

class PrismPainter extends CustomPainter {
  final ValueListenable<double> clock;
  final PrismPalette Function() palette;
  final double glow;
  final double dpr;
  PrismPainter({required this.clock, required this.palette, required this.dpr, this.glow = 1, required Listenable repaint})
      : super(repaint: repaint) {
    PrismShader.ensure();
  }

  ui.FragmentShader? _shader;

  /// Форма — крупная и мягкая, поэтому шейдер считается в кадре в 4 раза меньше; зерно — во всё разрешение
  static const _down = 4.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final pal = palette();
    final program = PrismShader.program;
    if (program == null) {
      // Пока шейдер грузится — то же настроение простым градиентом
      canvas.drawRect(Offset.zero & size, Paint()..color = pal.bg);
      final c = size.center(Offset.zero);
      final r = size.shortestSide * 0.7;
      canvas.drawCircle(c, r, Paint()..shader = ui.Gradient.radial(c, r, [pal.body.withValues(alpha: 0.55), pal.body.withValues(alpha: 0)]));
    } else {
      final sw = math.max(1, (size.width / _down).ceil());
      final sh = math.max(1, (size.height / _down).ceil());
      final s = _shader ??= program.fragmentShader();
      var i = 0;
      void f(double v) => s.setFloat(i++, v);
      void col(Color c) {
        f(c.r);
        f(c.g);
        f(c.b);
      }

      f(sw.toDouble());
      f(sh.toDouble());
      f(clock.value);
      col(pal.bg);
      col(pal.deep);
      col(pal.body);
      col(pal.core);
      f(pal.fringe);
      f(pal.sharp);
      f(glow);
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(Rect.fromLTWH(0, 0, sw.toDouble(), sh.toDouble()), Paint()..shader = s);
      final img = rec.endRecording().toImageSync(sw, sh);
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, sw.toDouble(), sh.toDouble()),
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.medium,
      );
      img.dispose();
    }
    final grain = PrismShader.grain;
    if (grain != null) {
      // Одно зерно — один физический пиксель; рисунок зерна сдвигается 12 раз в секунду времени фона
      final frame = (clock.value * 12).floor();
      final dx = (frame * 97) % 256, dy = (frame * 61) % 256;
      final m = Matrix4.identity()
        ..scale(1 / dpr, 1 / dpr)
        ..translate(dx.toDouble(), dy.toDouble());
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..blendMode = BlendMode.overlay
          ..shader = ImageShader(grain, TileMode.repeated, TileMode.repeated, m.storage),
      );
    }
  }

  @override
  bool shouldRepaint(PrismPainter oldDelegate) => true;
}
