import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'engine.dart';

/// Фон «Живой свет» на экране: кадр поля (считается в тике, в уменьшенном размере) растягивается на окно,
/// сверху — фотографическое зерно во всё разрешение. Стекло берёт тот же кадр, но без зерна
class FieldsPainter extends CustomPainter {
  final FieldsEngine engine;
  final double bright;
  final double dpr;
  FieldsPainter({required this.engine, required this.bright, required this.dpr}) : super(repaint: Listenable.merge([engine.frame, engine.appearance, engine.lab]));

  ui.FragmentShader? _grain;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final f = engine.frame.value;
    final rect = Offset.zero & size;
    if (f == null) {
      // Фон выключен в настройках качества (или шейдер ещё грузится): спокойный свет основного цвета палитры
      final pal = engine.paletteNow;
      canvas.drawRect(rect, Paint()..color = pal.base.toColor());
      final c = Offset(size.width * 0.35, size.height * 0.3);
      final r = size.longestSide * 0.6;
      canvas.drawCircle(c, r, Paint()..shader = ui.Gradient.radial(c, r, [pal.shadow.toColor().withValues(alpha: 0.9), pal.shadow.toColor().withValues(alpha: 0)]));
      return;
    }
    final program = FieldsEngine.grainProgram;
    final amount = engine.grainAmount;
    if (program != null && amount > 0) {
      final g = _grain ??= program.fragmentShader();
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
      final paint = Paint()..filterQuality = FilterQuality.medium;
      if ((bright - 1).abs() > 0.01) {
        paint.colorFilter = ColorFilter.matrix([bright, 0, 0, 0, 0, 0, bright, 0, 0, 0, 0, 0, bright, 0, 0, 0, 0, 0, 1, 0]);
      }
      canvas.drawImageRect(f.image, Rect.fromLTWH(0, 0, f.image.width.toDouble(), f.image.height.toDouble()), rect, paint);
    }
  }

  @override
  bool shouldRepaint(FieldsPainter oldDelegate) =>
      oldDelegate.bright != bright || oldDelegate.dpr != dpr || !identical(oldDelegate.engine, engine);
}
