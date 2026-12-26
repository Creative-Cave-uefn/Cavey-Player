import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/store.dart';
import 'aura.dart';
import 'fields/oklab.dart';
import 'fields/palette.dart';
import 'theme.dart';

/// Геометрия «Призмы» не зависит от палитры. Старые настройки без этого
/// ключа используют две линзы — исходную форму «Кобальта» и «По обложке».
enum PrismForm {
  flare('Блик', .15),
  lenses('Две линзы', 1);

  const PrismForm(this.label, this.sharp);

  final String label;
  final double sharp;
  static const settingsKey = 'ambient.prismForm';

  static PrismForm parse(String? id) =>
      id == flare.name ? flare : lenses;

  static PrismForm of(Settings s) => parse(s.view[settingsKey]);
}

/// Цвета «Призмы» (shaders/prism.frag), отдельно от формы свечения.
@immutable
class PrismPalette {
  final Color bg, deep, body, core;

  /// Доля спектральных оттенков каймы линз (0 — только цвета палитры).
  final double fringe;

  /// Акцент темы — если человек не выбрал свой
  final Color accent;

  const PrismPalette(this.bg, this.deep, this.body, this.core, this.fringe, this.accent);

  static const cobalt = PrismPalette(
      Color(0xFF05060E), Color(0xFF1A2470), Color(0xFF4A6BEA), Color(0xFFE6ECFF), 1, Color(0xFF8FA8FF));
  static const amethyst = PrismPalette(
      Color(0xFF0B0914), Color(0xFF2B2290), Color(0xFF6A63F0), Color(0xFFE7C9F2), 0.25, Color(0xFFC6A8FF));
  static const ember = PrismPalette(
      Color(0xFF050302), Color(0xFF5A0E06), Color(0xFFF0300F), Color(0xFFFF8A3D), 0.35, Color(0xFFFF7A45));

  static const graphite = PrismPalette(
      Color(0xFF08090A), Color(0xFF25282B), Color(0xFF84898E), Color(0xFFE9EAEC), 0, Color(0xFFB4B8BD));
  static const emerald = PrismPalette(
      Color(0xFF030A08), Color(0xFF114B33), Color(0xFF39AA73), Color(0xFFC9F5D7), .12, Color(0xFF78DDA5));
  static const lagoon = PrismPalette(
      Color(0xFF03090D), Color(0xFF104B60), Color(0xFF39ACB9), Color(0xFFC2F5F7), .15, Color(0xFF83E0E7));
  static const amber = PrismPalette(
      Color(0xFF110A04), Color(0xFF634012), Color(0xFFCC932E), Color(0xFFFFE6A7), .12, Color(0xFFF9C96C));
  static const rose = PrismPalette(
      Color(0xFF10060C), Color(0xFF642649), Color(0xFFD2699C), Color(0xFFF9D1E6), .12, Color(0xFFF2A5D1));

  /// Варианты для настроек: id, подпись, палитра (null — по обложке)
  static const choices = <(String, String, PrismPalette?)>[
    ('cobalt', 'Кобальт', cobalt),
    ('amethyst', 'Аметист', amethyst),
    ('ember', 'Жар', ember),
    ('graphite', 'Графит', graphite),
    ('emerald', 'Изумруд', emerald),
    ('lagoon', 'Лагуна', lagoon),
    ('amber', 'Янтарь', amber),
    ('rose', 'Роза', rose),
    ('cover', 'По обложке', null),
  ];

  static String idOf(Settings s) {
    final id = s.viewOf('ambient.prism', 'cobalt');
    return choices.any((c) => c.$1 == id) ? id : 'cobalt';
  }

  /// Готовая палитра по id; для «По обложке» — null
  static PrismPalette? fixed(String id) => choices.firstWhere((c) => c.$1 == id, orElse: () => choices.first).$3;

  /// Use the original artwork, not one exceptionally saturated mesh zone.
  /// Neutral covers stay neutral; no artificial rainbow edge in cover mode.
  static PrismPalette fromArtwork(ArtworkInfo? art) {
    if (art == null || art.clusters.isEmpty) return cobalt;
    final colors = art.clusters;
    if (art.chroma < .027) {
      final tint = colors.first;
      final c = math.min(.012, art.chroma * .65);
      Color neutral(double l, double scale) => Lab.lch(l, c * scale, tint.hue).toColor();
      final light = art.lightness.clamp(0.0, 1.0);
      return PrismPalette(neutral(.075, .2), neutral(.21 + .05 * light, .6),
          neutral(.42 + .22 * light, 1), neutral(.83 + .09 * light, .7),
          0, neutral(.74, 1));
    }
    var primary = colors.first;
    var best = -1.0;
    for (var i = 0; i < colors.length; i++) {
      final c = colors[i];
      final weight = i < art.weights.length ? art.weights[i] : 1 / colors.length;
      final score = weight * math.min(.15, c.chroma) * (.55 + .45 * c.l);
      if (score > best) { best = score; primary = c; }
    }
    // A second significant family adds depth, without inventing complementary colors.
    var secondary = primary;
    var secondScore = 0.0;
    for (var i = 0; i < colors.length; i++) {
      final c = colors[i];
      if (c.chroma < .035 || hueDelta(primary.hue, c.hue).abs() < 30) continue;
      final weight = i < art.weights.length ? art.weights[i] : 1 / colors.length;
      if (weight < .08) continue;
      final score = weight * c.chroma;
      if (score > secondScore) { secondScore = score; secondary = c; }
    }
    final strength = (art.chroma / .09).clamp(.3, 1.0);
    Color shade(Lab source, double l, double factor, double cap) =>
        Lab.lch(l, math.min(cap, source.chroma * factor * strength), source.hue).toColor();
    return PrismPalette(
      shade(primary, .075, .25, .02),
      shade(secondary, .26, .85, .12),
      shade(primary, (.43 + .28 * primary.l).clamp(.43, .71), 1.1, .24),
      shade(secondary, .88, .6, .09),
      0,
      shade(primary, .74, .85, .16),
    );
  }

