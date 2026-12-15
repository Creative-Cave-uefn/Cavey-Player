import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'engine.dart';
import '../../core/visibility.dart';
import '../../core/perf.dart';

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
  Widget build(BuildContext context) {
    GlassShader.ensure();
    final r = BorderRadius.circular(radius);
    final overlay = backdropBlur != null;
    Widget surface = _GlassSurface(material: material, radius: radius, useBackground: !overlay);
    if (overlay) {
      surface = ListenableBuilder(
        listenable: Listenable.merge([FieldsEngine.instance.glassOptics, RenderDiagnostics.disabled]),
        child: surface,
        builder: (context, child) {
          final sigma = (backdropBlur! * FieldsEngine.instance.glassOptics.value.$1).clamp(0.0, 32.0).toDouble();
          if (sigma < .1 || !RenderDiagnostics.enabled(RenderFeature.backdropBlur)) return child!;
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
        if (child != null) padding == null ? child! : Padding(padding: padding!, child: child),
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
  ui.FragmentShader? _cacheShader;
  ui.Image? _image;
  Size _size = Size.zero;
  bool _enabled = true, _cached = false, _busy = false;
  bool _queued = false, _dirty = true, _failed = false;
  int _generation = 0;
  final _cadence = Stopwatch()..start();
  int? _lastRenderUs;
  Timer? _nextRender;
  late final Listenable _changes = Listenable.merge([
    FieldsEngine.instance.frame, FieldsEngine.instance.appearance,
    FieldsEngine.instance.glassOptics, FieldsLab.instance,
    GlassShader.ready, windowAway, windowFocused, RenderDiagnostics.disabled,
    RenderDiagnostics.cachedGlass,
  ]);

  bool _optical = RenderDiagnostics.enabled(RenderFeature.opticalGlass);

  bool get _eligible {
    final engine = FieldsEngine.instance;
    // Large, persistently visible glass surfaces are the expensive ones.
    // Keep the original material for high-quality and lab comparisons.
    return RenderDiagnostics.cachedGlass.value &&
        RenderDiagnostics.enabled(RenderFeature.opticalGlass) && widget.useBackground &&
        (identical(widget.material, GlassMaterial.sidebar) ||
         identical(widget.material, GlassMaterial.player)) &&
        engine.frame.value != null &&
        (engine.quality != FieldQuality.high || !windowFocused.value) &&
        !engine.lab.enabled && !_failed;
  }

  @override
  void initState() {
    super.initState();
    _changes.addListener(_request);
    _cached = _eligible;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.of(context) && !windowAway.value;
    if (_enabled != enabled) {
      _enabled = enabled;
      if (!enabled) _discard();
    }
    _request();
  }

  @override
  void didUpdateWidget(covariant _GlassSurface old) {
    super.didUpdateWidget(old);
    if (old.material != widget.material || old.radius != widget.radius ||
        old.useBackground != widget.useBackground) {
      _failed = false;
      _discard();
      _request();
    }
  }

  void _discard() {
    _generation++;
    _nextRender?.cancel();
    _nextRender = null;
    _lastRenderUs = null;
    _image?.dispose();
    _image = null;
    _dirty = true;
    if (!_busy) {
      _cacheShader?.dispose();
      _cacheShader = null;
    }
  }

  Offset _origin() {
    final box = context.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize
        ? box.localToGlobal(Offset.zero) : Offset.zero;
  }

  void _request() {
    // The normal direct painter already listens to the engine. Do not add a
    // microtask, widget rebuild or texture allocation for its frame updates.
    if (!_cached && !_eligible &&
        _optical == RenderDiagnostics.enabled(RenderFeature.opticalGlass)) return;
    _dirty = true;
    if (_queued || !mounted) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      if (!mounted) return;
      final cached = _eligible;
      final optical = RenderDiagnostics.enabled(RenderFeature.opticalGlass);
      if (_cached != cached || optical != _optical) {
        setState(() {
          _discard();
          _cached = cached;
          _optical = optical;
        });
      }
      if (!_enabled || windowAway.value) {
        _nextRender?.cancel();
        _nextRender = null;
        if (_image != null) setState(_discard);
        return;
      }
      if (!_cached || _busy || !_dirty || _size.isEmpty ||
          !_size.width.isFinite || !_size.height.isFinite ||
          GlassShader.program == null || GlassShader.blank == null) return;
      // Optical movement is low-frequency: never run the glass raster on
      // every published background frame. A single trailing request settles
      // the last scene even when playback stops.
      final quality = FieldsEngine.instance.quality;
      final interval = !windowFocused.value ? 200000 :
          quality == FieldQuality.low ? 166667 : 100000;
      final last = _lastRenderUs;
      final remaining = last == null ? 0 : interval - (_cadence.elapsedMicroseconds - last);
      if (remaining > 0) {
        _nextRender ??= Timer(Duration(microseconds: remaining), () {
          _nextRender = null;
          _request();
        });
        return;
      }
      _nextRender?.cancel();
      _nextRender = null;
      _lastRenderUs = _cadence.elapsedMicroseconds;
      _dirty = false;
      unawaited(_render());
    });
  }

  Future<void> _render() async {
    final engine = FieldsEngine.instance;
    final source = engine.frame.value;
    if (source == null) return;
    final size = _size, origin = _origin();
    final generation = _generation;
    // Render in logical coordinates, but with half the logical pixel
    // density (at most one quarter of a normal 1x surface's pixels).
    final factor = engine.quality == FieldQuality.low ? .35 : .5;
    final w = math.max(1, (size.width * factor).ceil());
    final h = math.max(1, (size.height * factor).ceil());
    final snapshot = FieldsFrame(source.image.clone(), source.logical);
    _busy = true;
    final timer = Stopwatch()..start();
    ui.Picture? picture;
    try {
      final shader = _cacheShader ??= GlassShader.program!.fragmentShader();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)
        ..scale(w / size.width, h / size.height);
      paintGlass(canvas, size, shader: shader, blank: GlassShader.blank!,
        material: widget.material, frame: snapshot, origin: origin,
        radius: widget.radius, dpr: factor,
        grainGain: 0, optics: engine.glassOptics.value, fast: true);
      picture = recorder.endRecording();
      final image = await picture.toImage(w,h);
      if (!mounted || !_enabled || windowAway.value || !_eligible ||
          generation != _generation || size != _size) {
        image.dispose();
        return;
      }
      PerfLog.glassFrame(timer.elapsedMicroseconds);
      final previous = _image;
      setState(() => _image = image);
      previous?.dispose();
    } catch (error) {
      if (mounted) {
        debugPrint('Стекло: кеш недоступен: $error');
        _failed = true;
        _dirty = true;
      }
    } finally {
      picture?.dispose();
      snapshot.image.dispose();
      _busy = false;
      if (!mounted || generation != _generation) {
        _cacheShader?.dispose();
        _cacheShader = null;
      }
      if (mounted && _dirty && _enabled && !windowAway.value) _request();
    }
  }

  @override
  void dispose() {
    _changes.removeListener(_request);
    _discard();
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final engine = FieldsEngine.instance;
    return RepaintBoundary(child: LayoutBuilder(builder: (context, box) {
      if (box.biggest != _size) {
        _size = box.biggest;
        _request();
      }
      if (!_optical) {
        final m = widget.material;
        final color = widget.useBackground && engine.frame.value != null
            ? m.surfaceTint.withValues(alpha: .82)
            : m.fallbackTint.withValues(alpha: glassFallbackOpacity(
                m.fallbackOpacity <= .12 ? .24 : m.fallbackOpacity,
                engine.glassOptics.value.$3));
        return DecoratedBox(decoration: BoxDecoration(color: color,
          borderRadius: BorderRadius.circular(widget.radius)));
      }
      if (_cached) {
        final image = _image;
        // The text, icons and native-resolution border are separate.
        // Clip the upsampled optical surface to the exact panel outline.
        return ClipRRect(borderRadius: BorderRadius.circular(widget.radius),
          child: image == null
            ? ColoredBox(color: widget.material.surfaceTint)
            : RawImage(image: image, fit: BoxFit.fill,
                filterQuality: FilterQuality.medium));
      }
      return CustomPaint(
        painter: _GlassPainter(
          shaderOf: (program) => _shader ??= program.fragmentShader(),
          material: widget.material,
          radius: widget.radius,
          useBackground: widget.useBackground,
          dpr: MediaQuery.devicePixelRatioOf(context),
          origin: _origin,
          repaint: Listenable.merge([if (widget.useBackground) engine.frame,
            engine.appearance, engine.glassOptics, GlassShader.ready,
            FieldsLab.instance, windowFocused, RenderDiagnostics.disabled]),
        ),
        child: const SizedBox.expand(),
      );
    }));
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
      grainGain: RenderDiagnostics.enabled(RenderFeature.grain) ? FieldsEngine.instance.appearance.value.$4 : 0,
      optics: FieldsEngine.instance.glassOptics.value,
      fast: !lab.enabled && (FieldsEngine.instance.quality != FieldQuality.high || !windowFocused.value),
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
  bool fast = false,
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
  f(fast ? 1 : 0);
  s.setImageSampler(0, img);
  canvas.drawRect(Offset.zero & size, Paint()..shader = s);
}
