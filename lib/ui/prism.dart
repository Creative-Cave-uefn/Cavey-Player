import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/store.dart';
import '../core/perf.dart';
import '../core/visibility.dart';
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
  static final ready = ValueNotifier<int>(0);

  static void ensure() {
    if (_asked) return;
    _asked = true;
    _load();
  }

  static Future<void> _load() async {
    try {
      program = await ui.FragmentProgram.fromAsset('shaders/prism.frag');
      ready.value++;
    } catch (e) {
      debugPrint('Призма: шейдер не загрузился: $e');
    }
    try {
      grain = await _makeGrain();
      ready.value++;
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
      // Premultiplied white/black noise: normal source-over, no destination
      // readback or full-window overlay blend. Keep it very subtle.
      final v = mono - .5;
      final alpha = (v.abs() * 16).round();
      final rgb = v >= 0 ? alpha : 0;
      for (var ch = 0; ch < 3; ch++) { px[i * 4 + ch] = rgb; }
      px[i * 4 + 3] = alpha;
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, n, n, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }
}

/// Retained low-resolution prism scene; no GPU readback in paint().
class PrismBackground extends StatefulWidget {
  final ValueListenable<double> clock;
  final MeshPaletteTransition transition;
  final String paletteId;
  final double glow, dpr;
  const PrismBackground({super.key, required this.clock, required this.transition,
    required this.paletteId, required this.glow, required this.dpr});
  @override
  State<PrismBackground> createState() => _PrismBackgroundState();
}

class _PrismBackgroundState extends State<PrismBackground> {
  final _quality = MeshQualityController();
  ui.FragmentShader? _shader;
  ui.Image? _frame;
  Size _size = Size.zero;
  bool _busy = false, _queued = false, _dirty = true, _enabled = true;
  bool _reported = false;
  double? _lastClock, _lastGlow;
  PrismPalette? _lastPalette;
  int _lastW = 0, _lastH = 0;

  PrismPalette get _palette => PrismPalette.fixed(widget.paletteId) ??
      PrismPalette.fromMesh(widget.transition.current);

  @override
  void initState() {
    super.initState();
    widget.clock.addListener(_request);
    widget.transition.addListener(_request);
    PrismShader.ready.addListener(_request);
    windowAway.addListener(_request);
    PrismShader.ensure();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled = TickerMode.of(context);
    if (_enabled) _request();
  }

  @override
  void didUpdateWidget(covariant PrismBackground old) {
    super.didUpdateWidget(old);
    if (old.clock != widget.clock) {
      old.clock.removeListener(_request);
      widget.clock.addListener(_request);
    }
    if (old.transition != widget.transition) {
      old.transition.removeListener(_request);
      old.transition.endFrame(this);
      widget.transition.addListener(_request);
    }
    if (old.paletteId != widget.paletteId || old.glow != widget.glow ||
        old.clock != widget.clock || old.transition != widget.transition) _request();
  }

