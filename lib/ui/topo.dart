import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../core/beat_map.dart';
import '../core/player.dart';
import '../core/store.dart';
import 'aura.dart';
import 'prism.dart' show PrismShader;

/// Визуализатор «Рельеф» (shaders/topo.frag): звук как топографическая карта — цветовые поля
/// между горизонталями, тепловой спектр (свой или из цветов обложки) на чёрном, зерно. Рельеф двигают три полосы звука трека
/// из [BeatTracker]: бас — волна из середины, верха — рябь по линиям, середина — скорость течения,
/// громкость — яркость линий.

/// Звук → плавные значения для шейдера. Удар нарастает за долю секунды, а гаснет медленно —
/// форма «звучит» ещё немного после звука, как реверберация
class TopoDrive {
  double bass = 0, level = 0, mid = 0, treble = 0;

  /// Время рельефа: течёт быстрее, когда много середины, и почти стоит в тишине
  double time = 0;

  double _follow(double cur, double target, double dt, {required double attack, required double release}) {
    final k = target > cur ? attack : release;
    return cur + (target - cur) * (1 - math.exp(-dt / k));
  }

  /// Шаг на [dt] секунд. [speed] — общая скорость фона (на паузе фон замедляется сам)
  void step(PlayerController player, double dt, double speed) {
    final (pulse, low, m, high) = BeatTracker.of(player).bands();
    bass = _follow(bass, pulse, dt, attack: 0.04, release: 0.55);
    level = _follow(level, (low + m) / 2, dt, attack: 0.12, release: 0.6);
    mid = _follow(mid, m, dt, attack: 0.3, release: 0.9);
    treble = _follow(treble, high, dt, attack: 0.05, release: 0.35);
    time += dt * speed * (0.35 + 1.1 * mid);
  }
}

/// Шкала цвета «Рельефа»: десять цветов снизу вверх (ниже первого — чёрное).
/// Нелинейная, как у тепловизора: цвет появляется, уходит в тень и возвращается
class TopoRamp {
  final List<Color> k;
  const TopoRamp(this.k);

  /// Свой спектр: олива → бирюза → лёд → фиолет → провал в тень → коралл → тёплый жёлтый → лайм → белое
  static const spectrum = TopoRamp([
    Color(0xFF08090A),
    Color(0xFF2E3A22),
    Color(0xFF2C96A0),
    Color(0xFFA0E2E8),
    Color(0xFF6E70EC),
    Color(0xFF281E5A),
    Color(0xFFEB646E),
    Color(0xFFFAC478),
    Color(0xFFC8F08C),
    Color(0xFFECF5EC),
  ]);

  static const choices = <(String, String)>[('spectrum', 'Спектр'), ('cover', 'По обложке')];

  static String idOf(Settings s) => s.viewOf('ambient.topo', 'spectrum') == 'cover' ? 'cover' : 'spectrum';

  /// Та же схема в цветах обложки: самые сочные зоны, тёмный провал между ними, светлый верх.
  /// Серая обложка — свой спектр
  static TopoRamp fromMesh(MeshColors m) {
    final hues = <double>[];
    final sorted = List<Color>.of(m.c)
      ..sort((a, b) => HSVColor.fromColor(b).saturation.compareTo(HSVColor.fromColor(a).saturation));
    for (final c in sorted) {
      final h = HSVColor.fromColor(c);
      if (h.saturation < 0.18) continue;
      if (hues.any((x) => (x - h.hue).abs() % 360 < 30 || 360 - (x - h.hue).abs() % 360 < 30)) continue;
      hues.add(h.hue);
    }
    if (hues.isEmpty) return spectrum;
    // Не хватает оттенков — достраиваем по кругу: перелив, а не три одинаковых
    const extra = [150.0, -60.0];
    for (var i = 0; hues.length < 3; i++) {
      hues.add((hues.first + extra[i % extra.length]) % 360);
    }
    Color c(double hue, double s, double l) => HSLColor.fromAHSL(1, hue % 360, s, l).toColor();
    final a = hues[0], b = hues[1], d = hues[2];
    return TopoRamp([
      c(a, 0.2, 0.035),
      c(a, 0.45, 0.16),
      c(a, 0.6, 0.42),
      c(a + 10, 0.7, 0.78),
      c(b, 0.75, 0.62),
      c(b, 0.5, 0.18),
      c(d, 0.8, 0.64),
      c(d + 25, 0.9, 0.72),
      c(a - 30, 0.8, 0.74),
      c(a, 0.4, 0.94),
    ]);
  }
}

class TopoShader {
  static ui.FragmentProgram? program;
  static bool _asked = false;

  static void ensure() {
    if (_asked) return;
    _asked = true;
    PrismShader.ensure(); // зерно общее с «Призмой»
    _load();
  }

  static Future<void> _load() async {
    try {
      program = await ui.FragmentProgram.fromAsset('shaders/topo.frag');
    } catch (e) {
      debugPrint('Рельеф: шейдер не загрузился: $e');
    }
  }
}

class TopoPainter extends CustomPainter {
  final TopoDrive drive;
  final TopoRamp Function() ramp;
  final double glow;
  final double dpr;
  TopoPainter({required this.drive, required this.ramp, required this.dpr, this.glow = 1, required Listenable repaint})
      : super(repaint: repaint) {
    TopoShader.ensure();
  }

  ui.FragmentShader? _shader;

  /// Поля мягкие, но кромки террас должны оставаться читаемыми — кадр втрое меньше окна
  static const _down = 3.0;
  static const _bg = Color(0xFF000000);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final program = TopoShader.program;
    if (program == null) {
      canvas.drawRect(Offset.zero & size, Paint()..color = _bg);
      return;
    }
    final pal = ramp();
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
    f(drive.time);
    f(drive.bass);
    f(drive.level);
    f(drive.treble);
    for (final c in pal.k) {
      col(c);
    }
    f(16); // террас на всю высоту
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
    final grain = PrismShader.grain;
    if (grain != null) {
      final frame = (drive.time * 12).floor();
      final m = Matrix4.identity()
        ..scale(1 / dpr, 1 / dpr)
        ..translate(((frame * 97) % 256).toDouble(), ((frame * 61) % 256).toDouble());
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..blendMode = BlendMode.overlay
          ..shader = ImageShader(grain, TileMode.repeated, TileMode.repeated, m.storage),
      );
    }
  }

  @override
  bool shouldRepaint(TopoPainter oldDelegate) => true;
}
