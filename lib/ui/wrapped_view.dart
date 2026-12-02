import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app.dart';
import '../core/beat_map.dart';
import '../core/models.dart';
import '../core/social.dart' show Member;
import '../core/wrapped.dart';
import 'theme.dart';
import 'window_bar.dart' show windowBarSolid;
import 'web_views.dart' show ArtistPhoto;
import 'widgets.dart' hide plural;

/// Cavey Wrapped 2026 — итоги года «историями» в духе Spotify Wrapped 2026:
/// тёмный фон, контурные линии как на топографической карте, светящиеся пятна-ауры,
/// которые пульсируют, пока играет музыка, пак карточек исполнителей, виниловая коробка
/// альбома года и чек прослушиваний.

const kWrappedYear = 2026;

/// Ключ в настройках вида: Wrapped включён из секретных настроек
const kWrappedFlag = 'secret.wrapped2026';

/// Музыка в Wrapped (по умолчанию включена)
const kWrappedMusic = 'secret.wrapped.music';

bool wrappedEnabled(AppServices app) => app.settings.viewOf(kWrappedFlag, '0') == '1';

/// Считает итоги по своему файлу статуса и файлам компании
WrappedStats wrappedFor(AppServices app, {int year = kWrappedYear}) {
  final me = app.lib.me;
  final members = app.social.members;
  final mine = me == null ? null : members[me];
  ListenLog log(Member m) => ListenLog(m.plays, m.time);
  return computeWrapped(
    year: year,
    me: mine == null ? const ListenLog({}, {}) : log(mine),
    others: {
      for (final e in members.entries)
        if (e.key != me) e.key: log(e.value),
    },
    track: (id) {
      final t = app.lib.data.tracks[id];
      return t == null || app.lib.data.hidden.contains(id) ? null : t;
    },
    resolve: app.lib.data.resolve,
  );
}

/// Открывает Wrapped поверх всего окна
Future<void> openWrapped(BuildContext context) {
  final app = Services.of(context);
  final stats = wrappedFor(app);
  return Navigator.of(context, rootNavigator: true).push(PageRouteBuilder(
    opaque: true,
    transitionDuration: const Duration(milliseconds: 450),
    reverseTransitionDuration: const Duration(milliseconds: 300),
    pageBuilder: (_, __, ___) => WrappedScreen(stats: stats),
    transitionsBuilder: (_, a, __, child) => FadeTransition(
      opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
      child: ScaleTransition(scale: Tween(begin: 1.04, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)), child: child),
    ),
  ));
}

// ---------------------------------------------------------------------------
// Цвета
// ---------------------------------------------------------------------------

/// Палитра одной истории: фон, три ауры, контурные линии и акцент для текста
class WrappedPalette {
  final Color bg;
  final Color a;
  final Color b;
  final Color c;
  final Color line;
  final Color accent;
  const WrappedPalette(this.bg, this.a, this.b, this.c, this.line, this.accent);

  static WrappedPalette lerp(WrappedPalette x, WrappedPalette y, double t) => WrappedPalette(
        Color.lerp(x.bg, y.bg, t)!,
        Color.lerp(x.a, y.a, t)!,
        Color.lerp(x.b, y.b, t)!,
        Color.lerp(x.c, y.c, t)!,
        Color.lerp(x.line, y.line, t)!,
        Color.lerp(x.accent, y.accent, t)!,
      );
}

/// Цвет за рамкой историй и шапки окна, пока открыт Wrapped
const _kOuter = Color(0xFF050409);

const _yellow = Color(0xFFFFD23F);
const _violet = Color(0xFF8B5CFF);
const _ink = Color(0xFFF6F1E7);

const _palettes = <WrappedPalette>[
  // Ночь: фиолетовый и жёлтый — главные цвета этого года
  WrappedPalette(Color(0xFF0E0820), Color(0xFF6D2CFF), Color(0xFFFFC93C), Color(0xFFFF4FA3), Color(0xFFD9C8FF), _yellow),
  // Северное сияние
  WrappedPalette(Color(0xFF06141A), Color(0xFF15C6A5), Color(0xFFC6F432), Color(0xFF5B6CFF), Color(0xFFB9F5E1), Color(0xFFC6F432)),
  // Закат
  WrappedPalette(Color(0xFF1A0A10), Color(0xFFFF4F6D), Color(0xFFFF9A3C), Color(0xFF8B5CFF), Color(0xFFFFC9D6), Color(0xFFFFB13C)),
  // Глубина
  WrappedPalette(Color(0xFF070B1E), Color(0xFF2F6BFF), Color(0xFF8B5CFF), Color(0xFF00E0FF), Color(0xFFA9C4FF), Color(0xFF7FD8FF)),
  // Неон
  WrappedPalette(Color(0xFF12061A), Color(0xFFE23CFF), Color(0xFF6D2CFF), Color(0xFFFFD23F), Color(0xFFF0A8FF), Color(0xFFFF7BEA)),
  // Лайм
  WrappedPalette(Color(0xFF0B1206), Color(0xFF9BE22F), Color(0xFFFFD23F), Color(0xFF15C6A5), Color(0xFFD2F5D0), Color(0xFFD7FF5C)),
];

TextStyle _mono(double size, {Color color = const Color(0xFF1A1A1A), FontWeight weight = FontWeight.w500}) {
  final base = TextStyle(fontSize: size, color: color, fontWeight: weight, height: 1.35, letterSpacing: 0.2);
  try {
    return GoogleFonts.getFont('JetBrains Mono', textStyle: base);
  } catch (_) {
    return base.copyWith(fontFamily: 'Consolas');
  }
}

TextStyle _head(double size, {Color color = _ink, double height = 1.05}) => brand(size, color: color).copyWith(height: height, letterSpacing: -0.5);

TextStyle _body(double size, {Color color = _ink, FontWeight weight = FontWeight.w600, double? height}) {
  final base = TextStyle(fontSize: size, color: color, fontWeight: weight, height: height ?? 1.3);
  try {
    return GoogleFonts.getFont('Golos Text', textStyle: base);
  } catch (_) {
    return base;
  }
}

// ---------------------------------------------------------------------------
// Фон: топографические линии и ауры
// ---------------------------------------------------------------------------

/// Контурные линии поля, которое медленно течёт. Ауры — пики поля, поэтому линии
/// обтекают светящиеся пятна, как горизонтали вершину на карте. Пока играет музыка, всё пульсирует
class _TopoPainter extends CustomPainter {
  final ValueListenable<double> clock;
  final WrappedPalette Function() palette;
  /// Удар и громкость музыки прямо сейчас, 0..1 (см. BeatTracker)
  final (double, double) Function() pulse;
  final double seed;
  _TopoPainter({required this.clock, required this.palette, required this.pulse, required this.seed, required Listenable repaint})
      : super(repaint: repaint);

  static const _cols = 36;

  /// Плёночное зерно: квадрат случайного серого шума, кладётся поверх в режиме «перекрытие»
  /// по одному зерну на физический пиксель и меняется 24 раза в секунду
  static ui.Image? _noise;
  static bool _noiseAsked = false;

  static void _makeNoise() {
    if (_noiseAsked) return;
    _noiseAsked = true;
    const size = 256;
    final r = Random(5);
    final px = Uint8List(size * size * 4);
    for (var i = 0; i < size * size; i++) {
      // Сумма трёх случайных — шум ближе к нормальному: мягче, без «соли с перцем»
      final v = ((r.nextInt(256) + r.nextInt(256) + r.nextInt(256)) / 3).round();
      px[i * 4] = v;
      px[i * 4 + 1] = v;
      px[i * 4 + 2] = v;
      px[i * 4 + 3] = 255;
    }
    ui.decodeImageFromPixels(px, size, size, ui.PixelFormat.rgba8888, (img) => _noise = img);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final pal = palette();
    final t = clock.value + seed * 37;
    final w = size.width, h = size.height;
    canvas.drawRect(Offset.zero & size, Paint()..color = pal.bg);

    // Удар и громкость — из самого трека, который сейчас играет
    final (beat, level) = pulse();

    // Ауры
    final centers = <Offset>[];
    final colors = [pal.a, pal.b, pal.c];
    for (var i = 0; i < 3; i++) {
      final cx = 0.5 + 0.34 * sin(t * (0.19 + i * 0.05) + i * 2.1 + seed);
      final cy = 0.5 + 0.36 * cos(t * (0.15 + i * 0.04) + i * 1.7 + seed * 2);
      centers.add(Offset(cx, cy));
      final r = w * (0.58 + 0.05 * sin(t * 0.7 + i)) * (1 + 0.12 * level + 0.08 * beat);
      final c = Offset(cx * w, cy * h);
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = ui.Gradient.radial(c, r, [colors[i].withValues(alpha: 0.55), colors[i].withValues(alpha: 0.18), colors[i].withValues(alpha: 0)],
              [0, 0.45, 1]),
      );
    }

