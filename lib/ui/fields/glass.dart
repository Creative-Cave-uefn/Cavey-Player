import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'engine.dart';
import '../../core/render_performance.dart';

/// Параметры материала «микротравлёное стекло». Один материал — разные профили
@immutable
class GlassMaterial {
  final double roughness;
  final double microNormalScale; // размер микронеровности, физические пиксели
  final double microNormalStrength;
  final double refractionStrength; // сдвиг выборки фона, логические пиксели
  final double scatteringRadius; // логические пиксели
  final double scatteringVariation;
  final double transmission; // доля света фона (остальное — собственный оттенок)
  final Color surfaceTint;
  final double surfaceReflection;
  final double edgeReflection;
  final double grainStrength;
  final double contrastProtection;

  /// Когда кадра «Живого света» нет (другой рисунок фона): прозрачность собственной поверхности
  final double fallbackOpacity;
  final Color fallbackTint;

  const GlassMaterial({
    required this.roughness,
    required this.microNormalScale,
    required this.microNormalStrength,
    required this.refractionStrength,
    required this.scatteringRadius,
    required this.scatteringVariation,
    required this.transmission,
    required this.surfaceTint,
    required this.surfaceReflection,
    required this.edgeReflection,
    required this.grainStrength,
    required this.contrastProtection,
    this.fallbackOpacity = 0.08,
    this.fallbackTint = const Color(0xFFFFFFFF),
  });

  /// Боковая панель — Dark Satin Glass: плотнее и спокойнее, слабое преломление, навигация читается
  static const sidebar = GlassMaterial(
    roughness: 0.3,
    microNormalScale: 1.7,
    microNormalStrength: 0.55,
    refractionStrength: 6.0,
    scatteringRadius: 13,
    scatteringVariation: 0.5,
    transmission: 0.70,
    surfaceTint: Color(0xFF0C0D14),
    surfaceReflection: 0.03,
    edgeReflection: 0.09,
    grainStrength: 0.012,
    contrastProtection: 0.6,
  );

  /// Плеер — Micro-Etched Glass: выразительная микроструктура, видимая реакция на фон
  static const player = GlassMaterial(
    roughness: 0.4,
    microNormalScale: 1.35,
    microNormalStrength: 0.95,
    refractionStrength: 11.0,
    scatteringRadius: 17,
    scatteringVariation: 0.85,
    transmission: 0.82,
    surfaceTint: Color(0xFF101119),
    surfaceReflection: 0.065,
    edgeReflection: 0.18,
    grainStrength: 0.023,
    contrastProtection: 0.48,
  );

  /// Вкладки и кнопки — Fine Frosted Glass: деликатная матовость, почти без деформации
  static const control = GlassMaterial(
    roughness: 0.2,
    microNormalScale: 1.15,
    microNormalStrength: 0.45,
    refractionStrength: 2.5,
    scatteringRadius: 7,
    scatteringVariation: 0.4,
    transmission: 0.78,
    surfaceTint: Color(0xFF14151D),
    surfaceReflection: 0.05,
    edgeReflection: 0.13,
    grainStrength: 0.01,
    contrastProtection: 0.4,
    fallbackOpacity: 0.12,
  );

  /// Контекстные меню — Dense Satin Glass: плотнее, преломление ограничено
  static const menu = GlassMaterial(
    roughness: 0.5,
    microNormalScale: 1.5,
    microNormalStrength: 0.7,
    refractionStrength: 0.6,
    scatteringRadius: 14,
    scatteringVariation: 0.5,
    transmission: 0.45,
    surfaceTint: Color(0xFF14141B),
    surfaceReflection: 0.035,
    edgeReflection: 0.1,
    grainStrength: 0.012,
    contrastProtection: 0.65,
    fallbackOpacity: 0.62,
    fallbackTint: Color(0xFF14141B),
  );

  /// Модальные окна — Frosted Glass: сильнее рассеивание, приоритет читаемости
  static const modal = GlassMaterial(
    roughness: 0.58,
    microNormalScale: 1.6,
    microNormalStrength: 0.7,
    refractionStrength: 0.8,
    scatteringRadius: 18,
    scatteringVariation: 0.6,
    transmission: 0.5,
    surfaceTint: Color(0xFF14141B),
    surfaceReflection: 0.035,
    edgeReflection: 0.1,
    grainStrength: 0.012,
    contrastProtection: 0.65,
    fallbackOpacity: 0.65,
    fallbackTint: Color(0xFF14141B),
  );

  /// Тот же материал для всплывающих окон с заданным оттенком (поверх размытого содержимого страницы)
  GlassMaterial overlayTint(Color tint) => GlassMaterial(
        roughness: roughness,
        microNormalScale: microNormalScale,
        microNormalStrength: microNormalStrength,
        refractionStrength: refractionStrength,
        scatteringRadius: scatteringRadius,
        scatteringVariation: scatteringVariation,
        transmission: transmission,
        surfaceTint: surfaceTint,
        surfaceReflection: surfaceReflection,
        edgeReflection: edgeReflection,
        grainStrength: grainStrength,
        contrastProtection: contrastProtection,
        fallbackOpacity: tint.a,
        fallbackTint: tint.withValues(alpha: 1),
      );

