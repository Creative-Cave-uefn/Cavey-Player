import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;

import '../core/models.dart';
import '../mobile_main.dart';
import '../ui/theme.dart';

/// Фон, как на ПК: обложка текущего трека один раз размывается в маленькую картинку,
/// дальше несколько её копий плавно вращаются и плывут (большой слой + три «пятна»).
/// На каждом кадре ничего не размывается, поэтому прокрутка не тормозит. Фон замирает,
/// когда приложение свёрнуто, и замедляется на паузе.
class MobileAmbient extends StatefulWidget {
  const MobileAmbient({super.key, required this.services, this.track, this.overlay = false});
  final MobileServices services;

  /// Фон открытого поверх всего плеера: пока он есть, нижний фон стоит (его всё равно не видно)
  final bool overlay;

  /// Сколько сейчас открыто фонов-накладок
  static final ValueNotifier<int> overlays = ValueNotifier(0);

  // Полноэкранные настройки имеют непрозрачную подложку. Останавливаем
  // декоративный дрейф за ней, не меняя сохранённый режим и звук.
  static int _opaqueSettingsDepth = 0;
  static final ValueNotifier<bool> _opaqueSettings = ValueNotifier(false)..addListener(_modeChanged);

  static void setOpaqueSettings(bool opened) {
    if (opened) {
      _opaqueSettingsDepth++;
    } else if (_opaqueSettingsDepth > 0) {
      _opaqueSettingsDepth--;
    }
    _opaqueSettings.value = _opaqueSettingsDepth > 0;
  }

  /// Поведение фона из настроек «Плеер»: live — пятна плывут, пока играет музыка; soft и reactive — стоит.
  /// (Реактивный оттенок пока не рисуется: нативный фон его не умеет, фон просто стоит)
  static final ValueNotifier<String> mode = ValueNotifier('live')..addListener(_modeChanged);
  static void _modeChanged() {
    _MobileAmbientState._sentPlaying = null;
    if (_MobileAmbientState._stack.isNotEmpty) _MobileAmbientState._stack.last._sendPlaying();
  }

  /// Чей цвет брать для фона. Если не задан — играющий сейчас трек (страница альбома задаёт обложку альбома)
  final Track? track;

  /// Фон рисует Android под прозрачным Flutter (CaveyAmbient.kt): слои двигает система, а Flutter не
  /// перерисовывает весь экран на каждом кадре фона. Здесь только готовятся картинки
  static bool native = false;
  static const _channel = MethodChannel('cavey/ambient');

  /// Есть ли нативный фон (в старой нативной части его нет — тогда фон рисует Flutter, как раньше)
  static Future<void> init() async {
    try {
      native = await _channel.invokeMethod<bool>('ping') ?? false;
    } catch (_) {
      native = false;
    }
  }

  /// Заранее готовит фон для обложки [t] (размытие и картинки для нативного фона), пока страница только
  /// начинает открываться: фон альбома меняется во время перехода, а не после него
  static Future<void> prepare(MobileServices services, Track t) => _MobileAmbientState._prepare(services, t);

  @override
  State<MobileAmbient> createState() => _MobileAmbientState();
}



class _MobileAmbientState extends State<MobileAmbient> with WidgetsBindingObserver {
  static final Map<String, ui.Image> _cache = {};
  static final List<String> _order = [];
  static final Expando<List<ui.Image>> _blobs = Expando();

  final ValueNotifier<double> _clock = ValueNotifier(0);
  /// Часы фона: таймер на 15 раз в секунду, а не Ticker. Ticker будит движок на каждом кадре экрана
  /// (до 120 в секунду), и Flutter каждый раз заново собирает и растрирует всю сцену — даже когда фон
  /// пропускает кадр. Это съедало процессор на главном экране, пока играет музыка
  Timer? _timer;
  final Stopwatch _watch = Stopwatch();
  bool _running = false;
  double _speed = 0.8;
  bool _hidden = false;
  bool _settled = false;

  String? _key;
  ui.Image? _image;
  int _seq = 0;
  Timer? _retry;
  int _attempts = 0;

  /// Открытые фоны по порядку: виден последний (страница поверх страницы)
  static final List<_MobileAmbientState> _stack = [];
  static final Expando<List<Uint8List>> _png = Expando();
  static Object? _shown = const Object();
  static bool? _sentPlaying;

  @override
  void initState() {
    super.initState();
    widget.services.player.addListener(_changed);
    if (MobileAmbient.native) {
      _stack.add(this);
      _sendPlaying();
      _sync();
      _push();
      return;
    }
    WidgetsBinding.instance.addObserver(this);
    MobileAmbient._opaqueSettings.addListener(_updateTicker);
    MobileAmbient.mode.addListener(_updateTicker);
    if (widget.overlay) {
      MobileAmbient.overlays.value++;
    } else {
      MobileAmbient.overlays.addListener(_updateTicker);
    }
    _updateTicker();
    _sync();
  }