    // Поле на сетке
    final cell = w / _cols;
    final rows = (h / cell).ceil();
    final aspect = h / w;
    final f = List.generate(rows + 1, (_) => List<double>.filled(_cols + 1, 0));
    for (var j = 0; j <= rows; j++) {
      final v = j / rows * aspect;
      for (var i = 0; i <= _cols; i++) {
        final u = i / _cols;
        var val = sin(u * 3.1 + t * 0.31) +
            sin(v * 2.4 - t * 0.23 + 1.3) +
            0.7 * sin((u + v) * 4.3 + t * 0.17) +
            0.5 * sin((u - v) * 5.7 - t * 0.21 + seed);
        for (var k = 0; k < 3; k++) {
          final dx = u - centers[k].dx;
          final dy = v - centers[k].dy * aspect;
          val += (1.7 + 0.5 * beat) * exp(-(dx * dx + dy * dy) / 0.07);
        }
        f[j][i] = val;
      }
    }

    // Изолинии (марширующие квадраты)
    const levels = 16;
    for (var li = 0; li < levels; li++) {
      final level = -2.6 + li * 0.36;
      final path = Path();
      for (var j = 0; j < rows; j++) {
        final y0 = j * cell, y1 = (j + 1) * cell;
        final r0 = f[j], r1 = f[j + 1];
        for (var i = 0; i < _cols; i++) {
          final a = r0[i], b = r0[i + 1], c = r1[i + 1], d = r1[i];
          final idx = (a > level ? 8 : 0) | (b > level ? 4 : 0) | (c > level ? 2 : 0) | (d > level ? 1 : 0);
          if (idx == 0 || idx == 15) continue;
          final x0 = i * cell, x1 = (i + 1) * cell;
          Offset top() => Offset(x0 + (level - a) / (b - a) * cell, y0);
          Offset right() => Offset(x1, y0 + (level - b) / (c - b) * cell);
          Offset bottom() => Offset(x0 + (level - d) / (c - d) * cell, y1);
          Offset left() => Offset(x0, y0 + (level - a) / (d - a) * cell);
          void seg(Offset p, Offset q) {
            path.moveTo(p.dx, p.dy);
            path.lineTo(q.dx, q.dy);
          }

          switch (idx) {
            case 1:
            case 14:
              seg(left(), bottom());
            case 2:
            case 13:
              seg(bottom(), right());
            case 3:
            case 12:
              seg(left(), right());
            case 4:
            case 11:
              seg(top(), right());
            case 5:
              seg(left(), bottom());
              seg(top(), right());
            case 6:
            case 9:
              seg(top(), bottom());
            case 7:
            case 8:
              seg(left(), top());
            case 10:
              seg(left(), top());
              seg(bottom(), right());
          }
        }
      }
      final major = li % 4 == 0;
      final k = li / (levels - 1);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = (major ? 1.3 : 0.7) * (1 + 0.35 * beat)
          ..color = Color.lerp(pal.line, Colors.white, k * 0.5)!.withValues(alpha: (major ? 0.32 : 0.13) + 0.12 * beat),
      );
    }

    // Лёгкая виньетка, чтобы текст читался
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.linear(Offset.zero, Offset(0, h), [
          Colors.black.withValues(alpha: 0.35),
          Colors.transparent,
          Colors.transparent,
          Colors.black.withValues(alpha: 0.45),
        ], [
          0,
          0.22,
          0.7,
          1
        ]),
    );
    _grainOver(canvas, size);
  }

  void _grainOver(Canvas canvas, Size size) {
    _makeNoise();
    final img = _noise;
    if (img == null) return;
    // Масштаб холста (рамка историй уменьшена целиком) и плотность пикселей экрана:
    // рисуем в физических пикселях, чтобы зерно было мелким и чётким при любом размере окна
    final m = canvas.getTransform();
    final sx = sqrt(m[0] * m[0] + m[1] * m[1]);
    final views = ui.PlatformDispatcher.instance.views;
    final dpr = views.isEmpty ? 1.0 : views.first.devicePixelRatio;
    final k = (sx * dpr).clamp(0.25, 8.0);
    final r = Random((clock.value * 24).floor());
    final shift = Matrix4.translationValues(r.nextDouble() * 256, r.nextDouble() * 256, 0);
    canvas.save();
    canvas.scale(1 / k);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width * k, size.height * k),
      Paint()
        ..shader = ImageShader(img, TileMode.repeated, TileMode.repeated, shift.storage)
        ..blendMode = BlendMode.overlay
        ..color = const Color(0x8C000000),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TopoPainter old) => true;
}

// ---------------------------------------------------------------------------
// Экран
// ---------------------------------------------------------------------------

/// Одна история: палитра, своё время показа и содержимое по ходу появления (0..1)
class _Story {
  final String id;
  final int pal;
  final Duration duration;
  final Widget Function(BuildContext context, double t) build;
  const _Story(this.id, this.pal, this.build, {this.duration = const Duration(seconds: 8)});
}

/// Размер «телефона», под который свёрстаны истории; на экране он масштабируется целиком
const _kW = 405.0;
const _kH = 720.0;

class WrappedScreen extends StatefulWidget {
  final WrappedStats stats;
  const WrappedScreen({super.key, required this.stats});

  @override
  State<WrappedScreen> createState() => _WrappedScreenState();
}