  void _request() {
    _dirty = true;
    if (!mounted || !_enabled || windowAway.value || _busy || _queued) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      if (!mounted || !_enabled || windowAway.value || _busy || !_dirty ||
          _size.isEmpty || !_size.width.isFinite || !_size.height.isFinite) return;
      _dirty = false;
      if (PrismShader.program == null) {
        setState(() {});
        return;
      }
      unawaited(_render());
    });
  }

  Future<void> _render() async {
    final (w,h) = _quality.dimensions(_size);
    final level = _quality.level;
    final time = widget.clock.value, glow = widget.glow;
    final pal = _palette;
    if (_frame != null && _lastW == w && _lastH == h &&
        _lastClock == time && _lastGlow == glow &&
        (_lastPalette?.same(pal) ?? false)) return;
    _busy = true;
    final transition = widget.transition;
    transition.beginFrame(this);
    final watch = Stopwatch()..start();
    ui.Picture? picture;
    try {
      final s = _shader ??= PrismShader.program!.fragmentShader();
      var i = 0;
      void f(double v) => s.setFloat(i++,v);
      void col(Color c) { f(c.r); f(c.g); f(c.b); }
      f(w.toDouble()); f(h.toDouble()); f(time);
      col(pal.bg); col(pal.deep); col(pal.body); col(pal.core);
      f(pal.fringe); f(pal.sharp); f(glow);
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(Rect.fromLTWH(0,0,w.toDouble(),h.toDouble()),
        Paint()..shader=s);
      picture = recorder.endRecording();
      final image = await picture.toImage(w,h);
      watch.stop();
      if (!mounted || !_enabled || windowAway.value) {
        image.dispose();
        _dirty = true;
        return;
      }
      PerfLog.meshFrame(w,h,watch.elapsedMicroseconds,level);
      if (!transition.isAnimating && _quality.record(watch.elapsed)) _dirty = true;
      final previous = _frame;
      setState(() {
        _frame = image;
        _lastW = w; _lastH = h; _lastClock = time;
        _lastGlow = glow; _lastPalette = pal;
      });
      previous?.dispose();
    } catch (error) {
      if (!_reported) {
        _reported = true;
        debugPrint('Призма: кадр не создан: $error');
      }
    } finally {
      picture?.dispose();
      transition.endFrame(this);
      _busy = false;
      if (!mounted) {
        _shader?.dispose();
        _shader = null;
      } else if (_dirty && _enabled && !windowAway.value) {
        _request();
      }
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
    if (_size != box.biggest) {
      _size = box.biggest;
      _request();
    }
    final image = _frame;
    return RepaintBoundary(child: Stack(fit: StackFit.expand, children: [
      if (image != null) RawImage(image: image, fit: BoxFit.fill,
        filterQuality: FilterQuality.medium)
      else CustomPaint(painter: _PrismFallback(_palette)),
      ValueListenableBuilder<Set<RenderFeature>>(
        valueListenable: RenderDiagnostics.disabled,
        builder: (context, _, child) => PrismShader.grain != null &&
            RenderDiagnostics.enabled(RenderFeature.grain) ? child! : const SizedBox.shrink(),
        child: RepaintBoundary(child: CustomPaint(painter: _PrismGrain(widget.dpr))),
      ),
    ]));
  });

  @override
  void dispose() {
    widget.clock.removeListener(_request);
    widget.transition.removeListener(_request);
    widget.transition.endFrame(this);
    PrismShader.ready.removeListener(_request);
    windowAway.removeListener(_request);
    _frame?.dispose();
    if (!_busy) _shader?.dispose();
    super.dispose();
  }
}

class _PrismFallback extends CustomPainter {
  final PrismPalette palette;
  _PrismFallback(this.palette);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = palette.bg);
    final c = size.center(Offset.zero);
    final r = size.shortestSide * .7;
    if (r <= 0) return;
    canvas.drawCircle(c,r,Paint()..shader=ui.Gradient.radial(c,r,
      [palette.body.withValues(alpha:.55),palette.body.withValues(alpha:0)]));
  }
  @override
  bool shouldRepaint(_PrismFallback old) => !palette.same(old.palette);
}

/// Grain is fixed to the screen, not regenerated or blended every animation
/// tick by its own shader. A translucent precomputed texture is cheap to draw.
class _PrismGrain extends CustomPainter {
  final double dpr;
  _PrismGrain(this.dpr);
  @override
  void paint(Canvas canvas,Size size) {
    final grain = PrismShader.grain;
    if (grain == null) return;
    final matrix = Matrix4.identity()..scale(1/dpr,1/dpr);
    canvas.drawRect(Offset.zero & size,Paint()..shader=ImageShader(
      grain,TileMode.repeated,TileMode.repeated,matrix.storage));
  }
  @override
  bool shouldRepaint(_PrismGrain old) => old.dpr != dpr;
}