  @override
  void didUpdateWidget(MobileAmbient old) {
    super.didUpdateWidget(old);
    if (old.track?.id != widget.track?.id) _sync();
  }

  @override
  void dispose() {
    widget.services.player.removeListener(_changed);
    if (MobileAmbient.native) {
      final top = _stack.isNotEmpty && identical(_stack.last, this);
      _stack.remove(this);
      _retry?.cancel();
      _clock.dispose();
      super.dispose();
      if (top && _stack.isNotEmpty) _stack.last._push();
      return;
    }
    WidgetsBinding.instance.removeObserver(this);
    MobileAmbient._opaqueSettings.removeListener(_updateTicker);
    MobileAmbient.mode.removeListener(_updateTicker);
    if (widget.overlay) {
      MobileAmbient.overlays.value--;
    } else {
      MobileAmbient.overlays.removeListener(_updateTicker);
    }
    _retry?.cancel();
    _timer?.cancel();
    _clock.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _hidden = state == AppLifecycleState.hidden || state == AppLifecycleState.paused || state == AppLifecycleState.inactive;
    _updateTicker();
  }

  void _changed() {
    _sync();
    if (MobileAmbient.native) {
      _sendPlaying();
    } else {
      _updateTicker();
    }
  }

  void _sendPlaying() {
    // Спокойный фон: для системы музыка «на паузе», пятна стоят
    final on = widget.services.player.playing && MobileAmbient.mode.value == 'live' && !MobileAmbient._opaqueSettings.value;
    if (_sentPlaying == on) return;
    _sentPlaying = on;
    MobileAmbient._channel.invokeMethod('playing', on).catchError((_) => null);
  }

  void _setImage(ui.Image? img) {
    setState(() => _image = img);
    _push();
  }

  /// Отдать свою картинку нативному фону, если этот фон сейчас сверху
  Future<void> _push() async {
    if (!MobileAmbient.native || !mounted || _stack.isEmpty || !identical(_stack.last, this)) return;
    final img = _image;
    final key = img == null ? null : _key;
    if (identical(_shown, img) && img != null) return;
    List<Uint8List>? images;
    if (img != null) {
      images = _png[img];
      if (images == null) {
        final layers = [img, ...?_blobs[img]];
        final out = <Uint8List>[];
        for (final l in layers) {
          final b = await l.toByteData(format: ui.ImageByteFormat.png);
          if (b == null) return;
          out.add(b.buffer.asUint8List());
        }
        images = _png[img] = out;
      }
      if (!mounted || !identical(_image, img) || !identical(_stack.last, this)) return;
    } else if (_image == null && _key != null) {
      return; // обложка ещё грузится: пусть пока виден прежний фон
    }
    _shown = img;
    MobileAmbient._channel.invokeMethod('show', {'key': key, 'images': images}).catchError((_) => null);
  }

  void _updateTicker() {
    if (!mounted || MobileAmbient.native) return;
    final moving = widget.services.player.playing && MobileAmbient.mode.value == 'live';
    final paused = !moving && _settled;
    if (moving) _settled = false;
    final covered = !widget.overlay && MobileAmbient.overlays.value > 0;
    final mute = _hidden || paused || covered || MobileAmbient._opaqueSettings.value;
    if (_running == !mute) return;
    _running = !mute;
    _timer?.cancel();
    _timer = null;
    if (_running) {
      _watch
        ..reset()
        ..start();
      // 15 кадров в секунду: движение медленное, разницы почти не видно
      _timer = Timer.periodic(const Duration(microseconds: 1000000 ~/ 15), (_) => _onTick());
    } else {
      _watch.stop();
    }
  }

  void _onTick() {
    final dt = _watch.elapsedMicroseconds / 1e6;
    _watch
      ..reset()
      ..start();
    final playing = widget.services.player.playing && MobileAmbient.mode.value == 'live';
    final target = playing ? 1.0 : 0.0;
    _speed += (target - _speed) * math.min(1.0, dt * 0.8);
    _clock.value += math.min(dt, 0.1) * _speed;
    if (!playing && _speed < 0.03) {
      _settled = true;
      _updateTicker();
    }
  }