class _WrappedScreenState extends State<WrappedScreen> with TickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<double> _clock = ValueNotifier(0);
  late final AnimationController _enter;
  late final AnimationController _progress;
  final GlobalKey _frameKey = GlobalKey();
  final FocusNode _focus = FocusNode();
  late List<_Story> _stories;
  int _i = 0;
  int _fromPal = 0;
  bool _paused = false;
  String? _saved;

  /// Предыдущая история: тает и улетает «на камеру», пока появляется новая
  int? _prevI;

  late AppServices _app;
  bool _music = true;
  bool _startedMusic = false;
  int _musicGen = 0;

  WrappedStats get s => widget.stats;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((e) => _clock.value = e.inMicroseconds / 1e6)..start();
    _enter = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));
    _progress = AnimationController(vsync: this)
      ..addStatusListener((st) {
        if (st == AnimationStatus.completed) _next();
      });
    _stories = _buildStories();
    _enter.forward(from: 0);
    _progress.duration = _stories[0].duration;
    _progress.forward(from: 0);
    // Шапка окна над Wrapped — того же цвета, что края его фона
    windowBarSolid.value = _kOuter;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_soundtrack());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _app = Services.of(context);
    _music = _app.settings.viewOf(kWrappedMusic, '1') == '1';
  }

  Track? _top(int k) => k < s.topTracks.length ? s.topTracks[k].track : null;

  /// Своя музыка у каждой истории, как в Spotify Wrapped
  Track? _trackFor(String id) =>
      (switch (id) {
        'first' => s.intro?.track,
        'minutes' => _top(1),
        'receipt' => _top(2),
        'cards' => s.topArtists.isEmpty ? null : s.topArtists.first.top,
        'album' => s.topAlbum?.sample,
        'status' => _top(4) ?? _top(1),
        'age' => _top(3),
        'twin' => s.twin?.gift,
        'rank' => _top(2),
        _ => _top(0),
      }) ??
      _top(0);

  Future<void> _soundtrack() async {
    if (!_music || !s.enough || !mounted) return;
    final t = _trackFor(_stories[_i].id);
    if (t == null) return;
    final player = _app.player;
    final gen = ++_musicGen;
    if (player.current?.id == t.id) {
      if (!player.playing) unawaited(player.play());
      return;
    }
    _startedMusic = true;
    try {
      await player.playTracks([t], 0);
      // Сразу с припева: ждём, когда станет известна длительность, и прыгаем на треть трека
      for (var k = 0; k < 40 && gen == _musicGen && mounted; k++) {
        final d = player.duration;
        if (player.current?.id == t.id && d > const Duration(seconds: 40)) {
          await player.seek(d * 0.3);
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    } catch (_) {}
  }

  void _toggleMusic() {
    setState(() => _music = !_music);
    _app.settings.view[kWrappedMusic] = _music ? '1' : '0';
    _app.lib.viewChanged();
    if (_music) {
      unawaited(_soundtrack());
    } else {
      _musicGen++;
      if (_app.player.playing) unawaited(_app.player.pause());
    }
  }

  @override
  void dispose() {
    windowBarSolid.value = null;
    _musicGen++;
    if (_startedMusic && _app.player.playing) unawaited(_app.player.pause());
    _ticker.dispose();
    _enter.dispose();
    _progress.dispose();
    _clock.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _show(int i) {
    final cur = _stories.isEmpty ? 0 : _stories[_i.clamp(0, _stories.length - 1)].pal;
    setState(() {
      _fromPal = cur;
      _prevI = i == _i ? null : _i;
      _i = i;
      _saved = null;
    });
    unawaited(_soundtrack());
    _enter.forward(from: 0);
    _progress.duration = _stories[i].duration;
    if (_paused) {
      _progress.value = 0;
    } else {
      _progress.forward(from: 0);
    }
  }

  void _next() {
    if (_i < _stories.length - 1) {
      _show(_i + 1);
    } else {
      _progress.value = 1; // последняя история остаётся на экране
    }
  }

  void _prev() {
    if (_i > 0) {
      _show(_i - 1);
    } else {
      _show(0);
    }
  }

  void _togglePause() {
    setState(() => _paused = !_paused);
    if (_paused) {
      _progress.stop();
    } else if (_progress.value < 1) {
      _progress.forward();
    }
  }

  void _close() {
    windowBarSolid.value = null; // шапка возвращается вместе с уходящим экраном, а не после
    Navigator.of(context).maybePop();
  }

  WrappedPalette _palette() {
    final to = _palettes[_stories[_i].pal % _palettes.length];
    final from = _palettes[_fromPal % _palettes.length];
    final k = Curves.easeInOut.transform((_enter.value / 0.5).clamp(0.0, 1.0));
    return WrappedPalette.lerp(from, to, k);
  }

  Future<void> _saveCard() async {
    try {
      final boundary = _frameKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return;
      final dir = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
      var file = File('${dir.path}${Platform.pathSeparator}Cavey-Wrapped-$kWrappedYear.png');
      for (var n = 2; file.existsSync(); n++) {
        file = File('${dir.path}${Platform.pathSeparator}Cavey-Wrapped-$kWrappedYear ($n).png');
      }
      await file.writeAsBytes(data.buffer.asUint8List());
      if (!mounted) return;
      setState(() => _saved = file.path);
      unawaited(launchUrl(Uri.file(file.path)));
    } catch (e) {
      if (mounted) setState(() => _saved = 'Не получилось сохранить: $e');
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.enter) {
      _next();
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      _prev();
    } else if (k == LogicalKeyboardKey.space) {
      _togglePause();
    } else if (k == LogicalKeyboardKey.escape) {
      _close();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Material(
        color: _kOuter,
        child: LayoutBuilder(builder: (context, box) {
          final maxH = box.maxHeight - 48;
          final maxW = box.maxWidth - 220;
          var fh = maxH;
          var fw = fh * _kW / _kH;
          if (fw > maxW) {
            fw = max(260.0, maxW);
            fh = fw * _kH / _kW;
          }
          final story = _stories[_i];
          final frame = RepaintBoundary(
            key: _frameKey,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: SizedBox(
                width: fw,
                height: fh,
                child: FittedBox(
                  child: SizedBox(
                    width: _kW,
                    height: _kH,
                    child: Stack(children: [
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _TopoPainter(
                            clock: _clock,
                            palette: _palette,
                            pulse: BeatTracker.of(app.player).now,
                            seed: _i * 1.37,
                            repaint: Listenable.merge([_clock, _enter]),
                          ),
                        ),
                      ),
                      if (_prevI != null)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: AnimatedBuilder(
                              animation: _enter,
                              builder: (context, _) {
                                final k = Curves.easeIn.transform((_enter.value / 0.22).clamp(0.0, 1.0));
                                if (k >= 1) return const SizedBox.shrink();
                                final old = _stories[_prevI!];
                                return Opacity(
                                  opacity: 1 - k,
                                  child: Transform.scale(
                                    scale: 1 + 0.12 * k,
                                    child: KeyedSubtree(
                                      key: ValueKey('old:${old.id}'),
                                      child: _WrappedScope(clock: _clock, child: old.build(context, 1)),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapUp: (d) => d.localPosition.dx < _kW * 0.3 ? _prev() : _next(),
                          onLongPressStart: (_) {
                            if (!_paused) _togglePause();
                          },
                          onLongPressEnd: (_) {
                            if (_paused) _togglePause();
                          },
                          child: AnimatedBuilder(
                            animation: _enter,
                            builder: (context, _) => KeyedSubtree(
                              key: ValueKey(story.id),
                              child: _WrappedScope(clock: _clock, child: story.build(context, _enter.value)),
                            ),
                          ),
                        ),
                      ),
                      // Полоски историй
                      Positioned(
                        left: 14,
                        right: 14,
                        top: 12,
                        child: AnimatedBuilder(
                          animation: _progress,
                          builder: (context, _) => Row(children: [
                            for (var k = 0; k < _stories.length; k++) ...[
                              if (k > 0) const SizedBox(width: 4),
                              Expanded(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(2),
                                  child: LinearProgressIndicator(
                                    value: k < _i ? 1 : (k == _i ? _progress.value : 0),
                                    minHeight: 3,
                                    backgroundColor: Colors.white.withValues(alpha: 0.25),
                                    valueColor: const AlwaysStoppedAnimation(Colors.white),
                                  ),
                                ),
                              ),
                            ],
                          ]),
                        ),
                      ),
                      Positioned(
                        left: 16,
                        top: 24,
                        child: Row(children: [
                          const BrandMark(size: 18),
                          const SizedBox(width: 7),
                          Text('Cavey Wrapped', style: _body(12.5, color: _ink.withValues(alpha: 0.85))),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          );
          final last = _i == _stories.length - 1;
          return Stack(children: [
            // Свет истории за рамкой
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _enter,
                builder: (context, _) {
                  final p = _palette();
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        radius: 0.9,
                        colors: [p.a.withValues(alpha: 0.22), p.bg.withValues(alpha: 0.5), _kOuter],
                        stops: const [0, 0.5, 1],
                      ),
                    ),
                  );
                },
              ),
            ),
            // Сверху фон уходит в цвет шапки окна, чтобы шов между ними не был виден
            const Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 90,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_kOuter, Color(0x00050409)]),
                  ),
                ),
              ),
            ),
            Center(
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                _SideButton(icon: Icons.chevron_left_rounded, tooltip: 'Назад (←)', onTap: _i > 0 ? _prev : null),
                const SizedBox(width: 22),
                frame,
                const SizedBox(width: 22),
                _SideButton(icon: Icons.chevron_right_rounded, tooltip: 'Дальше (→)', onTap: last ? null : _next),
              ]),
            ),
            Positioned(
              top: 16,
              right: 18,
              child: Row(children: [
                _SideButton(
                  icon: _music ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                  tooltip: _music ? 'Без музыки' : 'С музыкой',
                  small: true,
                  onTap: _toggleMusic,
                ),
                const SizedBox(width: 8),
                _SideButton(
                  icon: _paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                  tooltip: _paused ? 'Продолжить (пробел)' : 'Пауза (пробел)',
                  small: true,
                  onTap: _togglePause,
                ),
                const SizedBox(width: 8),
                _SideButton(icon: Icons.close_rounded, tooltip: 'Закрыть (Esc)', small: true, onTap: _close),
              ]),
            ),
            if (last)
              Positioned(
                right: 24,
                bottom: 24,
                child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  if (_saved != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 320),
                        child: Text(_saved!.startsWith('Не') ? _saved! : 'Сохранено: $_saved',
                            textAlign: TextAlign.right, style: _body(12, color: _ink.withValues(alpha: 0.7), weight: FontWeight.w500)),
                      ),
                    ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: _yellow, foregroundColor: const Color(0xFF1A1400)),
                    onPressed: _saveCard,
                    icon: const Icon(Icons.download_rounded),
                    label: const Text('Сохранить картинку'),
                  ),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: () => _show(0),
                    icon: const Icon(Icons.replay_rounded, color: _ink),
                    label: Text('Смотреть заново', style: _body(14)),
                  ),
                ]),
              ),
          ]);
        }),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Истории
  // -------------------------------------------------------------------------

  List<_Story> _buildStories() {
    final out = <_Story>[_Story('intro', 0, _intro, duration: const Duration(seconds: 6))];
    if (!s.enough) {
      out.add(_Story('few', 3, _notEnough, duration: const Duration(seconds: 12)));
      return out;
    }
    if (s.intro != null) out.add(_Story('first', 1, _first));
    out.add(_Story('minutes', 2, _minutes));
    out.add(_Story('receipt', 5, _receipt, duration: const Duration(seconds: 10)));
    out.add(_Story('song', 4, _topSong));
    if (s.topTracks.length > 1) out.add(_Story('songs', 3, _topSongs));
    if (s.topArtists.isNotEmpty) out.add(_Story('cards', 0, _cards, duration: const Duration(seconds: 10)));
    if (s.topAlbum != null) out.add(_Story('album', 2, _album));
    out.add(_Story('status', 4, _status));
    if (s.listeningAge != null) out.add(_Story('age', 1, _age));
    if (s.twin != null) out.add(_Story('twin', 3, _twin, duration: const Duration(seconds: 9)));
    if (s.rank != null) out.add(_Story('rank', 5, _rank));
    out.add(_Story('summary', 0, _summary, duration: const Duration(seconds: 15)));
    return out;
  }

  String get _name {
    final app = Services.of(context);
    final me = app.lib.me;
    return me == null ? '' : app.lib.firstNameOf(me);
  }

  WrappedPalette get _pal => _palettes[_stories[_i].pal % _palettes.length];

  Widget _intro(BuildContext context, double t) {
    final p = _pal;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 70, 28, 36),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _rise(t, 0.05, Text(_name.isEmpty ? 'Привет!' : 'Привет, $_name', style: _body(18, color: _ink.withValues(alpha: 0.85)))),
        const Spacer(),
        _reveal(t, 0.12, _OneLine(Text('Cavey', maxLines: 1, softWrap: false, style: _head(64)))),
        _reveal(t, 0.2, _OneLine(Text('Wrapped', maxLines: 1, softWrap: false, style: _head(64, color: p.accent)))),
        const SizedBox(height: 6),
        _rise(
          t,
          0.3,
          // Сначала полупрозрачная заготовка, потом цвет заливает её снизу вверх.
          // Без обводки: у этого шрифта контуры букв пересекаются, и обводка показывала стыки внутри цифр
          _OneLine(Stack(children: [
            Text('$kWrappedYear', maxLines: 1, softWrap: false, style: _head(120, height: 1, color: _ink.withValues(alpha: 0.14))),
            ClipRect(
              child: Align(
                alignment: Alignment.bottomCenter,
                heightFactor: Curves.easeOutCubic.transform(((t - 0.45) / 0.5).clamp(0.0, 1.0)),
                child: Text('$kWrappedYear', maxLines: 1, softWrap: false, style: _head(120, height: 1, color: p.b)),
              ),
            ),
          ])),
        ),
        const Spacer(),
        _rise(t, 0.55, Text('Год, который ты слушал(а) в Cavey. Сверим карты?', style: _body(17))),
        const SizedBox(height: 14),
        _rise(t, 0.65, Text('Нажимай справа, чтобы листать', style: _body(13, color: _ink.withValues(alpha: 0.6), weight: FontWeight.w500))),
      ]),
    );
  }

  Widget _notEnough(BuildContext context, double t) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 80, 28, 40),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Spacer(),
        _reveal(t, 0.05, Text('Карта пока почти пустая', style: _head(34))),
        const SizedBox(height: 18),
        _rise(
            t,
            0.2,
            Text(
                'За $kWrappedYear год Cavey насчитал ${s.minutes} ${plural(s.minutes, 'минуту', 'минуты', 'минут')} и ${s.totalPlays} '
                '${plural(s.totalPlays, 'прослушивание', 'прослушивания', 'прослушиваний')}. Для итогов нужно хотя бы пять.',
                style: _body(17))),
        const SizedBox(height: 14),
        _rise(t, 0.3, Text('Послушай ещё немного — Wrapped соберётся сам.', style: _body(15, color: _ink.withValues(alpha: 0.7)))),
        const Spacer(),
      ]),
    );
  }

  Widget _first(BuildContext context, double t) {
    final w = s.intro!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 74, 28, 36),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _rise(t, 0.05, _Kicker('С чего всё началось', color: _pal.accent)),
        const SizedBox(height: 10),
        _reveal(t, 0.12, Text('Твой год открыл этот трек', style: _head(32))),
        const Spacer(),
        Center(
          child: _pop(
            t,
            0.25,
            Transform.rotate(
              angle: -0.05,
              child: _CoverCard(track: w.track, size: 230, glow: _pal.a),
            ),
          ),
        ),
        const Spacer(),
        _rise(t, 0.45, Text(w.track.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: _head(26))),
        const SizedBox(height: 6),
        _rise(t, 0.5, Text(w.track.displayArtist, style: _body(17, color: _ink.withValues(alpha: 0.8)))),
        const SizedBox(height: 16),
        _rise(t, 0.6, _Chip(text: wrappedDate(s.introDay), color: _pal.accent)),
      ]),
    );
  }

  Widget _minutes(BuildContext context, double t) {
    final n = (s.minutes * Curves.easeOutCubic.transform(((t - 0.15) / 0.75).clamp(0.0, 1.0))).round();
    final hours = s.minutes / 60;
    final best = s.bestDay == null ? null : Duration(milliseconds: s.bestDayMs);
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 80, 28, 40),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _reveal(t, 0.05, Text('В этом году ты слушал(а)', style: _head(26))),
        const Spacer(),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(groupDigits(n), style: _head(110, color: _pal.accent, height: 1).copyWith(fontFeatures: const [ui.FontFeature.tabularFigures()])),
        ),
        _rise(t, 0.2, Text(plural(s.minutes, 'минуту', 'минуты', 'минут'), style: _head(36))),
        const Spacer(),
        _rise(
            t,
            0.55,
            Text(
                hours >= 24
                    ? 'Это ${(hours / 24).toStringAsFixed(1).replaceAll('.', ',')} суток музыки без перерыва.'
                    : 'Это ${hours.toStringAsFixed(1).replaceAll('.', ',')} ч музыки без перерыва.',
                style: _body(17))),
        if (best != null) ...[
          const SizedBox(height: 12),
          _rise(
              t,
              0.65,
              Text('Самый громкий день — ${wrappedDate(s.bestDay)}: ${formatDur(best)}.',
                  style: _body(15, color: _ink.withValues(alpha: 0.75), weight: FontWeight.w500))),
        ],
        const SizedBox(height: 12),
        _rise(
            t,
            0.72,
            Text('Музыка звучала ${s.daysListened} ${plural(s.daysListened, 'день', 'дня', 'дней')}.',
                style: _body(15, color: _ink.withValues(alpha: 0.75), weight: FontWeight.w500))),
      ]),
    );
  }

  Widget _receipt(BuildContext context, double t) {
    final months = [for (var m = 0; m < 12; m++) (monthsShort[m], s.byMonth[m] ~/ 60000)];
    final maxM = months.fold<int>(1, (a, b) => max(a, b.$2));
    final shown = Curves.easeOutCubic.transform(((t - 0.1) / 0.8).clamp(0.0, 1.0));
    const ink = Color(0xFF1B1B1F);
    Widget row(String a, String b, {bool bold = false}) => Row(children: [
          Text(a, style: _mono(11, color: ink, weight: bold ? FontWeight.w800 : FontWeight.w500)),
          const SizedBox(width: 6),
          Expanded(
            child: Text('.' * 60, maxLines: 1, overflow: TextOverflow.clip, style: _mono(11, color: ink.withValues(alpha: 0.35))),
          ),
          const SizedBox(width: 6),
          Text(b, style: _mono(11, color: ink, weight: bold ? FontWeight.w800 : FontWeight.w500)),
        ]);
    final paper = ClipPath(
      clipper: _ZigZag(),
      child: Container(
        width: 300,
        color: const Color(0xFFF7F3EA),
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 26),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text('CAVEY WRAPPED', textAlign: TextAlign.center, style: _mono(16, color: ink, weight: FontWeight.w800)),
          Text('ЧЕК ПРОСЛУШИВАНИЙ · $kWrappedYear', textAlign: TextAlign.center, style: _mono(10, color: ink)),
          if (_name.isNotEmpty) Text('ГОСТЬ: ${_name.toUpperCase()}', textAlign: TextAlign.center, style: _mono(10, color: ink)),
          const SizedBox(height: 8),
          Text('-' * 40, maxLines: 1, overflow: TextOverflow.clip, style: _mono(10, color: ink.withValues(alpha: 0.5))),
          for (final (m, n) in months)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Row(children: [
                SizedBox(width: 34, child: Text(m, style: _mono(11, color: ink))),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: max(0.02, n / maxM) * shown,
                      child: Container(height: 7, color: n == maxM && n > 0 ? const Color(0xFF6D2CFF) : ink.withValues(alpha: 0.75)),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(width: 60, child: Text('${groupDigits(n)} м', textAlign: TextAlign.right, style: _mono(11, color: ink))),
              ]),
            ),
          Text('-' * 40, maxLines: 1, overflow: TextOverflow.clip, style: _mono(10, color: ink.withValues(alpha: 0.5))),
          row('ТРЕКОВ', groupDigits(s.uniqueTracks)),
          row('ИСПОЛНИТЕЛЕЙ', groupDigits(s.uniqueArtists)),
          row('ПРОСЛУШИВАНИЙ', groupDigits(s.totalPlays)),
          row('ДНЕЙ С МУЗЫКОЙ', '${s.daysListened}'),
          const SizedBox(height: 4),
          row('ИТОГО, МИН', groupDigits(s.minutes), bold: true),
          const SizedBox(height: 10),
          SizedBox(height: 34, child: CustomPaint(painter: _Barcode(s.totalMs ^ s.uniqueTracks * 7919, ink))),
          const SizedBox(height: 4),
          Text('СПАСИБО, ЧТО СЛУШАЛИ С НАМИ', textAlign: TextAlign.center, style: _mono(9.5, color: ink)),
        ]),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 60, 24, 24),
      child: Column(children: [
        _reveal(t, 0.02, Text('Твой чек за год', style: _head(26))),
        const SizedBox(height: 16),
        Expanded(
          child: Align(
            alignment: Alignment.topCenter,
            child: ClipRect(
              child: Align(
                alignment: Alignment.bottomCenter,
                heightFactor: shown,
                child: Transform.rotate(angle: 0.015, child: paper),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _topSong(BuildContext context, double t) {
    final w = s.topTracks.first;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 74, 28, 30),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _rise(t, 0.05, _Kicker('Трек года', color: _pal.accent)),
        const SizedBox(height: 8),
        _reveal(t, 0.1, Text('Ты не мог(ла) остановиться', style: _head(30))),
        const Spacer(),
        SizedBox(
          width: double.infinity,
          height: 230,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned(
              left: 10 + 112 * Curves.easeOutBack.transform(((t - 0.3) / 0.5).clamp(0.0, 1.0)),
              top: 5,
              child: _Vinyl(track: w.track, size: 220),
            ),
            Positioned(left: 0, top: 0, child: _pop(t, 0.15, _CoverCard(track: w.track, size: 230, glow: _pal.a))),
          ]),
        ),
        const Spacer(),
        _rise(t, 0.4, Text(w.track.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: _head(28))),
        const SizedBox(height: 6),
        _rise(t, 0.45, Text(w.track.displayArtist, style: _body(17, color: _ink.withValues(alpha: 0.8)))),
        const SizedBox(height: 14),
        _rise(
          t,
          0.55,
          Row(children: [
            _Chip(text: '${w.plays} ${plural(w.plays, 'раз', 'раза', 'раз')}', color: _pal.accent),
            const SizedBox(width: 8),
            _Chip(text: formatDur(Duration(milliseconds: w.ms)), color: _pal.b),
            const Spacer(),
            _PlayPill(onTap: () => Services.of(context).player.playTracks([for (final x in s.topTracks) x.track], 0)),
          ]),
        ),
      ]),
    );
  }

  Widget _topSongs(BuildContext context, double t) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 74, 24, 30),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _reveal(t, 0.03, Text('Твои треки года', style: _head(32))),
        const SizedBox(height: 26),
        for (var k = 0; k < s.topTracks.length; k++)
          _rise(
            t,
            0.12 + k * 0.08,
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Row(children: [
                SizedBox(width: 44, child: Text('${k + 1}', style: _head(34, color: k == 0 ? _pal.accent : _ink))),
                CoverImage(track: s.topTracks[k].track, size: 64, radius: 8),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(s.topTracks[k].track.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: _body(17, weight: FontWeight.w700)),
                    Text(s.topTracks[k].track.displayArtist,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: _body(14, color: _ink.withValues(alpha: 0.7), weight: FontWeight.w500)),
                  ]),
                ),
                const SizedBox(width: 8),
                Text('×${s.topTracks[k].plays}', style: _body(15, color: _pal.accent, weight: FontWeight.w800)),
              ]),
            ),
          ),
        const Spacer(),
        _rise(t, 0.6, Align(alignment: Alignment.centerRight, child: _PlayPill(label: 'Включить все', onTap: () {
          Services.of(context).player.playTracks([for (final x in s.topTracks) x.track], 0);
        }))),
      ]),
    );
  }

  Widget _cards(BuildContext context, double t) {
    final list = s.topArtists;
    const xs = [-112.0, -56.0, 0.0, 56.0, 112.0];
    const angles = [-0.24, -0.12, 0.0, 0.12, 0.24];
    // Позиции: №1 в центре и сверху, дальше — по краям
    const slots = [2, 1, 3, 0, 4];
    final order = [for (var k = list.length - 1; k >= 0; k--) k]; // рисуем с последнего, №1 — поверх всех
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 72, 22, 26),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _rise(t, 0.02, _Kicker('Новый пак!', color: _pal.accent)),
        const SizedBox(height: 6),
        _reveal(t, 0.06, Text('Карточки твоих исполнителей года', style: _head(26))),
        const Spacer(),
        SizedBox(
          height: 250,
          width: double.infinity,
          child: Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
            for (final k in order)
              Builder(builder: (context) {
                final slot = slots[k];
                final local = Curves.easeOutCubic.transform(((t - 0.15 - (list.length - 1 - k) * 0.08) / 0.45).clamp(0.0, 1.0));
                final flip = Curves.easeInOut.transform(((t - 0.35 - (list.length - 1 - k) * 0.08) / 0.3).clamp(0.0, 1.0));
                return Transform.translate(
                  offset: Offset(xs[slot] * local, (1 - local) * 120 + (k == 0 ? -14.0 : (slot - 2).abs() * 8.0)),
                  child: Transform.rotate(
                    angle: angles[slot] * local,
                    child: Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.identity()
                        ..setEntry(3, 2, 0.0015)
                        ..rotateY(pi * (1 - flip)),
                      child: flip < 0.5
                          // Рубашка видна, пока карточка повёрнута больше чем на 90°: разворачиваем её обратно, иначе логотип зеркальный
                          ? Transform(alignment: Alignment.center, transform: Matrix4.rotationY(pi), child: const _CardBack())
                          : _ArtistCard(artist: list[k], rank: k + 1, pal: _pal, big: k == 0),
                    ),
                  ),
                );
              }),
          ]),
        ),
        const Spacer(),
        for (var k = 0; k < list.length; k++)
          _rise(
            t,
            0.55 + k * 0.05,
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Row(children: [
                SizedBox(width: 26, child: Text('${k + 1}', style: _body(15, color: k == 0 ? _pal.accent : _ink.withValues(alpha: 0.6), weight: FontWeight.w800))),
                Expanded(child: Text(list[k].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: _body(15, weight: FontWeight.w700))),
                Text('${groupDigits(list[k].ms ~/ 60000)} мин', style: _body(13, color: _ink.withValues(alpha: 0.65), weight: FontWeight.w500)),
              ]),
            ),
          ),
      ]),
    );
  }

  Widget _album(BuildContext context, double t) {
    final a = s.topAlbum!;
    final slide = Curves.easeOutCubic.transform(((t - 0.3) / 0.6).clamp(0.0, 1.0));
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 74, 28, 34),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _rise(t, 0.04, _Kicker('Альбом года', color: _pal.accent)),
        const SizedBox(height: 8),
        _reveal(t, 0.1, Text('Эту коробку ты затёр(ла) до дыр', style: _head(28))),
        const Spacer(),
        SizedBox(
          height: 230,
          width: double.infinity,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned(left: 10 + 120 * slide, top: 10, child: _Vinyl(track: a.sample, size: 210)),
            Positioned(
              left: 0,
              top: 0,
              child: _pop(
                t,
                0.12,
                Container(
                  width: 230,
                  height: 230,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 24, offset: Offset(6, 10))],
                  ),
                  child: Stack(children: [
                    CoverImage(track: a.sample, size: 230, radius: 6),
                    // Корешок коробки
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      child: Container(
                        width: 12,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: [Colors.black.withValues(alpha: 0.45), Colors.transparent]),
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ]),
        ),
        const Spacer(),
        _rise(t, 0.45, Text(a.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: _head(28))),
        const SizedBox(height: 6),
        _rise(t, 0.5, Text(a.artist, style: _body(17, color: _ink.withValues(alpha: 0.8)))),
        const SizedBox(height: 14),
        _rise(
            t,
            0.6,
            Row(children: [
              _Chip(text: formatDur(Duration(milliseconds: a.ms)), color: _pal.accent),
              const SizedBox(width: 8),
              _Chip(text: '${a.tracksHeard} ${plural(a.tracksHeard, 'трек', 'трека', 'треков')}', color: _pal.b),
            ])),
      ]),
    );
  }

  Widget _status(BuildContext context, double t) {
    final st = s.status;
    final share = s.topArtists.isEmpty ? 0 : (s.topArtists.first.share * 100).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 80, 28, 40),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _rise(t, 0.04, _Kicker('Sound Status', color: _pal.accent)),
        const SizedBox(height: 8),
        _reveal(t, 0.1, Text('Твои отношения с музыкой в этом году:', style: _head(24))),
        const Spacer(),
        Center(
          child: _pop(
            t,
            0.25,
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 30),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: _pal.accent, width: 2.5),
              ),
              child: Column(children: [
                Icon(Icons.favorite_rounded, color: _pal.accent, size: 46),
                const SizedBox(height: 14),
                Text(st.title, textAlign: TextAlign.center, style: _head(34, color: _pal.accent)),
              ]),
            ),
          ),
        ),
        const Spacer(),
        _rise(t, 0.5, Text(st.text, style: _body(18))),
        const SizedBox(height: 14),
        if (s.topArtists.isNotEmpty)
          _rise(
              t,
              0.6,
              Text('${s.topArtists.first.name} — $share% всего, что ты слушал(а). ${s.uniqueArtists} ${plural(s.uniqueArtists, 'исполнитель', 'исполнителя', 'исполнителей')} за год.',
                  style: _body(14, color: _ink.withValues(alpha: 0.7), weight: FontWeight.w500))),
      ]),
    );
  }

  Widget _age(BuildContext context, double t) {
    final n = ((s.listeningAge ?? 0) * Curves.easeOutCubic.transform(((t - 0.2) / 0.6).clamp(0.0, 1.0))).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 80, 28, 40),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _rise(t, 0.04, _Kicker('Listening Age', color: _pal.accent)),
        const SizedBox(height: 8),
        _reveal(t, 0.1, Text('По музыке тебе', style: _head(30))),
        const Spacer(),
        Center(child: Text('$n', style: _head(190, color: _pal.accent, height: 1).copyWith(fontFeatures: const [ui.FontFeature.tabularFigures()]))),
        Center(child: _rise(t, 0.4, Text(plural(s.listeningAge ?? 0, 'год', 'года', 'лет'), style: _head(36)))),
        const Spacer(),
        _rise(
            t,
            0.6,
            Text('Больше всего твоей музыки вышло в ${s.eraYear} году. Так слушает тот, кому тогда было восемнадцать.',
                style: _body(17))),
      ]),
    );
  }

  Widget _twin(BuildContext context, double t) {
    final app = Services.of(context);
    final tw = s.twin!;
    final me = app.lib.me ?? '';
    final pct = (tw.match * 100).round();
    final link = Curves.easeInOut.transform(((t - 0.25) / 0.4).clamp(0.0, 1.0));
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 74, 28, 30),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _rise(t, 0.04, _Kicker('Audio Twin', color: _pal.accent)),
        const SizedBox(height: 8),
        _reveal(t, 0.1, Text('В компании есть человек с твоим вкусом', style: _head(26))),
        const Spacer(),
        SizedBox(
          height: 150,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            _pop(t, 0.18, _Ring(color: _pal.accent, child: Avatar(email: me, name: app.lib.nameOf(me), size: 96))),
            SizedBox(
              width: 90,
              child: CustomPaint(size: const Size(90, 40), painter: _Wave(link, _pal.accent)),
            ),
            _pop(t, 0.3, _Ring(color: _pal.b, child: Avatar(email: tw.email, name: app.lib.nameOf(tw.email), size: 96))),
          ]),
        ),
        Center(child: _rise(t, 0.45, Text(app.lib.firstNameOf(tw.email), style: _head(30)))),
        Center(child: _rise(t, 0.5, Text('$pct% совпадения', style: _body(18, color: _pal.accent, weight: FontWeight.w800)))),
        const Spacer(),
        if (tw.shared.isNotEmpty)
          _rise(t, 0.6, Text('Вас объединяют: ${tw.shared.join(', ')}', style: _body(15, color: _ink.withValues(alpha: 0.8), weight: FontWeight.w500))),
        if (tw.gift != null) ...[
          const SizedBox(height: 14),
          _rise(
            t,
            0.7,
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.28), borderRadius: BorderRadius.circular(14)),
              child: Row(children: [
                CoverImage(track: tw.gift, size: 52, radius: 8),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Подарок от двойника', style: _body(12, color: _pal.accent)),
                    Text(tw.gift!.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: _body(15, weight: FontWeight.w700)),
                    Text(tw.gift!.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: _body(13, color: _ink.withValues(alpha: 0.7))),
                  ]),
                ),
                _PlayPill(onTap: () => app.player.playTracks([tw.gift!], 0), compact: true),
              ]),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _rank(BuildContext context, double t) {
    final top = s.topArtists.isEmpty ? null : s.topArtists.first.name;
    final first = s.rank == 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 80, 28, 40),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _rise(t, 0.04, _Kicker('Ты и компания', color: _pal.accent)),
        const SizedBox(height: 8),
        _reveal(t, 0.1, Text(first ? 'Никто не слушал больше тебя' : 'По минутам за год ты', style: _head(28))),
        const Spacer(),
        _pop(
          t,
          0.2,
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('#${s.rank}', style: _head(150, color: _pal.accent, height: 1)),
            const SizedBox(width: 10),
            Padding(padding: const EdgeInsets.only(bottom: 22), child: Text('из ${s.people}', style: _head(28))),
          ]),
          ),
        ),
        const Spacer(),
        if (s.topFan && top != null)
          _rise(t, 0.5, Text('А ещё ты — главный фанат $top в компании. Никто не наслушал больше.', style: _body(18)))
        else
          _rise(t, 0.5, Text(first ? 'Главный слушатель компании $kWrappedYear года.' : 'Есть куда расти в $kWrappedYear+1 :)', style: _body(18))),
      ]),
    );
  }

  Widget _summary(BuildContext context, double t) {
    final p = _pal;
    Widget col(String title, List<String> items) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: _body(13, color: _ink.withValues(alpha: 0.7))),
            const SizedBox(height: 6),
            for (var k = 0; k < items.length; k++)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text('${k + 1} ${items[k]}', maxLines: 1, overflow: TextOverflow.ellipsis, style: _body(14, weight: FontWeight.w700)),
              ),
          ]),
        );
    final hero = s.topArtists.isNotEmpty ? s.topArtists.first.top : s.topTracks.first.track;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 62, 24, 22),
      child: _rise(
        t,
        0.02,
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              CoverImage(track: hero, size: 110, radius: 10),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Wrapped', style: _head(26, color: p.accent)),
                  Text('$kWrappedYear', style: _head(40)),
                  if (_name.isNotEmpty) Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis, style: _body(14, color: _ink.withValues(alpha: 0.75))),
                ]),
              ),
            ]),
            const SizedBox(height: 22),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              col('Исполнители', [for (final a in s.topArtists) a.name]),
              const SizedBox(width: 14),
              col('Треки', [for (final x in s.topTracks) x.track.title]),
            ]),
            const Spacer(),
            Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Минут', style: _body(13, color: _ink.withValues(alpha: 0.7))),
                  Text(groupDigits(s.minutes), style: _head(30, color: p.accent)),
                ]),
              ),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Sound Status', style: _body(13, color: _ink.withValues(alpha: 0.7))),
                  Text(s.status.title, style: _body(17, weight: FontWeight.w800)),
                ]),
              ),
            ]),
            const SizedBox(height: 16),
            Row(children: [
              const BrandMark(size: 16),
              const SizedBox(width: 6),
              Text('cavey · wrapped $kWrappedYear', style: _body(12, color: _ink.withValues(alpha: 0.6), weight: FontWeight.w500)),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// Длительность коротко: «5 ч 20 мин», «45 мин»
String formatDur(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes % 60;
  if (h == 0) return '${d.inMinutes} мин';
  if (m == 0) return '$h ч';
  return '$h ч $m мин';
}

// ---------------------------------------------------------------------------
// Анимации появления
// ---------------------------------------------------------------------------

double _local(double t, double delay, [double len = 0.35]) => ((t - delay) / len).clamp(0.0, 1.0);

/// Выезжает снизу и проявляется
Widget _rise(double t, double delay, Widget child) {
  final k = Curves.easeOutCubic.transform(_local(t, delay));
  return Opacity(opacity: k, child: Transform.translate(offset: Offset(0, (1 - k) * 26), child: child));
}

/// Заголовок выезжает из-под маски снизу
Widget _reveal(double t, double delay, Widget child) {
  final k = Curves.easeOutQuart.transform(_local(t, delay, 0.45));
  return ClipRect(child: Transform.translate(offset: Offset(0, (1 - k) * 64), child: child));
}

/// Строка, которая уменьшается, если не влезает по ширине (никогда не переносится)
class _OneLine extends StatelessWidget {
  final Widget child;
  const _OneLine(this.child);

  @override
  Widget build(BuildContext context) => FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: child);
}

/// Маленькая подпись над заголовком: капсом, с разрядкой и чёрточкой
class _Kicker extends StatelessWidget {
  final String text;
  final Color color;
  const _Kicker(this.text, {required this.color});

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 18, height: 2, color: color),
        const SizedBox(width: 8),
        Text(text.toUpperCase(), style: _body(12, color: color, weight: FontWeight.w800).copyWith(letterSpacing: 2.4)),
      ]);
}

