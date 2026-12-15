import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/perf.dart';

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

// ---------------------------------------------------------------------------
// Фон плеера «Цвета обложки» (shaders/mesh.frag), как в Apple Music
// ---------------------------------------------------------------------------

/// Шесть цветов зон обложки: верхний ряд слева направо, потом нижний
@immutable
class MeshColors {
  final List<Color> c;
  const MeshColors(this.c);

  static const fallback = MeshColors([
    Color(0xFF2A1B4A), Color(0xFF3B2470), Color(0xFF1C2B55),
    Color(0xFF14183A), Color(0xFF2E1F52), Color(0xFF1B1636),
  ]);

  static MeshColors lerp(MeshColors a, MeshColors b, double t) =>
      MeshColors([for (var i = 0; i < 6; i++) Color.lerp(a.c[i], b.c[i], t)!]);

  /// Один цвет (друг, профиль без картинки): его оттенки, чуть разные по яркости и тону
  static MeshColors fromSeed(Color seed) {
    final h = HSLColor.fromColor(seed);
    Color v(double dh, double l) => h.withHue((h.hue + dh) % 360).withLightness(l).withSaturation(math.min(0.85, h.saturation + 0.1)).toColor();
    return MeshColors([v(0, 0.42), v(18, 0.32), v(-14, 0.5), v(-24, 0.26), v(10, 0.38), v(28, 0.3)]);
  }

  bool same(MeshColors o) {
    for (var i = 0; i < 6; i++) {
      if (o.c[i] != c[i]) return false;
    }
    return true;
  }
}

/// Цвета зон обложки 3×2. В каждой зоне берётся не среднее (оно сереет), а самый частый цвет:
/// пиксели раскладываются по корзинам (по 16 уровней на канал), побеждает самая весомая корзина,
/// цветные пиксели весят больше серых. Результат слегка подправляется, чтобы на фоне читался белый текст
MeshColors meshColorsFromPixels(ByteData data, int w, int h) {
  final out = <Color>[];
  for (var row = 0; row < 2; row++) {
    for (var col = 0; col < 3; col++) {
      final x0 = (col * w / 3).floor(), x1 = ((col + 1) * w / 3).ceil().clamp(x0 + 1, w);
      final y0 = (row * h / 2).floor(), y1 = ((row + 1) * h / 2).ceil().clamp(y0 + 1, h);
      final weight = <int, double>{};
      final sums = <int, List<double>>{};
      for (var y = y0; y < y1; y++) {
        for (var x = x0; x < x1; x++) {
          final o = (y * w + x) * 4;
          final r = data.getUint8(o), g = data.getUint8(o + 1), b = data.getUint8(o + 2);
          final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
          final sat = mx == 0 ? 0.0 : (mx - mn) / mx;
          final k = (r >> 4) << 8 | (g >> 4) << 4 | (b >> 4);
          final wt = 1 + 1.5 * sat;
          weight[k] = (weight[k] ?? 0) + wt;
          final s = sums.putIfAbsent(k, () => [0, 0, 0, 0]);
          s[0] += r * wt;
          s[1] += g * wt;
          s[2] += b * wt;
          s[3] += wt;
        }
      }
      if (weight.isEmpty) {
        out.add(MeshColors.fallback.c[out.length]);
        continue;
      }
      // Самая весомая корзина вместе с соседними (чтобы шум не дробил один цвет на много корзин)
      final best = weight.entries.reduce((a, b) => b.value > a.value ? b : a).key;
      var r = 0.0, g = 0.0, b = 0.0, n = 0.0;
      for (var dr = -1; dr <= 1; dr++) {
        for (var dg = -1; dg <= 1; dg++) {
          for (var db = -1; db <= 1; db++) {
            final br = (best >> 8 & 15) + dr, bg = (best >> 4 & 15) + dg, bb = (best & 15) + db;
            if (br < 0 || bg < 0 || bb < 0 || br > 15 || bg > 15 || bb > 15) continue;
            final s = sums[br << 8 | bg << 4 | bb];
            if (s == null) continue;
            r += s[0];
            g += s[1];
            b += s[2];
            n += s[3];
          }
        }
      }
      final raw = Color.fromARGB(255, (r / n).round(), (g / n).round(), (b / n).round());
      final hsl = HSLColor.fromColor(raw);
      // Светлые зоны притемняем (белый текст должен читаться), цвету добавляем немного насыщенности
      out.add(hsl
          .withLightness(hsl.lightness.clamp(0.07, 0.56).toDouble())
          .withSaturation(math.min(1.0, hsl.saturation * 1.12))
          .toColor());
    }
  }
  return MeshColors(out);
}

/// То же по картинке
Future<MeshColors> meshColorsOf(ui.Image img) async {
  try {
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return MeshColors.fallback;
    return meshColorsFromPixels(data, img.width, img.height);
  } catch (_) {
    return MeshColors.fallback;
  }
}