  Future<void> _sync() async {
    final Track? t = widget.track ?? widget.services.player.current;
    final key = t?.id;
    if (key == _key) return;
    _key = key;
    final seq = ++_seq;
    _retry?.cancel();
    if (t == null) {
      if (mounted) _setImage(null);
      return;
    }
    final hit = _cache[t.id];
    if (hit != null) {
      _setImage(hit);
      return;
    }
    ui.Image? img;
    try {
      final covers = widget.services.covers;
      final Uint8List? bytes = covers.peek(t, px: 160) ?? await covers.forTrack(t, px: 160);
      if (bytes != null) img = await _blurred(await _decode(bytes));
    } catch (_) {}
    if (img != null && !_cache.containsKey(t.id)) {
      _cache[t.id] = img;
      _order.add(t.id);
      if (_order.length > 16) _cache.remove(_order.removeAt(0));
    }
    if (!mounted || seq != _seq) return;
    _setImage(img);
    if (img == null && _attempts < 4) {
      // Обложка могла ещё не загрузиться: пробуем позже
      _attempts++;
      _retry = Timer(Duration(seconds: 3 * _attempts), () {
        if (!mounted) return;
        _key = null;
        _sync();
      });
    } else if (img != null) {
      _attempts = 0;
    }
  }

  static final Set<String> _preparing = {};
  static Future<void> _prepare(MobileServices services, Track t) async {
    if (_preparing.contains(t.id)) return;
    _preparing.add(t.id);
    try {
      var img = _cache[t.id];
      if (img == null) {
        final bytes = services.covers.peek(t, px: 160) ?? await services.covers.forTrack(t, px: 160);
        if (bytes == null) return;
        img = await _blurred(await _decode(bytes));
        if (img == null) return;
        if (!_cache.containsKey(t.id)) {
          _cache[t.id] = img;
          _order.add(t.id);
          if (_order.length > 16) _cache.remove(_order.removeAt(0));
        }
        img = _cache[t.id]!;
      }
      if (MobileAmbient.native && _png[img] == null) {
        final out = <Uint8List>[];
        for (final l in [img, ...?_blobs[img]]) {
          final b = await l.toByteData(format: ui.ImageByteFormat.png);
          if (b == null) return;
          out.add(b.buffer.asUint8List());
        }
        _png[img] = out;
      }
    } catch (_) {
    } finally {
      _preparing.remove(t.id);
    }
  }

  static Future<ui.Image?> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 96);
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  }

  /// Насыщенность и контраст: после сильного размытия цвета сходятся к серому, здесь их возвращаем
  static ColorFilter _vivid({double sat = 1.45, double contrast = 1.15}) {
    const lr = 0.2126, lg = 0.7152, lb = 0.0722;
    final k = contrast, o = 128 * (1 - contrast);
    List<double> row(double r, double g, double b) => [k * r, k * g, k * b, 0, o];
    return ColorFilter.matrix([
      ...row(lr * (1 - sat) + sat, lg * (1 - sat), lb * (1 - sat)),
      ...row(lr * (1 - sat), lg * (1 - sat) + sat, lb * (1 - sat)),
      ...row(lr * (1 - sat), lg * (1 - sat), lb * (1 - sat) + sat),
      0, 0, 0, 1, 0,
    ]);
  }

  /// Размывает [part] картинки (доли 0..1) в квадрат [size]; [fade] — края уходят в прозрачность
  static Future<ui.Image> _blurPart(ui.Image src, Rect part, {required double sigma, bool fade = false}) async {
    const size = 288.0;
    final w = src.width.toDouble(), h = src.height.toDouble();
    final from = Rect.fromLTRB(part.left * w, part.top * h, part.right * w, part.bottom * h);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.saveLayer(const Rect.fromLTWH(0, 0, size, size), Paint()..colorFilter = _vivid());
    canvas.drawImageRect(
        src,
        from,
        const Rect.fromLTWH(-44, -44, size + 88, size + 88),
        Paint()
          ..filterQuality = FilterQuality.medium
          ..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp));
    canvas.restore();
    if (fade) {
      const r = Rect.fromLTWH(0, 0, size, size);
      canvas.drawRect(
        r,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = RadialGradient(colors: _fadeColors(Colors.white), stops: _fadeStops()).createShader(r),
      );
    }
    return rec.endRecording().toImage(size.toInt(), size.toInt());
  }

  /// Основа — вся обложка; пятна — разные её углы, у каждого свой цвет. Раньше все слои были одной и той же
  /// картинкой, и фон сливался в один оттенок
  static Future<ui.Image?> _blurred(ui.Image? src) async {
    if (src == null) return null;
    try {
      final base = await _blurPart(src, const Rect.fromLTWH(0, 0, 1, 1), sigma: 26);
      _blobs[base] = [
        await _blurPart(src, const Rect.fromLTWH(0, 0, 0.55, 0.55), sigma: 18, fade: true),
        await _blurPart(src, const Rect.fromLTWH(0.45, 0.45, 0.55, 0.55), sigma: 18, fade: true),
        await _blurPart(src, const Rect.fromLTWH(0.45, 0, 0.55, 0.55), sigma: 18, fade: true),
      ];
      return base;
    } catch (_) {
      return null;
    } finally {
      src.dispose();
    }
  }

  static List<Color> _fadeColors(Color c, {int steps = 16}) => [
        for (var i = 0; i <= steps; i++)
          () {
            final t = i / steps;
            return c.withValues(alpha: c.a * (1 - t * t * (3 - 2 * t)));
          }(),
      ];

  static List<double> _fadeStops({int steps = 16}) => [for (var i = 0; i <= steps; i++) i / steps];

  @override
  Widget build(BuildContext context) {
    if (MobileAmbient.native) {
      // Страница поверх другой стирает всё под собой до нативного фона — так нижние страницы не просвечивают
      return widget.overlay ? const CustomPaint(painter: _Hole(), child: SizedBox.expand()) : const SizedBox.expand();
    }
    final img = _image;
    return RepaintBoundary(
      child: Stack(fit: StackFit.expand, children: [
        const ColoredBox(color: C.bg),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 600),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, if (current != null) current]),
          child: img == null
              ? const _BrandGlow(key: ValueKey('brand'))
              : CustomPaint(
                  key: ValueKey(img),
                  painter: _LivingPainter(img, _blobs[img] ?? [img, img, img], _clock),
                  child: const SizedBox.expand(),
                ),
        ),
        // Затемнение: снизу темнее, там плеер и навигация
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x40000000), Color(0x8C000000)],
            ),
          ),
        ),
      ]),
    );
  }
}