/// Выпрыгивает с небольшим перелётом
Widget _pop(double t, double delay, Widget child) {
  final raw = _local(t, delay, 0.4);
  final k = Curves.easeOutBack.transform(raw);
  return Opacity(opacity: raw.clamp(0.0, 1.0), child: Transform.scale(scale: 0.6 + 0.4 * k, child: child));
}

/// Часы для вращающихся пластинок внутри историй
class _WrappedScope extends InheritedWidget {
  final ValueListenable<double> clock;
  const _WrappedScope({required this.clock, required super.child});

  static ValueListenable<double> of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_WrappedScope>()!.clock;

  @override
  bool updateShouldNotify(_WrappedScope old) => old.clock != clock;
}

// ---------------------------------------------------------------------------
// Детали
// ---------------------------------------------------------------------------

class _CoverCard extends StatelessWidget {
  final Track track;
  final double size;
  final Color? glow;
  const _CoverCard({required this.track, required this.size, this.glow});

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          boxShadow: [
            if (glow != null) BoxShadow(color: glow!.withValues(alpha: 0.55), blurRadius: 70, spreadRadius: 6),
            const BoxShadow(color: Colors.black54, blurRadius: 30, offset: Offset(0, 14)),
          ],
        ),
        child: CoverImage(track: track, size: size, radius: 10),
      );
}