/// A palette transition advances only by the time actually presented to the
/// animation. A stalled or hidden window cannot skip straight to the new color.
class MeshPaletteTransition extends ChangeNotifier {
  static const duration = 1.2;
  MeshColors _from = MeshColors.fallback;
  MeshColors _to = MeshColors.fallback;
  double _progress = 1;
  Object? _frameOwner;

  // If rasterization falls behind, do not advance several invisible color
  // steps and then jump to a later palette on the next displayed frame.
  void beginFrame(Object owner) => _frameOwner = owner;
  void endFrame(Object owner) {
    if (identical(_frameOwner, owner)) _frameOwner = null;
  }

  bool get isAnimating => _progress < 1;
  MeshColors get current => isAnimating
      ? MeshColors.lerp(_from, _to, Curves.easeInOut.transform(_progress))
      : _to;

  void retarget(MeshColors target, {bool animate = true}) {
    if (target.same(_to)) {
      if (!animate) finish();
      return;
    }
    _from = current;
    _to = target;
    _progress = animate ? 0 : 1;
    notifyListeners();
  }

  void advance(double seconds) {
    if (!isAnimating || seconds <= 0 || _frameOwner != null) return;
    _progress = math.min(1.0, _progress + math.min(seconds, 0.1) / duration);
    notifyListeners();
  }

  void finish() {
    if (!isAnimating) return;
    _progress = 1;
    notifyListeners();
  }
}

/// Hysteresis prevents quality oscillation due to a single slow frame.
/// Latency includes queueing and rasterization; it is not GPU utilization.
class MeshQualityController {
  static const scales = [0.25, 0.1875, 0.125];
  static const limits = [640.0, 480.0, 320.0];
  int _level = 0;
  int _slow = 0, _fast = 0;
  int get level => _level;

  (int, int) dimensions(Size size) {
    final scale = math.min(scales[_level], limits[_level] / size.longestSide);
    return (math.max(1, (size.width * scale).ceil()),
        math.max(1, (size.height * scale).ceil()));
  }

  /// Degrade quickly after sustained pressure; recover much more slowly.
  bool record(Duration latency) {
    final us = latency.inMicroseconds;
    if (us > 24000) {
      _slow++;
      _fast = 0;
    } else if (us < 8000) {
      _fast++;
      _slow = 0;
    } else {
      _slow = _fast = 0;
    }
    if (_slow >= 6 && _level < scales.length - 1) {
      _level++;
    } else if (_fast >= 180 && _level > 0) {
      _level--;
    } else {
      return false;
    }
    _slow = _fast = 0;
    return true;
  }
}

class MeshShader {
  static Future<ui.FragmentProgram?>? _loading;

  static Future<ui.FragmentProgram?> load() => _loading ??= _load();

  static Future<ui.FragmentProgram?> _load() async {
    try {
      return await ui.FragmentProgram.fromAsset('shaders/mesh.frag');
    } catch (e) {
      debugPrint('Цвета обложки: шейдер не загрузился: $e');
      return null;
    }
  }
}

/// Rasterize the soft mesh into a small retained image, outside paint().
/// At most one asynchronous raster operation is in flight. Updates arriving
/// during it are coalesced into the latest frame; no queue of obsolete frames.
class MeshBackground extends StatefulWidget {
  final ValueListenable<double> clock;
  final MeshPaletteTransition palette;
  final double glow;

  const MeshBackground({
    super.key,
    required this.clock,
    required this.palette,
    required this.glow,
  });

  @override
  State<MeshBackground> createState() => _MeshBackgroundState();
}

class _MeshBackgroundState extends State<MeshBackground> {
  ui.FragmentProgram? _program;
  ui.FragmentShader? _shader;
  ui.Image? _image;
  Size _size = Size.zero;
  bool _enabled = true;
  bool _busy = false;
  bool _queued = false;
  bool _dirty = true;
  bool _reportedError = false;
  final _quality = MeshQualityController();
  int _lastWidth = 0, _lastHeight = 0;
  double? _lastClock, _lastGlow;
  MeshColors? _lastColors;