  /// Fallback for seeds and legacy mesh-only sources.
  static PrismPalette fromMesh(MeshColors m) {
    final colors = m.c.map(Lab.fromColor).toList();
    final count = colors.length;
    return fromArtwork(ArtworkInfo(
      clusters: colors, weights: List.filled(count, 1 / count),
      chroma: colors.fold<double>(0, (v, c) => v + c.chroma) / count,
      lightness: colors.fold<double>(0, (v, c) => v + c.l) / count,
      contrast: 0, detail: 0, brightX: 0, brightY: 0, symmetry: 1,
    ));
  }

  static PrismPalette lerp(PrismPalette a, PrismPalette b, double t) => PrismPalette(
        Color.lerp(a.bg, b.bg, t)!,
        Color.lerp(a.deep, b.deep, t)!,
        Color.lerp(a.body, b.body, t)!,
        Color.lerp(a.core, b.core, t)!,
        ui.lerpDouble(a.fringe, b.fringe, t)!,
        Color.lerp(a.accent, b.accent, t)!,
      );

  bool same(PrismPalette o) =>
      o.bg == bg && o.deep == deep && o.body == body && o.core == core && o.fringe == fringe;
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

/// Загрузка шейдера — один раз на всё приложение
class PrismShader {
  static ui.FragmentProgram? program;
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
  }

}

class AmbientGrain {
  static final image = ValueNotifier<ui.Image?>(null);
  static bool _loading = false;

  static void ensure() {
    if (_loading) return;
    _loading = true;
    _makeGrain().then<void>((value) { image.value = value; }, onError: (Object e) {
      debugPrint('Зерно фона: $e');
      _loading = false;
    });
  }

  /// A repeatable 256×256 translucent grain layer. Premultiplied black/white
  /// specks composite correctly even above an animated switcher's own layer.
  static Future<ui.Image> _makeGrain() {
    const n = 256;
    final rnd = math.Random(7);
    final px = Uint8List(n * n * 4);
    for (var i = 0; i < n * n; i++) {
      final noise = rnd.nextDouble() * 2 - 1;
      final alpha = (noise.abs() * 28).round();
      final value = noise > 0 ? alpha : 0;
      for (var ch = 0; ch < 3; ch++) {
        px[i * 4 + ch] = value;
      }
      px[i * 4 + 3] = alpha;
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, n, n, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }
}

/// A single tiled texture, shifted at 12 steps per second of the existing
/// background clock. No extra ticker or full-resolution intermediate image.
class AmbientGrainPainter extends CustomPainter {
  final ValueListenable<double> clock, amount;
  final double dpr;
  AmbientGrainPainter({required this.clock, required this.amount, required this.dpr})
      : super(repaint: Listenable.merge([clock, amount, AmbientGrain.image])) {
    if (amount.value > 0) AmbientGrain.ensure();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final strength = amount.value.clamp(0.0, 2.0);
    if (strength == 0 || size.isEmpty) return;
    final grain = AmbientGrain.image.value;
    if (grain == null) { AmbientGrain.ensure(); return; }
    final frame = (clock.value * 12).floor();
    final m = Matrix4.identity()
      ..scale(1 / dpr, 1 / dpr)
      ..translate(((frame * 97) % 256).toDouble(), ((frame * 61) % 256).toDouble());
    canvas.drawRect(Offset.zero & size, Paint()
      ..color = Colors.white.withValues(alpha: strength / 2)
      ..shader = ImageShader(grain, TileMode.repeated, TileMode.repeated, m.storage));
  }

  @override
  bool shouldRepaint(AmbientGrainPainter oldDelegate) =>
      oldDelegate.dpr != dpr || oldDelegate.clock != clock || oldDelegate.amount != amount;
}

class PrismPainter extends CustomPainter {
  final ValueListenable<double> clock;
  final PrismPalette Function() palette;
  final PrismForm form;
  final double glow;
  final double dpr;
  PrismPainter({required this.clock, required this.palette, required this.form, required this.dpr, this.glow = 1, required Listenable repaint})
      : super(repaint: repaint) {
    PrismShader.ensure();
  }

  ui.FragmentShader? _shader;

  /// Форма — крупная и мягкая, поэтому шейдер считается в кадре в 4 раза меньше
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
      if (form == PrismForm.lenses) {
        final n = Offset(.81, .58);
        for (final (center, radius) in [(c - n * r, r), (c + n * r * .8, r * .8)]) {
          canvas.drawCircle(center, radius, Paint()..shader = ui.Gradient.radial(
            center, radius, [pal.body.withValues(alpha: .12),
              pal.body.withValues(alpha: .48), pal.core.withValues(alpha: .28),
              pal.body.withValues(alpha: 0)], [0, .75, .96, 1],
          ));
        }
      } else {
        canvas.drawCircle(c, r, Paint()..shader = ui.Gradient.radial(c, r,
          [pal.body.withValues(alpha: .55), pal.body.withValues(alpha: 0)]));
      }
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
      f(form.sharp);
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

  }

  @override
  bool shouldRepaint(PrismPainter oldDelegate) => true;
}