/// Пластинка с обложкой в центре; крутится, пока открыта история
class _Vinyl extends StatelessWidget {
  final Track track;
  final double size;
  const _Vinyl({required this.track, required this.size});

  @override
  Widget build(BuildContext context) {
    final clock = _WrappedScope.of(context);
    return ValueListenableBuilder<double>(
      valueListenable: clock,
      builder: (context, v, child) => Transform.rotate(angle: v * 1.4, child: child),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(alignment: Alignment.center, children: [
          CustomPaint(size: Size.square(size), painter: _Grooves()),
          ClipOval(child: CoverImage(track: track, size: size * 0.36, radius: 0)),
          Container(width: 8, height: 8, decoration: const BoxDecoration(color: Color(0xFF0A0A0A), shape: BoxShape.circle)),
        ]),
      ),
    );
  }
}

class _Grooves extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    canvas.drawCircle(c, r, Paint()..color = const Color(0xFF111114));
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7
      ..color = Colors.white.withValues(alpha: 0.07);
    for (var k = r * 0.4; k < r - 3; k += 3.2) {
      canvas.drawCircle(c, k, p);
    }
    // Блик
    canvas.drawArc(Rect.fromCircle(center: c, radius: r * 0.8), -0.9, 0.7, false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = r * 0.3
          ..color = Colors.white.withValues(alpha: 0.06));
  }

  @override
  bool shouldRepaint(_Grooves old) => false;
}

