import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import '../../core/visibility.dart';
import '../../core/perf.dart';

import 'engine.dart';

/// Own the shader for the lifetime of the mounted surface, rather than a painter
/// that can be replaced during a settings or cover rebuild.
class FieldsSurface extends StatefulWidget {
  final FieldsEngine engine;
  final double bright, dpr;
  const FieldsSurface({super.key, required this.engine, required this.bright, required this.dpr});
  @override
  State<FieldsSurface> createState() => _FieldsSurfaceState();
}

class _FieldsSurfaceState extends State<FieldsSurface> {
  ui.FragmentShader? _shader;
  ui.FragmentShader _shaderOf(ui.FragmentProgram program) =>
      _shader ??= program.fragmentShader();
  void _release() {
    _shader?.dispose();
    _shader = null;
  }
  @override
  void dispose() {
    _release();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: FieldsPainter(engine: widget.engine, bright: widget.bright,
      dpr: widget.dpr, shaderOf: _shaderOf, releaseShader: _release),
    child: const SizedBox.expand(),
  );
}

/// Фон «Живой свет» на экране: кадр поля (считается в тике, в уменьшенном размере) растягивается на окно,
/// сверху — фотографическое зерно во всё разрешение. Стекло берёт тот же кадр, но без зерна
class FieldsPainter extends CustomPainter {
  final FieldsEngine engine;
  final double bright;
  final double dpr;
  final ui.FragmentShader Function(ui.FragmentProgram)? shaderOf;
  final VoidCallback? releaseShader;
  FieldsPainter({required this.engine, required this.bright, required this.dpr,
    this.shaderOf, this.releaseShader}) : super(repaint: Listenable.merge([engine.frame, engine.appearance, engine.lab, FieldsEngine.visualReady, windowFocused, RenderDiagnostics.disabled]));

  ui.FragmentShader? _grain;
  void _releaseGrain() {
    releaseShader?.call();
    _grain?.dispose();
    _grain = null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final f = engine.frame.value;
    final rect = Offset.zero & size;
    if (f == null) {
      _releaseGrain();
      // Фон выключен в настройках качества (или шейдер ещё грузится): спокойный свет основного цвета палитры
      final pal = engine.paletteNow;
      canvas.drawRect(rect, Paint()..color = pal.base.toColor());
      final c = Offset(size.width * 0.35, size.height * 0.3);
      final r = size.longestSide * 0.6;
      canvas.drawCircle(c, r, Paint()..shader = ui.Gradient.radial(c, r, [pal.shadow.toColor().withValues(alpha: 0.9), pal.shadow.toColor().withValues(alpha: 0)]));
      return;
    }
    final program = FieldsEngine.grainProgram;
    final amount = RenderDiagnostics.enabled(RenderFeature.grain) ? engine.grainAmount : 0.0;
    final fullGrain = engine.quality == FieldQuality.high && windowFocused.value || engine.lab.enabled;
    if (program != null && amount > 0 && fullGrain) {
      final g = shaderOf?.call(program) ?? (_grain ??= program.fragmentShader());
      g
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, amount)
        ..setFloat(3, dpr)
        ..setFloat(4, f.image.width.toDouble())
        ..setFloat(5, f.image.height.toDouble())
        ..setFloat(6, bright)
        ..setImageSampler(0, f.image);
      canvas.drawRect(rect, Paint()..shader = g);
    } else {
      _releaseGrain();
      final paint = Paint()..filterQuality = FilterQuality.medium;
      if ((bright - 1).abs() > 0.01) {
        paint.colorFilter = ColorFilter.matrix([bright, 0, 0, 0, 0, 0, bright, 0, 0, 0, 0, 0, bright, 0, 0, 0, 0, 0, 1, 0]);
      }
      canvas.drawImageRect(f.image, Rect.fromLTWH(0, 0, f.image.width.toDouble(), f.image.height.toDouble()), rect, paint);
      // A shared tile replaces the full-screen four-tap procedural grain pass.
      // Opacity follows the user's original grain slider.
      final grain = FieldsEngine.grainTexture;
      if (grain != null && amount > 0 && windowFocused.value) {
        final matrix = Matrix4.identity()..scale(1 / dpr, 1 / dpr);
        canvas.drawRect(rect, Paint()
          ..color = Colors.white.withValues(alpha: (amount / .44).clamp(0.0, 1.0).toDouble())
          ..shader = ImageShader(grain, TileMode.repeated, TileMode.repeated, matrix.storage));
      }
    }
  }

  @override
  bool shouldRepaint(FieldsPainter oldDelegate) =>
      oldDelegate.bright != bright || oldDelegate.dpr != dpr || !identical(oldDelegate.engine, engine);
}