  @override
  void initState() {
    super.initState();
    widget.clock.addListener(_requestFrame);
    widget.palette.addListener(_requestFrame);
    MeshShader.load().then((program) {
      if (!mounted) return;
      _program = program;
      _requestFrame();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.of(context);
    if (_enabled != enabled) {
      _enabled = enabled;
      if (enabled) _requestFrame();
    }
  }

  @override
  void didUpdateWidget(covariant MeshBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clock != widget.clock) {
      oldWidget.clock.removeListener(_requestFrame);
      widget.clock.addListener(_requestFrame);
    }
    if (oldWidget.palette != widget.palette) {
      oldWidget.palette.removeListener(_requestFrame);
      oldWidget.palette.endFrame(this);
      widget.palette.addListener(_requestFrame);
    }
    if (oldWidget.glow != widget.glow ||
        oldWidget.clock != widget.clock ||
        oldWidget.palette != widget.palette) {
      _requestFrame();
    }
  }

  void _requestFrame() {
    _dirty = true;
    if (_queued || _busy || !_enabled || !mounted) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      if (!mounted || !_enabled || _busy || !_dirty ||
          _size.isEmpty || !_size.width.isFinite || !_size.height.isFinite) return;
      _dirty = false;
      if (_program == null) {
        // Keep palette transitions alive even on devices without the shader.
        if (_image == null) setState(() {});
        return;
      }
      unawaited(_render());
    });
  }

  Future<void> _render() async {
    // The effect has no fine detail. Keep the existing quarter-resolution
    // sampling, and bound the surface on very large/high-resolution windows.
    final (sw, sh) = _quality.dimensions(_size);
    final level = _quality.level;
    final time = widget.clock.value;
    final glow = widget.glow;
    final palette = widget.palette;
    final pal = palette.current;
    if (_image != null && sw == _lastWidth && sh == _lastHeight &&
        time == _lastClock && glow == _lastGlow &&
        (_lastColors?.same(pal) ?? false)) return;

    _busy = true;
    final timer = Stopwatch()..start();
    palette.beginFrame(this);
    ui.Picture? picture;
    try {
      final s = _shader ??= _program!.fragmentShader();
      var i = 0;
      void f(double v) => s.setFloat(i++, v);
      f(sw.toDouble());
      f(sh.toDouble());
      f(time);
      f(0); // beat
      for (final col in pal.c) {
        f(col.r);
        f(col.g);
        f(col.b);
      }
      f(0); // grain
      f(1); // dpr
      f(glow);
      // These six centers and gaussian radii depend only on time. Compute
      // them once per frame, rather than evaluating 18 sines per fragment.
      const homes = [(0.15, 0.2), (0.5, 0.15), (0.85, 0.2),
        (0.15, 0.8), (0.5, 0.85), (0.85, 0.8)];
      for (var j = 0; j < homes.length; j++) {
        final (x, y) = homes[j];
        f(x + 0.16 * math.sin(time * (0.11 + 0.017 * j) + j * 1.9));
        f(y + 0.14 * math.sin(time * (0.083 + 0.013 * j) * 2.0 + j * 2.7));
        final r = 0.42 + 0.05 * math.sin(time * 0.13 + j);
        f(1 / (r * r));
      }
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(
        Rect.fromLTWH(0, 0, sw.toDouble(), sh.toDouble()),
        Paint()..shader = s,
      );
      picture = rec.endRecording();
      final frame = await picture.toImage(sw, sh);
      timer.stop();
      if (!mounted || !_enabled) {
        frame.dispose();
        _dirty = true;
        return;
      }
      PerfLog.meshFrame(sw, sh, timer.elapsedMicroseconds, level);
      // Avoid changing resolution mid-transition; this also keeps isolated
      // stalls while loading covers from lowering the quality unnecessarily.
      if (!palette.isAnimating && _quality.record(timer.elapsed)) {
        _dirty = true;
      }
      // RawImage gives its render object its own image handle. Release our
      // previous handle when replacing the retained frame.
      final previous = _image;
      setState(() {
        _image = frame;
        _lastWidth = sw;
        _lastHeight = sh;
        _lastClock = time;
        _lastGlow = glow;
        _lastColors = pal;
      });
      previous?.dispose();
    } catch (e) {
      if (!_reportedError) {
        _reportedError = true;
        debugPrint('Цвета обложки: кадр не создан: $e');
      }
      if (mounted && _enabled && _image == null) setState(() {});
    } finally {
      picture?.dispose();
      palette.endFrame(this);
      _busy = false;
      if (!mounted) {
        _shader?.dispose();
        _shader = null;
      } else if (_dirty && _enabled) {
        _requestFrame();
      }
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      if (size != _size) {
        _size = size;
        if (size.width.isFinite && size.height.isFinite) _requestFrame();
      }
      final image = _image;
      return RepaintBoundary(
        child: image == null
            ? CustomPaint(
                painter: _MeshFallbackPainter(widget.palette.current),
                child: const SizedBox.expand(),
              )
            : RawImage(image: image, fit: BoxFit.fill,
                filterQuality: FilterQuality.medium),
      );
    },
  );

  @override
  void dispose() {
    widget.clock.removeListener(_requestFrame);
    widget.palette.removeListener(_requestFrame);
    widget.palette.endFrame(this);
    _image?.dispose();
    // The in-flight picture still uses the shader until its future settles.
    if (!_busy) _shader?.dispose();
    super.dispose();
  }
}

class _MeshFallbackPainter extends CustomPainter {
  final MeshColors palette;
  _MeshFallbackPainter(this.palette);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = palette.c[4]);
    for (var i = 0; i < 6; i++) {
      final c = Offset(size.width * (0.15 + 0.35 * (i % 3)),
          size.height * (i < 3 ? 0.2 : 0.8));
      final r = size.longestSide * 0.45;
      canvas.drawCircle(c, r, Paint()..shader = ui.Gradient.radial(
        c, r, [palette.c[i], palette.c[i].withValues(alpha: 0)],
      ));
    }
  }

  @override
  bool shouldRepaint(_MeshFallbackPainter old) => !palette.same(old.palette);
}