/// Рубашка карточки
class _CardBack extends StatelessWidget {
  const _CardBack();

  @override
  Widget build(BuildContext context) => Container(
        width: 132,
        height: 196,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [_violet, Color(0xFF2A0E6B)]),
          border: Border.all(color: _yellow, width: 2),
          boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 16, offset: Offset(0, 8))],
        ),
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const BrandMark(size: 38),
            const SizedBox(height: 8),
            Text('CAVEY', style: _head(16, color: _yellow)),
          ]),
        ),
      );
}

/// Коллекционная карточка исполнителя: фото, место, минуты и «редкость»
class _ArtistCard extends StatelessWidget {
  final WrappedArtist artist;
  final int rank;
  final WrappedPalette pal;
  final bool big;
  const _ArtistCard({required this.artist, required this.rank, required this.pal, required this.big});

  static const _rarity = ['Легендарная', 'Эпическая', 'Редкая', 'Особая', 'Обычная'];

  @override
  Widget build(BuildContext context) {
    final edge = rank == 1 ? _yellow : (rank == 2 ? const Color(0xFFD9D9E8) : (rank == 3 ? const Color(0xFFE0A26B) : pal.line));
    final w = big ? 142.0 : 132.0, h = big ? 210.0 : 196.0;
    final fallback = Container(
      width: 84,
      height: 84,
      decoration: BoxDecoration(shape: BoxShape.circle, color: friendColor(artist.name)),
      alignment: Alignment.center,
      child: Text(artist.name.isEmpty ? '?' : artist.name.characters.first.toUpperCase(), style: _head(34, color: const Color(0xFF15111F))),
    );
    final card = Container(
      width: w,
      height: h,
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(pal.a, Colors.black, 0.25)!, Color.lerp(pal.bg, Colors.black, 0.2)!],
        ),
        border: Border.all(color: edge, width: rank == 1 ? 3 : 2),
        boxShadow: [
          const BoxShadow(color: Colors.black54, blurRadius: 18, offset: Offset(0, 8)),
          if (rank == 1) BoxShadow(color: _yellow.withValues(alpha: 0.45), blurRadius: 24),
        ],
      ),
      child: Column(children: [
        Row(children: [
          Text('#$rank', style: _head(18, color: edge)),
          const Spacer(),
          Icon(Icons.auto_awesome_rounded, size: 14, color: edge),
        ]),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: edge, width: 1.5)),
          child: ArtistPhoto(name: artist.name, size: 84, fallback: fallback),
        ),
        const Spacer(),
        Text(artist.name, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis, style: _body(13.5, weight: FontWeight.w800, height: 1.15)),
        const SizedBox(height: 4),
        Text('${groupDigits(artist.ms ~/ 60000)} мин', style: _body(11.5, color: _ink.withValues(alpha: 0.75), weight: FontWeight.w500)),
        const SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(color: edge.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(20)),
          child: Text(_rarity[(rank - 1).clamp(0, 4)], style: _body(10, color: edge, weight: FontWeight.w700)),
        ),
      ]),
    );
    // Голографический блик: полоса света медленно проходит по карточке
    final clock = _WrappedScope.of(context);
    return Stack(children: [
      card,
      Positioned.fill(
        child: IgnorePointer(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: ValueListenableBuilder<double>(
              valueListenable: clock,
              builder: (context, v, _) {
                final x = ((v * 0.45 + rank * 0.17) % 1.6) * 2 - 1.3;
                return DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment(x - 0.6, -1),
                      end: Alignment(x + 0.6, 1),
                      colors: [
                        Colors.transparent,
                        const Color(0x22FF7BEA),
                        Colors.white.withValues(alpha: rank == 1 ? 0.28 : 0.16),
                        const Color(0x2266E0FF),
                        Colors.transparent,
                      ],
                      stops: const [0.3, 0.42, 0.5, 0.58, 0.7],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ]);
  }
}

class _Chip extends StatelessWidget {
  final String text;
  final Color color;
  const _Chip({required this.text, required this.color});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(30)),
        child: Text(text, style: _body(13.5, color: const Color(0xFF14101C), weight: FontWeight.w800)),
      );
}