/// Пока ничего не играет: мягкое свечение фирменных цветов, как на ПК
class _BrandGlow extends StatelessWidget {
  const _BrandGlow({super.key});

  @override
  Widget build(BuildContext context) => const DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(-0.3, -0.6),
            radius: 1.3,
            colors: [Color(0xFF2A3266), Color(0xFF151A36), C.bg],
            stops: [0.0, 0.5, 1.0],
          ),
        ),
      );
}

class _LivingPainter extends CustomPainter {
  _LivingPainter(this.base, this.blobs, this.clock) : super(repaint: clock);
  final ui.Image base;
  final List<ui.Image> blobs;
  final ValueListenable<double> clock;

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.value;
    final w = size.width, h = size.height;
    final m = math.max(w, h);
    final c = size.center(Offset.zero);
    // Картинки маленькие и только растягиваются: сглаживания low хватает, medium (с mip-уровнями) дороже
    final paint = Paint()..filterQuality = FilterQuality.low;

    void layer(ui.Image img, double rot, Offset off, double scale, double alpha) {
      canvas.save();
      canvas.translate(c.dx + off.dx, c.dy + off.dy);
      canvas.rotate(rot);
      final s = m * scale;
      paint.color = Color.fromRGBO(255, 255, 255, alpha);
      canvas.drawImageRect(img, Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
          Rect.fromCenter(center: Offset.zero, width: s, height: s), paint);
      canvas.restore();
    }

    double breathe(double speed, double phase) => 1 + 0.12 * math.sin(t * speed + phase);
    layer(base, t * 0.16, Offset(math.sin(t * 0.33) * w * 0.1, math.cos(t * 0.27) * h * 0.1), 2.0 * breathe(0.4, 0), 0.9);
    layer(blobs[0], -t * 0.27 + 1.3, Offset(math.sin(t * 0.45 + 1) * w * 0.38, math.sin(t * 0.9 + 2) * h * 0.3), 1.2 * breathe(0.55, 1), 0.8);
    layer(blobs[1], t * 0.35 + 2.6, Offset(math.cos(t * 0.38 + 3) * w * 0.4, math.sin(t * 0.76) * h * 0.34), 0.95 * breathe(0.7, 2), 0.75);
    layer(blobs[2], t * 0.22 + 4.1, Offset(math.sin(t * 0.31 + 4) * w * 0.3, math.cos(t * 0.62 + 1) * h * 0.36), 0.75 * breathe(0.5, 3), 0.7);
  }

  @override
  bool shouldRepaint(_LivingPainter old) => !identical(old.base, base) || !identical(old.blobs, blobs);
}

/// Прозрачная «дыра» до нативного фона: стирает то, что Flutter нарисовал под ней
class _Hole extends CustomPainter {
  const _Hole();

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(Offset.zero & size, Paint()..blendMode = BlendMode.clear);

  @override
  bool shouldRepaint(_Hole old) => false;
}


/// Подложка страницы, которая растёт поверх другой (переход из плитки, лист): с нативным фоном
/// вырезает дыру до него, иначе — тёмная основа. Так нижняя страница не просвечивает сквозь верхнюю
class AmbientHole extends StatelessWidget {
  const AmbientHole({super.key});

  @override
  Widget build(BuildContext context) =>
      MobileAmbient.native ? const CustomPaint(painter: _Hole(), child: SizedBox.expand()) : const ColoredBox(color: C.bg);
}