  /// Совсем гладкое стекло — для сравнения в лаборатории
  GlassMaterial get smooth => GlassMaterial(
        roughness: 0,
        microNormalScale: microNormalScale,
        microNormalStrength: 0,
        refractionStrength: 0,
        scatteringRadius: 0,
        scatteringVariation: 0,
        transmission: transmission,
        surfaceTint: surfaceTint,
        surfaceReflection: surfaceReflection,
        edgeReflection: edgeReflection,
        grainStrength: 0,
        contrastProtection: contrastProtection,
        fallbackOpacity: fallbackOpacity,
        fallbackTint: fallbackTint,
      );
}

/// Загрузка шейдера стекла (один на приложение) и запасная картинка 1×1 для режима без фона
class GlassShader {
  static ui.FragmentProgram? program;
  static ui.Image? blank;
  static bool _asked = false;
  static final ValueNotifier<bool> ready = ValueNotifier(false);

  static void ensure() {
    if (_asked) return;
    _asked = true;
    unawaited(() async {
      try {
        program = await ui.FragmentProgram.fromAsset('shaders/glass.frag');
        final c = Completer<ui.Image>();
        ui.decodeImageFromPixels(Uint8List.fromList([0, 0, 0, 255]), 1, 1, ui.PixelFormat.rgba8888, c.complete);
        blank = await c.future;
        ready.value = true;
      } catch (e) {
        debugPrint('Стекло: шейдер не загрузился: $e');
      }
    }());
  }
}

/// Панель из микротравлёного стекла. Сэмплирует кадр «Живого света» под собой (до зерна фона), поэтому
/// не нужен отдельный BackdropFilter. На других рисунках фона — полупрозрачная травлёная поверхность.
/// [backdrop] — для всплывающих окон поверх страниц: под ними размывается настоящее содержимое,
/// а травлёная поверхность ложится сверху
class EtchedGlass extends StatelessWidget {
  final Widget? child;
  final GlassMaterial material;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final double? backdropBlur;
  final Color? border;
  final List<BoxShadow>? shadow;

  const EtchedGlass({
    super.key,
    this.child,
    required this.material,
    this.radius = 24,
    this.padding,
    this.backdropBlur,
    this.border,
    this.shadow,
  });

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<DesktopRenderMode>(
    valueListenable: desktopRenderMode,
    child: child,
    builder: (context, mode, content) => _buildSurface(mode, content),
  );

  Widget _buildSurface(DesktopRenderMode mode, Widget? content) {
    final r = BorderRadius.circular(radius);
    final overlay = backdropBlur != null;
    final economy = mode == DesktopRenderMode.economy;
    if (!economy) GlassShader.ensure();
    // In economy mode do not instantiate a fragment shader or a backdrop
    // filter. Dense overlays retain enough contrast to cover text behind them.
    Widget surface = economy
        ? DecoratedBox(
            key: const ValueKey('economy-glass-surface'),
            decoration: BoxDecoration(borderRadius: r,
              color: overlay
                  ? material.fallbackTint.withValues(alpha: .94)
                  : material.surfaceTint.withValues(alpha: .64)),
          )
        : _GlassSurface(material: material, radius: radius, useBackground: !overlay);
    if (overlay && !economy) {
      surface = ListenableBuilder(
        listenable: FieldsEngine.instance.glassOptics,
        child: surface,
        builder: (context, child) {
          final sigma = (backdropBlur! * FieldsEngine.instance.glassOptics.value.$1).clamp(0.0, 32.0).toDouble();
          if (sigma < .1) return child!;
          return ClipRRect(
            borderRadius: r,
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp),
              child: child,
            ),
          );
        },
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: r, boxShadow: shadow),
      child: Stack(fit: StackFit.passthrough, children: [
        Positioned.fill(child: surface),
        // Тонкая граница — как раньше: она держит форму панели на светлом фоне
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(borderRadius: r, border: Border.all(color: border ?? const Color(0x24FFFFFF))),
            ),
          ),
        ),
        if (content != null) padding == null ? content : Padding(padding: padding!, child: content),
      ]),
    );
  }
}

class _GlassSurface extends StatefulWidget {
  final GlassMaterial material;
  final double radius;
  final bool useBackground;
  const _GlassSurface({required this.material, required this.radius, required this.useBackground});

  @override
  State<_GlassSurface> createState() => _GlassSurfaceState();
}