class _PlayPill extends StatelessWidget {
  final VoidCallback onTap;
  final String label;
  final bool compact;
  const _PlayPill({required this.onTap, this.label = 'Включить', this.compact = false});

  @override
  Widget build(BuildContext context) => Material(
        color: _ink,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14, vertical: compact ? 8 : 8),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.play_arrow_rounded, color: Color(0xFF14101C), size: 20),
              if (!compact) ...[
                const SizedBox(width: 4),
                Text(label, style: _body(13.5, color: const Color(0xFF14101C), weight: FontWeight.w800)),
              ],
            ]),
          ),
        ),
      );
}

class _Ring extends StatelessWidget {
  final Color color;
  final Widget child;
  const _Ring({required this.color, required this.child});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: color, width: 3),
          boxShadow: [BoxShadow(color: color.withValues(alpha: 0.5), blurRadius: 22)],
        ),
        child: child,
      );
}

/// Волна между двумя аватарками двойников
class _Wave extends CustomPainter {
  final double k;
  final Color color;
  _Wave(this.k, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = color;
    final path = Path()..moveTo(0, size.height / 2);
    final end = size.width * k;
    for (var x = 0.0; x <= end; x += 2) {
      path.lineTo(x, size.height / 2 + sin(x / size.width * pi * 4) * size.height * 0.3);
    }
    canvas.drawPath(path, p);
  }

  @override
  bool shouldRepaint(_Wave old) => old.k != k || old.color != color;
}

/// Нижний край чека — зубчиками
class _ZigZag extends CustomClipper<Path> {
  @override
  Path getClip(Size size) {
    const tooth = 9.0;
    final path = Path()..lineTo(size.width, 0)..lineTo(size.width, size.height - tooth);
    var x = size.width;
    var up = false;
    while (x > 0) {
      x -= tooth;
      path.lineTo(max(0.0, x), up ? size.height - tooth : size.height);
      up = !up;
    }
    path.lineTo(0, 0);
    path.close();
    return path;
  }

  @override
  bool shouldReclip(_ZigZag old) => false;
}

/// Штрихкод из числа: у каждого свой
class _Barcode extends CustomPainter {
  final int seed;
  final Color color;
  _Barcode(this.seed, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final r = Random(seed);
    final p = Paint()..color = color;
    var x = 0.0;
    while (x < size.width) {
      final w = 1.0 + r.nextInt(3);
      if (r.nextBool()) canvas.drawRect(Rect.fromLTWH(x, 0, w, size.height), p);
      x += w + 1;
    }
  }

  @override
  bool shouldRepaint(_Barcode old) => old.seed != seed;
}

class _SideButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool small;
  const _SideButton({required this.icon, required this.tooltip, required this.onTap, this.small = false});

  @override
  Widget build(BuildContext context) {
    final d = small ? 40.0 : 54.0;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white.withValues(alpha: onTap == null ? 0.04 : 0.1),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: d,
            height: d,
            child: Icon(icon, color: onTap == null ? Colors.white24 : _ink, size: small ? 22 : 32),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Страница-афиша (пункт в боковой панели)
// ---------------------------------------------------------------------------

/// Афиша «Твой Wrapped готов» внутри окна: живой фон и кнопка «Смотреть»
class WrappedLauncherPage extends StatefulWidget {
  const WrappedLauncherPage({super.key});

  @override
  State<WrappedLauncherPage> createState() => _WrappedLauncherPageState();
}

class _WrappedLauncherPageState extends State<WrappedLauncherPage> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<double> _clock = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((e) => _clock.value = e.inMicroseconds / 1e6)..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    final stats = wrappedFor(app);
    return Padding(
      padding: const EdgeInsets.fromLTRB(36, 18, 36, 28),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(26),
        child: Stack(children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _TopoPainter(
                clock: _clock,
                palette: () => _palettes[0],
                pulse: BeatTracker.of(app.player).now,
                seed: 0.4,
                repaint: _clock,
              ),
            ),
          ),
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.all(40),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const BrandMark(size: 26),
                  const SizedBox(width: 10),
                  Text('Cavey', style: _body(18)),
                ]),
                const Spacer(),
                Text('Твой', style: _head(54)),
                _OneLine(Text('Wrapped $kWrappedYear', maxLines: 1, softWrap: false, style: _head(54, color: _yellow))),
                Text('готов', style: _head(54)),
                const SizedBox(height: 18),
                Text(
                    stats.enough
                        ? '${groupDigits(stats.minutes)} ${plural(stats.minutes, 'минута', 'минуты', 'минут')} музыки, ${stats.uniqueArtists} '
                            '${plural(stats.uniqueArtists, 'исполнитель', 'исполнителя', 'исполнителей')} и один Sound Status.'
                        : 'Музыки за год пока маловато, но заглянуть можно.',
                    style: _body(17, color: _ink.withValues(alpha: 0.85))),
                const SizedBox(height: 26),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: _yellow,
                    foregroundColor: const Color(0xFF1A1400),
                    padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 18),
                    textStyle: _body(16, weight: FontWeight.w800),
                  ),
                  onPressed: () => openWrapped(context),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Смотреть'),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}


// ---------------------------------------------------------------------------
// Подсветка пункта в боковой панели
// ---------------------------------------------------------------------------

/// Переливается и мягко светится, чтобы пункт «Wrapped» бросался в глаза.
/// [t] — свёрнутость боковой панели (0 — полная, 1 — узкая), как у остальных пунктов
class WrappedNavGlow extends StatefulWidget {
  final double t;
  final Widget child;
  const WrappedNavGlow({super.key, required this.t, required this.child});

  @override
  State<WrappedNavGlow> createState() => _WrappedNavGlowState();
}

class _WrappedNavGlowState extends State<WrappedNavGlow> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 5))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = 220 - (220 - 52) * widget.t;
    return Stack(children: [
      Positioned(
        left: 10,
        top: 1,
        bottom: 1,
        width: width,
        child: IgnorePointer(
          child: RepaintBoundary(
            child: CustomPaint(painter: _NavGlowPainter(_c)),
          ),
        ),
      ),
      widget.child,
    ]);
  }
}

class _NavGlowPainter extends CustomPainter {
  final Animation<double> a;
  _NavGlowPainter(this.a) : super(repaint: a);

  @override
  void paint(Canvas canvas, Size size) {
    final v = a.value;
    final rect = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(12));
    final pulse = 0.5 + 0.5 * sin(v * pi * 4);
    // Свечение
    canvas.drawRRect(
      rr,
      Paint()
        ..color = _violet.withValues(alpha: 0.18 + 0.2 * pulse)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
    );
    // Переливающаяся заливка
    canvas.drawRRect(
      rr,
      Paint()
        ..shader = LinearGradient(
          colors: [
            _violet.withValues(alpha: 0.32),
            const Color(0xFFFF4FA3).withValues(alpha: 0.22),
            _yellow.withValues(alpha: 0.22),
            _violet.withValues(alpha: 0.32),
          ],
          transform: GradientRotation(v * 2 * pi),
        ).createShader(rect),
    );
    // Бегущая рамка
    canvas.drawRRect(
      rr.deflate(0.75),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..shader = SweepGradient(
          colors: const [_violet, Color(0xFFFF4FA3), _yellow, Color(0xFF66E0FF), _violet],
          transform: GradientRotation(v * 2 * pi),
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_NavGlowPainter old) => false;
}