class _GlassSurfaceState extends State<_GlassSurface> {
  ui.FragmentShader? _shader;
  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final engine = FieldsEngine.instance;
    return RepaintBoundary(
      child: CustomPaint(
        painter: _GlassPainter(
          shaderOf: (program) => _shader ??= program.fragmentShader(),
          material: widget.material,
          radius: widget.radius,
          useBackground: widget.useBackground,
          dpr: MediaQuery.devicePixelRatioOf(context),
          origin: () {
            final box = context.findRenderObject();
            return box is RenderBox && box.attached ? box.localToGlobal(Offset.zero) : Offset.zero;
          },
          repaint: Listenable.merge([if (widget.useBackground) engine.frame, engine.appearance, engine.glassOptics, GlassShader.ready, FieldsLab.instance]),
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _GlassPainter extends CustomPainter {
  final GlassMaterial material;
  final double radius;
  final bool useBackground;
  final double dpr;
  final Offset Function() origin;
  final ui.FragmentShader Function(ui.FragmentProgram) shaderOf;

  _GlassPainter({
    required this.shaderOf,
    required this.material,
    required this.radius,
    required this.useBackground,
    required this.dpr,
    required this.origin,
    required Listenable repaint,
  }) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    final program = GlassShader.program;
    final blank = GlassShader.blank;
    if (size.isEmpty) return;
    if (program == null || blank == null) {
      // Шейдер ещё грузится: как было раньше — лёгкая светлая плашка
      canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)), Paint()..color = const Color(0x14FFFFFF));
      return;
    }
    final lab = FieldsLab.instance;
    final frame = useBackground ? FieldsEngine.instance.frame.value : null;
    paintGlass(
      canvas,
      size,
      shader: shaderOf(program),
      blank: blank,
      material: lab.enabled && lab.smoothGlass ? material.smooth : material,
      frame: frame,
      origin: origin(),
      radius: radius,
      dpr: dpr,
      lab: lab.enabled ? lab : null,
      grainGain: FieldsEngine.instance.appearance.value.$4,
      optics: FieldsEngine.instance.glassOptics.value,
    );
  }

  @override
  bool shouldRepaint(_GlassPainter old) =>
      old.material != material || old.radius != radius || old.useBackground != useBackground || old.dpr != dpr;
}

/// Transmission multipliers map 0..1.25 to the full useful material range.
double glassTransmission(double base, double multiplier) {
  final v = multiplier.clamp(0.0, 1.25).toDouble();
  return v <= 1 ? base * v : base + (0.96 - base) * ((v - 1) / .25);
}

/// Preserve the original overlay opacity at the default value, while allowing
/// the user to go opaque or nearly transparent without changing material type.
double glassFallbackOpacity(double base, double multiplier) {
  final v = multiplier.clamp(0.0, 1.25).toDouble();
  return v <= 1 ? 1 - (1 - base) * v : base * (1 - .85 * ((v - 1) / .25));
}

/// Рисует стеклянную поверхность [size] в точке окна [origin]. Общая для всех панелей и для снимков в тестах
void paintGlass(
  Canvas canvas,
  Size size, {
  required ui.FragmentShader shader,
  required ui.Image blank,
  required GlassMaterial material,
  required FieldsFrame? frame,
  required Offset origin,
  required double radius,
  required double dpr,
  FieldsLab? lab,
  double grainGain = 1.0,
  (double, double, double) optics = (1.0, 1.0, 1.0),
}) {
  final m = material;
  final s = shader;
  final img = frame?.image ?? blank;
  final logical = frame?.logical ?? size;
  final rough = (m.roughness * optics.$1 * (lab?.glassRoughness ?? 1)).clamp(0.0, 1.0).toDouble();
  final refr = lab != null && !lab.glassRefractionOn ? 0.0 : m.refractionStrength * optics.$2 * (lab?.glassRefraction ?? 1);
  final scatter = lab != null && !lab.glassScatterOn ? 0.0 : m.scatteringRadius * optics.$1 * (lab?.glassScatter ?? 1);
  final grain = lab != null && !lab.glassGrainOn ? 0.0 : m.grainStrength * 5.0 * grainGain;
  var i = 0;
  void f(double v) => s.setFloat(i++, v);
  f(size.width);
  f(size.height);
  f(origin.dx / logical.width);
  f(origin.dy / logical.height);
  f(size.width / logical.width);
  f(size.height / logical.height);
  f(img.width.toDouble());
  f(img.height.toDouble());
  f(radius);
  f(dpr);
  f(rough);
  f(m.microNormalScale);
  f(m.microNormalStrength);
  f(refr);
  f(scatter);
  f(m.scatteringVariation);
  f(glassTransmission(m.transmission, optics.$3));
  f(frame != null ? 1 : 0);
  final tint = frame != null || m.fallbackOpacity <= .12 ? m.surfaceTint : m.fallbackTint;
  f(tint.r);
  f(tint.g);
  f(tint.b);
  final fallbackBase = m.fallbackOpacity <= .12 ? .24 : m.fallbackOpacity;
  f(frame != null ? 1 : glassFallbackOpacity(fallbackBase, optics.$3));
  f(m.surfaceReflection);
  f(m.edgeReflection);
  f(grain);
  f(frame != null ? m.contrastProtection : 0);
  s.setImageSampler(0, img);
  canvas.drawRect(Offset.zero & size, Paint()..shader = s);
}
