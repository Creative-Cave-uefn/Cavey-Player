import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../app.dart';
import '../core/beat_map.dart';
import '../core/player.dart';
import '../core/render_performance.dart';
import '../core/store.dart';
import '../core/visibility.dart';
import 'aura.dart';
import 'capped_ticker.dart';
import 'fields/engine.dart';
import 'fields/fields_painter.dart';
import 'fields/palette.dart';
import 'prism.dart';
import 'theme.dart';

/// Откуда фон берёт картинку. Профиль (исполнитель, человек) важнее трека:
/// пока он открыт, фон красит его фото; в остальных местах — обложка текущего трека
class AmbientSource {
  final String key;

  /// Картинка-источник: байты (обложка, баннер на Диске) или адрес в интернете (фото исполнителя)
  final Future<Uint8List?> Function()? bytes;
  final Future<String?> Function()? url;

  /// Картинки нет — мягкое свечение этим цветом (например, цвет друга)
  final Color? color;

  /// Если [bytes]/[url] ничего не дали — запасной источник
  final AmbientSource? fallback;

  const AmbientSource(this.key, {this.bytes, this.url, this.color, this.fallback});
}

/// Источник фона, который сейчас задаёт открытая страница (профиль). null — фон от трека
class AmbientScope {
  static final ValueNotifier<AmbientSource?> override = ValueNotifier(null);
  static Object? _owner;

  static void claim(Object owner, AmbientSource? source) {
    _owner = owner;
    if (override.value?.key != source?.key) override.value = source;
  }

  static void release(Object owner) {
    if (!identical(_owner, owner)) return; // фон уже забрала следующая страница
    _owner = null;
    override.value = null;
  }

  /// Фон закрыт чем-то непрозрачным (Cavey Wrapped): кадры не рисуются
  static final ValueNotifier<bool> suspended = ValueNotifier(false);

  /// Ярче и сочнее, меньше затемнения — для кинотеатра
  static final ValueNotifier<bool> vivid = ValueNotifier(false);

  /// И4: как живёт фон: 'live' — живой, 'calm' — спокойный (медленнее, реже кадры), 'still' — неподвижный
  static final ValueNotifier<String> mode = ValueNotifier('live');

  static String modeOf(Settings s) {
    final m = s.viewOf('ambient.mode', 'live');
    return m == 'calm' || m == 'still' ? m : 'live';
  }

  /// Каким фон рисуется: 'fields' — «Живой свет» (оптические цветовые поля, см. fields/), 'aura' — переливы
  /// (шейдер, цвета из обложки), 'cover' — размытая обложка, 'prism' — тема «Призма» (см. prism.dart)
  static final ValueNotifier<String> style = ValueNotifier('fields');

  static String styleOf(Settings s) {
    final v = s.viewOf('ambient.style', 'fields');
    // Визуализатор «Рельеф» убран — его место занял «Живой свет»
    return v == 'cover' || v == 'prism' || v == 'aura' ? v : 'fields';
  }

  /// Качество «Живого света»: high, balanced, low, still, off (см. FieldQuality)
  static final ValueNotifier<String> quality = ValueNotifier('balanced');

  /// Палитра и форма «Призмы» задаются независимо.
  static final ValueNotifier<String> prism = ValueNotifier('cobalt');
  static final ValueNotifier<PrismForm> prismForm = ValueNotifier(PrismForm.lenses);

  /// Настройка фона: (яркость, контраст), 1 — как есть. Меняется в настройках и сразу видна
  static final ValueNotifier<(double, double)> look = ValueNotifier((1.0, 1.0));

  // Keep the existing persisted key so upgrades retain the user's grain level.
  static final ValueNotifier<double> grain = ValueNotifier(1.0);

  static (double, double) lookOf(Settings s) =>
      (s.viewNum('ambient.bright', 1).clamp(0.4, 1.8).toDouble(), s.viewNum('ambient.contrast', 1).clamp(0.5, 1.8).toDouble());

  static void syncFieldsLook(Settings s) {
    double value(String key, double max) {
      final v = s.viewNum(key, 1);
      return v.isFinite ? v.clamp(0.0, max).toDouble() : 1.0;
    }
    grain.value = value('fields.grain', 2.0);
    final engine = FieldsEngine.instance;
    engine.appearance.value = (
      lookOf(s).$1, grain.value, value('fields.optics', 2.0), value('fields.glassGrain', 2.0),
    );
    engine.musicReaction.value = s.viewNum('fields.musicReaction', 0).clamp(0.0, 2.0).toDouble();
    engine.glassOptics.value = (
      value('fields.frost', 2.0), value('fields.refraction', 2.0), value('fields.transmission', 1.25),
    );
  }

  /// Яркость умножает цвет, контраст растягивает его от середины
  static ColorFilter filter(double bright, double contrast) {
    final k = bright * contrast;
    final o = 128 * (1 - contrast);
    return ColorFilter.matrix([k, 0, 0, 0, o, 0, k, 0, 0, o, 0, 0, k, 0, o, 0, 0, 0, 1, 0]);
  }

  /// Цветное свечение, которое просит страница (шапка «Любимого», профиль без баннера).
  /// Рисуется на всём окне, а не внутри страницы — поэтому без обрезанных краёв
  static final ValueNotifier<Color?> glow = ValueNotifier(null);
  static Object? _glowOwner;

  static void claimGlow(Object owner, Color? color) {
    _glowOwner = owner;
    glow.value = color;
  }

  static void releaseGlow(Object owner) {
    if (!identical(_glowOwner, owner)) return;
    _glowOwner = null;
    glow.value = null;
  }
}

/// Цвета верхней кромки баннера профиля: по ним верхняя полоса окна (с кнопками) подкрашивается и размывается,
/// чтобы баннер не обрывался под ней. Пока страница не просит — полоса обычная
class StripTint {
  /// Цвета слева направо; null — подкраски нет
  static final ValueNotifier<List<Color>?> colors = ValueNotifier(null);

  /// 0…1: насколько баннер ещё виден (уезжает при прокрутке — подкраска гаснет вместе с ним)
  static final ValueNotifier<double> fade = ValueNotifier(1);

  /// Где баннер стоит по горизонтали (левый и правый край в координатах окна): цвета полосы ложатся ровно над ним,
  /// а левее и правее продолжаются его крайние цвета
  static final ValueNotifier<(double, double)?> span = ValueNotifier(null);

  /// Общий тон баннера (среднее по всей видимой картинке, затемнённое так же): им полоса закрашена там, где баннера нет
  /// (над боковой панелью и по краям), и в него же растворяются края баннера — как растворяется фон окна
  static final ValueNotifier<Color?> base = ValueNotifier(null);
  static Object? _owner;

  static void claim(Object owner, List<Color>? list, {Color? tone}) {
    _owner = owner;
    base.value = tone;
    colors.value = list;
  }

  static void release(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    colors.value = null;
    base.value = null;
    span.value = null;
    fade.value = 1;
  }

  /// Цвета верхней кромки картинки так, как её видно на странице: [count] полосок слева направо.
  /// [boxAspect] — ширина к высоте рамки баннера (картинка в неё вписана «с обрезкой», как BoxFit.cover).
  /// Затемнены так же, как сам баннер на странице (там поверх чёрный слой 40 %)
  static Future<List<Color>?> sample(Uint8List bytes,
      {int count = 48, double dim = 0.6, double? boxAspect, void Function(Color tone)? onTone}) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 192);
      final frame = await codec.getNextFrame();
      codec.dispose();
      final img = frame.image;
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final w = img.width;
      final h = img.height;
      img.dispose();
      if (data == null || w == 0 || h == 0) return null;
      // Видимая часть картинки внутри рамки
      var x0v = 0.0, x1v = w.toDouble(), y0v = 0.0;
      final a = boxAspect;
      if (a != null && a > 0) {
        final imgAspect = w / h;
        if (imgAspect > a) {
          final visW = h * a;
          x0v = (w - visW) / 2;
          x1v = x0v + visW;
        } else {
          y0v = (h - w / a) / 2;
        }
      }
      final top = y0v.floor().clamp(0, h - 1);
      final rows = math.max(1, math.min(4, h - top));
      // Общий тон: среднее по всей видимой части картинки
      if (onTone != null) {
        var r = 0, g = 0, b = 0, n = 0;
        final xa = x0v.floor().clamp(0, w - 1), xb = x1v.ceil().clamp(xa + 1, w);
        for (var y = top; y < h; y++) {
          for (var x = xa; x < xb; x++) {
            final o = (y * w + x) * 4;
            r += data.getUint8(o);
            g += data.getUint8(o + 1);
            b += data.getUint8(o + 2);
            n++;
          }
        }
        if (n > 0) onTone(Color.fromARGB(255, (r / n * dim).round(), (g / n * dim).round(), (b / n * dim).round()));
      }
      final out = <Color>[];
      for (var i = 0; i < count; i++) {
        var r = 0, g = 0, b = 0, n = 0;
        final xa = (x0v + i * (x1v - x0v) / count).floor();
        final xb = math.max(xa + 1, (x0v + (i + 1) * (x1v - x0v) / count).floor());
        for (var y = top; y < top + rows; y++) {
          for (var x = xa; x < xb && x < w; x++) {
            final o = (y * w + x) * 4;
            r += data.getUint8(o);
            g += data.getUint8(o + 1);
            b += data.getUint8(o + 2);
            n++;
          }
        }
        if (n == 0) return null;
        out.add(Color.fromARGB(255, (r / n * dim).round(), (g / n * dim).round(), (b / n * dim).round()));
      }
      return out;
    } catch (_) {
      return null;
    }
  }
}

/// Ставится на страницу: пока она открыта, по всему окну мягко светится [color]. Сам ничего не рисует
class AmbientGlow extends StatefulWidget {
  final Color? color;
  const AmbientGlow({super.key, required this.color});

  @override
  State<AmbientGlow> createState() => _AmbientGlowState();
}

class _AmbientGlowState extends State<AmbientGlow> {
  void _claim() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) AmbientScope.claimGlow(this, widget.color);
      });

  @override
  void initState() {
    super.initState();
    _claim();
  }

  @override
  void didUpdateWidget(covariant AmbientGlow old) {
    super.didUpdateWidget(old);
    if (old.color != widget.color) _claim();
  }

  @override
  void dispose() {
    final me = this;
    WidgetsBinding.instance.addPostFrameCallback((_) => AmbientScope.releaseGlow(me));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Оборачивает страницу профиля: пока она на экране, фон окна красит её [source]
class AmbientOverride extends StatefulWidget {
  final AmbientSource? source;
  final Widget child;
  const AmbientOverride({super.key, required this.source, required this.child});

  @override
  State<AmbientOverride> createState() => _AmbientOverrideState();
}

class _AmbientOverrideState extends State<AmbientOverride> {
  // Менять фон прямо во время построения нельзя — делаем это сразу после кадра
  void _claim() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) AmbientScope.claim(this, widget.source);
      });

  @override
  void initState() {
    super.initState();
    _claim();
  }

  @override
  void didUpdateWidget(covariant AmbientOverride old) {
    super.didUpdateWidget(old);
    if (old.source?.key != widget.source?.key) _claim();
  }

  @override
  void dispose() {
    final me = this;
    WidgetsBinding.instance.addPostFrameCallback((_) => AmbientScope.release(me));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Фон всего окна: размытая картинка (обложка трека или фото профиля), плавно сменяется.
/// Картинка размывается один раз в маленькую (160×160) и дальше просто растягивается:
/// на каждом кадре ничего не размываем, поэтому прокрутка и анимации не тормозят.
class AmbientBackground extends StatefulWidget {
  const AmbientBackground({super.key});

  @override
  State<AmbientBackground> createState() => _AmbientBackgroundState();
}

class _AmbientBackgroundState extends State<AmbientBackground> with CappedTickerProviderStateMixin, WidgetsBindingObserver {
  // ---------- цвета обложки ----------
  /// Цвета зон обложки — считаются по исходной картинке до размытия (после размытия они сливаются в серое)
  static final Expando<MeshColors> _meshOf = Expando();
  static final Expando<PrismPalette> _prismOf = Expando();
  MeshColors _auraFrom = MeshColors.fallback;
  MeshColors _auraTo = MeshColors.fallback;
  late final AnimationController _auraMix = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200), value: 1);
  int _auraSeq = 0;

  MeshColors _auraNow() => MeshColors.lerp(_auraFrom, _auraTo, Curves.easeInOut.transform(_auraMix.value));

  // Select the dominant hue once per cover, not once per intermediate mesh.
  // Choosing it in paint() can jump between hues halfway through a crossfade.
  PrismPalette _prismFrom = PrismPalette.cobalt;
  PrismPalette _prismTo = PrismPalette.cobalt;
  PrismPalette _prismNow() => PrismPalette.lerp(
      _prismFrom, _prismTo, Curves.easeInOut.transform(_auraMix.value));

  /// Анализ обложек для «Живого света»: считается один раз на картинку, по исходнику до размытия
  final Map<String, ArtworkInfo> _artCache = {};
  ArtworkInfo? _currentArt;
  (String, String, ArtworkInfo?, FieldProfile)? _fed;

  void _trimArtCache([int limit = 96]) {
    while (_artCache.length > limit) { _artCache.remove(_artCache.keys.first); }
  }

  /// Трек и обложка → палитра и ДНК «Живого света». Профиль (страница исполнителя) задаёт свой ключ
  void _feedFields() {
    if (!_isFields) return;
    final over = AmbientScope.override.value;
    final t = _player?.current;
    final album = over != null ? 'page:${over.key}' : t == null ? '' :
        t.album.isNotEmpty ? '${t.albumArtist.isNotEmpty ? t.albumArtist : t.artist}|${t.album}' : 'single:${t.id}';
    final track = over?.key ?? t?.id ?? '';
    final next = (album, track, _currentArt, _fields.profile);
    if (_fed == next) return;
    _fed = next;
    _fields.setTrack(albumKey: album, trackKey: track, art: _currentArt);
    _kickStill();
  }

  /// Картинка фона сменилась: новые цвета переливов, переход плавный
  Future<void> _retint() async {
    if (_isFields) { _feedFields(); return; } // No parallel mesh crossfade while rendering Living Fields.
    if (AmbientScope.style.value == 'cover') return; // Cover never paints the mesh palette.
    final seq = ++_auraSeq;
    final sourceSeq = _seq;
    final img = _image;
    final color = _color;
    MeshColors target;
    if (img != null) {
      target = _meshOf[img] ?? await meshColorsOf(img);
      _meshOf[img] = target;
    } else if (color != null) {
      target = MeshColors.fromSeed(color);
    } else {
      target = MeshColors.fallback;
    }
    if (!mounted || _windowHidden || _isFields || seq != _auraSeq || sourceSeq != _seq) return;
    final prism = img != null
        ? _prismOf[img] ?? PrismPalette.fromMesh(target)
        : color != null ? PrismPalette.fromMesh(target) : PrismPalette.cobalt;
    if (target.same(_auraTo) && prism.same(_prismTo)) {
      if (_auraMix.value < 1 && !_auraMix.isAnimating) _auraMix.forward();
      return;
    }
    _auraFrom = _auraNow();
    _prismFrom = _prismNow();
    _auraTo = target;
    _prismTo = prism;
    _auraMix.forward(from: 0);
  }

  final Map<String, ui.Image> _cache = {};
  bool? _sourceFieldsOnly;

  void _releaseImage(ui.Image image) {
    final blob = _blob[image];
    _blob[image] = null;
    blob?.dispose();
    image.dispose();
  }

  void _trimBackgroundCache([int limit = 12]) {
    while (_cache.length > limit) {
      final keys = _cache.keys.where((k) => !identical(_cache[k], _image));
      if (keys.isEmpty) break;
      _releaseImage(_cache.remove(keys.first)!);
    }
  }

  /// Мягкое «пятно» той же картинки с прозрачными краями — для плавающих слоёв
  static final Expando<ui.Image> _blob = Expando();

  // ---------- движение ----------
  /// Время фона в секундах: идёт быстрее на быстрых треках, медленнее на медленных и на паузе, но всегда идёт
  final ValueNotifier<double> _clock = ValueNotifier(0);
  Ticker? _ticker;
  Duration _lastTick = Duration.zero;
  double _speed = 0.8;
  double? _bpm;
  String? _bpmFor;
  PlayerController? _player;

  bool get _windowHidden => _hidden || windowAway.value;
  bool _hidden = false; // окно свёрнуто или спрятано в трей
  bool _reduceMotion = false;

  /// И2: фон не рисует кадры, если окно скрыто, фон неподвижный или музыка на паузе и фон уже замедлился
  void _updateTicker({bool settled = false}) {
    final t = _ticker;
    if (t == null) return;
    final still = !_isFields && AmbientScope.mode.value == 'still';
    final paused = !(_player?.playing ?? true) && (settled || _settled);
    final mute = _hidden || _reduceMotion || still || paused || AmbientScope.suspended.value || windowAway.value || (_isFields && (_fields.quality == FieldQuality.still || _fields.quality == FieldQuality.off));
    if (!mute) _settled = false;
    if (t.muted != mute) {
      t.muted = mute;
      if (!mute) _lastTick = Duration.zero;
    }
  }

  bool _settled = false;

  /// «Живой свет»: один движок на приложение — его кадр рисует фон и сэмплирует стекло
  final FieldsEngine _fields = FieldsEngine.instance;

  bool get _isFields => AmbientScope.style.value == 'fields';

  bool get _economy => desktopRenderMode.value == DesktopRenderMode.economy;
  bool get _economyOff => _economy && _isFields &&
      AmbientScope.quality.value == 'off';
  int get _ambientFps {
    final fps = _isFields ? _fields.quality.fps : 30;
    return _economy ? math.min(fps, InteractionRenderBudget.idleFps) : fps;
  }

  /// «Живой свет»: собственная частота, независимая от анимации интерфейса.
  void _styleChanged() {
    _fields.quality = effectiveFieldQuality(
        FieldQuality.parse(AmbientScope.quality.value), economy: _economy);
    final t = _ticker;
    if (t is CappedTicker) {
      t.interval = Duration(microseconds: (1000000 / _ambientFps).round());
    }
    _updateTicker();
    if (_economyOff) {
      // Cancel pending background-only artwork work. The bar still uses its
      // own independent cover cache. Re-enable starts from the current track.
      _seq++;
      _key = null;
      _sourceFieldsOnly = null;
      _retryTimer?.cancel();
      _retryTimer = null;
    } else if (_sourceFieldsOnly != _isFields) {
      unawaited(_sync());
    }
    if (_isFields || AmbientScope.style.value == 'cover') {
      _auraSeq++;
      _auraMix.stop();
    } else {
      unawaited(_retint());
    }
    if (_isFields && _fields.quality != FieldQuality.off) {
      FieldsEngine.ensureLoaded();
      _kickStill();
    } else {
      _still?.cancel();
      // Other background or effects disabled: release the shared scene immediately.
      _fields.releaseVisualResources();
    }
  }

  /// Тикер стоит (пауза, неподвижный фон, «меньше движения»), а трек или экран сменились: досчитываем переход
  /// короткой серией кадров, пока он не уляжется — фон не застывает на прошлой обложке
  Timer? _still;
  int _stillAge = 0;
  int _stillQuiet = 0;

  void _visualVisibilityChanged() {
    _updateTicker();
    if (_windowHidden || AmbientScope.suspended.value) {
      _still?.cancel();
      _trimBackgroundCache(3);
      _trimArtCache(24);
      if (_windowHidden) {
        // In-flight visual loads may finish, but cannot publish stale results.
        _seq++;
        _auraSeq++;
        _key = null;
        _sourceFieldsOnly = null;
        _retryTimer?.cancel();
        _retryTimer = null;
        _fields.releaseVisualResources();
      }
    } else {
      unawaited(_sync());
      _kickStill();
    }
  }

  void _kickStill() {
    if (!_isFields || _fields.quality == FieldQuality.off || !mounted || _hidden || windowAway.value || AmbientScope.suspended.value) return;
    final t = _ticker;
    if (t is CappedTicker && !t.muted && _fields.frame.value != null) return;
    // Keep an active timer alive when dragging a slider; continuous input must not starve rendering.
    _stillQuiet = 0;
    if (_still?.isActive ?? false) return;
    _stillAge = 0;
    final interval = Duration(milliseconds: _economy ? 100 : 80);
    _still = Timer.periodic(interval, (timer) {
      if (!mounted || !_isFields || _hidden || windowAway.value || AmbientScope.suspended.value) return timer.cancel();
      _fieldsFrame(interval.inMilliseconds / 1000);
      final tk = _ticker;
      final running = tk is CappedTicker && !tk.muted;
      _stillAge++;
      _stillQuiet++;
      if (running || (_stillQuiet > 8 && !_fields.settling) || _stillAge > 90) timer.cancel();
    });
  }

  void _reportFieldTimings(List<ui.FrameTiming> timings) {
    if (!_isFields || _hidden || windowAway.value || AmbientScope.suspended.value) return;
    if (_ticker?.muted ?? true) return;
    for (final timing in timings) {
      _fields.reportRasterMicros(timing.rasterDuration.inMicroseconds);
    }
  }

  void _fieldsFrame(double dt) {
    final p = _player;
    final box = context.findRenderObject();
    if (p == null || box is! RenderBox || !box.hasSize) return;
    _fields.reducedMotion = _reduceMotion;
    if (_fields.quality == FieldQuality.off) {
      if (_fields.frame.value != null) {
        final old = _fields.frame.value;
        _fields.frame.value = null;
        old?.image.dispose();
      }
      return;
    }
    final react = p.playing && !_fields.reducedMotion && _fields.quality != FieldQuality.still && _fields.musicReaction.value > 0;
    _fields.step(dt, speed: _speed, playing: p.playing, bands: react ? BeatTracker.of(p).bands() : null);
    _fields.render(box.size, dpr: MediaQuery.devicePixelRatioOf(context));
  }

  void _onTick(Duration elapsed) {
    final dt = (elapsed - _lastTick).inMicroseconds / 1e6;
    // И2: 20 кадров в секунду (в спокойном режиме — 12): движение медленное, разницы почти не видно
    final calm = AmbientScope.mode.value == 'calm' || (_isFields && AmbientScope.mode.value == 'still');
    // «Живой свет» — своя частота по настройке качества
    final fields = _isFields;
    final fps = _ambientFps;
    // Тикер сам ограничен; порог чуть ниже, чтобы дрожание таймера не съедало каждый второй кадр
    if (dt < 1 / (fps + 3)) return;
    _lastTick = elapsed;
    final p = _player;
    if (p == null) return;
    final bpm = _bpm;
    final tempo = bpm == null ? 1.0 : (bpm / 105).clamp(0.55, 2.2).toDouble();
    // На паузе фон замедляется почти до нуля и замирает (раньше замедлялся только до 0,4 и не замирал никогда)
    final target = (p.playing ? tempo : 0.12) * (calm ? 0.5 : 1.0);
    _speed += (target - _speed) * math.min(1.0, dt * 0.8); // скорость меняется плавно
    _clock.value += math.min(dt, 0.1) * _speed;
    if (fields) _fieldsFrame(math.min(dt, 0.1));
    // На паузе после плавного замедления фон замирает совсем
    if (!p.playing && (_speed - target).abs() < 0.03 && (_speed < 0.2)) {
      _settled = true;
      _updateTicker(settled: true);
    }
  }

  void _trackTempo() {
    final app = Services.of(context);
    final t = app.player.current;
    if (t == null || t.id == _bpmFor) return;
    _bpmFor = t.id;
    _bpm = null;
    final id = t.id;
    app.web.bpm(t.artists.first, t.title).then((b) {
      if (mounted && _bpmFor == id) _bpm = b;
    });
  }

  String? _key;
  ui.Image? _image;
  Color? _color;
  final Map<String, DateTime> _retried = {};
  Timer? _tick;
  int _seq = 0;
  VoidCallback? _unlisten;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // В Windows выключены анимации — фон стоит на месте
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduce != _reduceMotion) {
      _reduceMotion = reduce;
      _updateTicker();
    }
    if (_unlisten != null) return;
    final player = _player = Services.of(context).player;
    AmbientScope.look.value = AmbientScope.lookOf(Services.of(context).settings);
    AmbientScope.syncFieldsLook(Services.of(context).settings);
    _fields.appearance.addListener(_kickStill);
    _fields.musicReaction.addListener(_kickStill);
    _fields.lab.addListener(_kickStill);
    SchedulerBinding.instance.addTimingsCallback(_reportFieldTimings);
    AmbientScope.mode.value = AmbientScope.modeOf(Services.of(context).settings);
    AmbientScope.style.value = AmbientScope.styleOf(Services.of(context).settings);
    AmbientScope.prism.value = PrismPalette.idOf(Services.of(context).settings);
    AmbientScope.prismForm.value = PrismForm.of(Services.of(context).settings);
    AmbientScope.quality.value = Services.of(context).settings.viewOf('ambient.quality', 'balanced');
    AmbientScope.style.addListener(_styleChanged);
    AmbientScope.quality.addListener(_styleChanged);
    desktopRenderMode.addListener(_styleChanged);
    AmbientScope.mode.addListener(_visualVisibilityChanged);
    AmbientScope.suspended.addListener(_visualVisibilityChanged);
    windowAway.addListener(_visualVisibilityChanged);
    final covers = Services.of(context).covers;
    String? lastTrack;
    bool? lastPlaying;
    String? lastOverride;
    void changed() {
      final track = player.current?.id;
      final playing = player.playing;
      final override = AmbientScope.override.value?.key;
      if (track == lastTrack && playing == lastPlaying && override == lastOverride) return;
      lastTrack = track;
      lastPlaying = playing;
      lastOverride = override;
      _sync();
      _trackTempo();
      _updateTicker();
      _kickStill();
    }

    // Обложка догрузилась позже, чем трек включился: фон без картинки пробует ещё раз
    void coversReady() {
      final k = _key;
      if (k == null) return;
      // Вместо нужной картинки (баннер профиля) сейчас запасной цвет: баннер мог догрузиться — смотрим сразу
      final showingFallback = _attemptsFor == k;
      if (!showingFallback && (_image != null || _currentArt != null || _color != null)) return;
      // Сигналы от обложек частые (прокрутка списков) — повторяем не чаще раза в 8 секунд (для запасного цвета — в 1,5)
      final last = _retried[k];
      final gap = showingFallback ? const Duration(milliseconds: 1500) : const Duration(seconds: 8);
      if (last != null && DateTime.now().difference(last) < gap) return;
      _retried[k] = DateTime.now();
      while (_retried.length > 128) { _retried.remove(_retried.keys.first); }
      _key = null;
      _sync();
    }

    player.addListener(changed);
    covers.addListener(coversReady);
    // Подстраховка: раз в 2 секунды сверяемся с текущим треком. Если ничего не поменялось — сразу выходим
    _tick = Timer.periodic(const Duration(seconds: 2), (_) => _sync());
    AmbientScope.override.addListener(changed);
    _unlisten = () {
      _tick?.cancel();
      player.removeListener(changed);
      covers.removeListener(coversReady);
      AmbientScope.override.removeListener(changed);
    };
    _sync();
    _trackTempo();
    // Фон: кадры не чаще 15 раз в секунду, и между ними приложение спит
    _ticker = CappedTicker(_onTick, interval: const Duration(milliseconds: 33))..start();
    _styleChanged();
    WidgetsBinding.instance.addObserver(this);
  }

  /// Г8: окно свёрнуто или спрятано в трей — фон не рисует кадры
  @override
  void didHaveMemoryPressure() {
    _trimBackgroundCache(1);
    _trimArtCache(8);
    if (_windowHidden) _fields.releaseVisualResources();
    if (mounted) Services.of(context).covers.trimMemory(aggressive: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _hidden = state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    _visualVisibilityChanged();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _retryTimer?.cancel();
    _fields.appearance.removeListener(_kickStill);
    _fields.musicReaction.removeListener(_kickStill);
    _fields.lab.removeListener(_kickStill);
    SchedulerBinding.instance.removeTimingsCallback(_reportFieldTimings);
    AmbientScope.mode.removeListener(_visualVisibilityChanged);
    AmbientScope.style.removeListener(_styleChanged);
    AmbientScope.quality.removeListener(_styleChanged);
    desktopRenderMode.removeListener(_styleChanged);
    _still?.cancel();
    AmbientScope.suspended.removeListener(_visualVisibilityChanged);
    windowAway.removeListener(_visualVisibilityChanged);
    _unlisten?.call();
    _ticker?.dispose();
    _auraMix.dispose();
    _clock.dispose();
    for (final image in _cache.values) { _releaseImage(image); }
    _cache.clear();
    _artCache.clear();
    _currentArt = null;
    _image = null;
    _fields.releaseVisualResources();
    super.dispose();
  }

  AmbientSource? _trackSource() {
    final app = Services.of(context);
    final t = app.player.current;
    if (t == null) return null;
    // Маленькая копия (160 px) — та же, что в списке и в плеере: она уже в памяти, фон меняется сразу.
    // Раньше бралась полная обложка: её качали с Диска заново, и при быстрой смене треков фон не успевал
    final covers = app.covers;
    return AmbientSource(covers.keyOf(t), bytes: () async => covers.peek(t, px: 160) ?? await covers.forTrack(t, px: 160));
  }

  Future<void> _sync() async {
    if (!mounted || _windowHidden || _economyOff) return;
    final changed = await _syncSource();
    if (!mounted || _windowHidden || _economyOff) return;
    if (_isFields) {
      _feedFields(); // No-op when track, palette and profile are unchanged.
    } else if (changed) {
      unawaited(_retint());
    }
  }

  Future<bool> _syncSource() async {
    final src = AmbientScope.override.value ?? _trackSource();
    final fieldsOnly = _isFields;
    if (src?.key == _key && fieldsOnly == _sourceFieldsOnly) return false;
    _sourceFieldsOnly = fieldsOnly;
    _key = src?.key;
    final seq = ++_seq;
    final primary = src;
    var s = src;
    while (s != null) {
      final cacheKey = s.key;
      if (fieldsOnly) {
        final cachedArt = _artCache.remove(cacheKey);
        if (cachedArt != null) {
          _artCache[cacheKey] = cachedArt;
          setState(() {
            _currentArt = cachedArt;
            _image = null;
            _color = null;
          });
          _markFallback(primary, !identical(s, primary));
          return true;
        }
      }
      final hit = fieldsOnly ? null : _cache.remove(cacheKey);
      if (hit != null) _cache[cacheKey] = hit;
      if (hit != null) {
        setState(() {
          _image = hit;
          _currentArt = null;
          _color = null;
        });
        _markFallback(primary, !identical(s, primary));
        return true;
      }
      ui.Image? img;
      ArtworkInfo? art;
      try {
        final b = s.bytes;
        final u = s.url;
        ui.Image? decoded;
        if (b != null) {
          final bytes = await b();
          if (!mounted || seq != _seq) return false;
          if (bytes != null) decoded = await _decode(bytes);
        } else if (u != null) {
          final link = await u();
          if (!mounted || seq != _seq) return false;
          if (link != null && link.isNotEmpty) decoded = await _fromUrl(link);
        }
        if (decoded != null) {
          if (!mounted || seq != _seq) { decoded.dispose(); return false; }
          if (fieldsOnly) {
            try { art = await ArtworkInfo.of(decoded); }
            finally { decoded.dispose(); }
          } else {
            img = await _blurred(decoded);
          }
        }
      } catch (_) {}
      // Stale asynchronous results have no owner. Do not retain them.
      if (!mounted || seq != _seq) {
        if (img != null) _releaseImage(img);
        return false;
      }
      if (art != null) {
        _artCache[cacheKey] = art;
        _trimArtCache();
        setState(() {
          _currentArt = art;
          _image = null;
          _color = null;
        });
        _markFallback(primary, !identical(s, primary));
        return true;
      }
      if (img != null) {
        _cache[cacheKey] = img;
        setState(() {
          _image = img;
          _currentArt = null;
          _color = null;
        });
        _trimBackgroundCache(windowAway.value ? 3 : 12);
        _markFallback(primary, !identical(s, primary));
        return true;
      }
      if (s.color != null) {
        setState(() {
          _image = null;
          _currentArt = null;
          _color = s!.color;
        });
        _markFallback(primary, true);
        return true;
      }
      s = s.fallback;
    }
    if (!mounted || seq != _seq) return false;
    setState(() {
      _image = null;
      _currentArt = null;
      _color = null;
    });
    _markFallback(primary, true);
    return true;
  }

  // З6: если вместо основной картинки показан запасной вариант, пробуем загрузить основную ещё раз
  // (через 2, 5, 15, 30 и 60 секунд — не больше 5 попыток), и когда она придёт, фон заменится
  Timer? _retryTimer;
  int _attempts = 0;
  String? _attemptsFor;

  void _markFallback(AmbientSource? primary, bool fallback) {
    if (primary == null || !fallback) {
      _retryTimer?.cancel();
      _retryTimer = null;
      _attempts = 0;
      _attemptsFor = null;
      return;
    }
    if (_attemptsFor != primary.key) {
      _attemptsFor = primary.key;
      _attempts = 0;
      _retryTimer?.cancel();
      _retryTimer = null;
    }
    if (_attempts >= 5 || (_retryTimer?.isActive ?? false)) return;
    const waits = [2, 5, 15, 30, 60];
    _retryTimer = Timer(Duration(seconds: waits[_attempts]), () {
      _attempts++;
      if (!mounted || _attemptsFor != primary.key) return;
      _key = null;
      _sync();
    });
  }

  static Future<ui.Image?> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 64);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  /// Фото по адресу: маленькой копией, через обычный кеш картинок Flutter
  static Future<ui.Image?> _fromUrl(String url) {
    final done = Completer<ui.Image?>();
    final stream = ResizeImage(NetworkImage(url), width: 64).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      if (!done.isCompleted) done.complete(info.image.clone());
      info.dispose();
      stream.removeListener(listener);
    }, onError: (_, __) {
      if (!done.isCompleted) done.complete(null);
      stream.removeListener(listener);
    });
    stream.addListener(listener);
    return done.future.timeout(const Duration(seconds: 15), onTimeout: () {
      stream.removeListener(listener);
      if (!done.isCompleted) done.complete(null);
      return null;
    });
  }

  static Future<ui.Image?> _blurred(ui.Image? src) async {
    if (src == null) return null;
    ui.Image? ownedBase;
    try {
      const size = 288.0; // крупнее — меньше ступенек при растягивании на всё окно
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      final paint = Paint()
        ..filterQuality = FilterQuality.medium
        ..imageFilter = ui.ImageFilter.blur(sigmaX: 30, sigmaY: 30, tileMode: TileMode.clamp);
      // Чуть шире холста, чтобы края размытия не темнели
      canvas.drawImageRect(src, Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble()),
          const Rect.fromLTWH(-44, -44, size + 88, size + 88), paint);
      final picture = rec.endRecording();
      final ui.Image base;
      try { base = await picture.toImage(size.toInt(), size.toInt()); }
      finally { picture.dispose(); }
      ownedBase = base;
      _meshOf[base] = await meshColorsOf(src);
      // Cache both palettes with the decoded image. Analysis happens once per
      // cover, so switching styles or painting never reruns clustering.
      final artwork = await ArtworkInfo.of(src);
      _prismOf[base] = artwork == null ? PrismPalette.fromMesh(_meshOf[base]!) : PrismPalette.fromArtwork(artwork);
      // Пятно: та же картинка, но края уходят в прозрачность — плавающие слои без видимых границ
      final rec2 = ui.PictureRecorder();
      final c2 = Canvas(rec2);
      const r = Rect.fromLTWH(0, 0, size, size);
      c2.drawImage(base, Offset.zero, Paint());
      c2.drawRect(
        r,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = RadialGradient(colors: smoothFadeColors(Colors.white), stops: smoothFadeStops()).createShader(r),
      );
      final picture2 = rec2.endRecording();
      try { _blob[base] = await picture2.toImage(size.toInt(), size.toInt()); }
      finally { picture2.dispose(); }
      return base;
    } catch (_) {
      ownedBase?.dispose();
      return null;
    } finally {
      src.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final img = _image;
    return RepaintBoundary(
      child: Stack(fit: StackFit.expand, children: [
        const ColoredBox(color: C.bg),
        // И3: яркость и контраст задаём самому движущемуся слою (фильтр на каждой картинке), а не
        // отдельным слоем поверх всего окна на каждый кадр
        ValueListenableBuilder<String>(
          valueListenable: AmbientScope.style,
          builder: (context, style, cover) => style == 'fields'
              ? ListenableBuilder(
                  listenable: Listenable.merge([AmbientScope.look, AmbientScope.quality, desktopRenderMode]),
                  builder: (context, _) => _economyOff
                      ? const ColoredBox(key: ValueKey('economy-background-off'), color: C.bg)
                      : FieldsSurface(
                          engine: _fields,
                          bright: 1.0,
                          grainEnabled: !_economy,
                          dpr: MediaQuery.devicePixelRatioOf(context),
                        ),
                )
              : style == 'prism'
              ? ValueListenableBuilder<(double, double)>(
                  valueListenable: AmbientScope.look,
                  builder: (context, look, _) => ListenableBuilder(
                    listenable: Listenable.merge([AmbientScope.prism, AmbientScope.prismForm]),
                    builder: (context, _) => CustomPaint(
                      painter: PrismPainter(
                        clock: _clock,
                        palette: () => PrismPalette.fixed(AmbientScope.prism.value) ?? _prismNow(),
                        form: AmbientScope.prismForm.value,
                        glow: look.$1,
                        dpr: MediaQuery.devicePixelRatioOf(context),
                        repaint: Listenable.merge([_clock, _auraMix]),
                      ),
                      child: const SizedBox.expand(),
                    ),
                  ),
                )
              : style != 'aura'
              ? cover!
              : ValueListenableBuilder<(double, double)>(
                  valueListenable: AmbientScope.look,
                  builder: (context, look, _) => CustomPaint(
                    painter: MeshPainter(
                      clock: _clock,
                      colors: _auraNow,
                      glow: look.$1,
                      repaint: Listenable.merge([_clock, _auraMix]),
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
          child: ValueListenableBuilder<(double, double)>(
          valueListenable: AmbientScope.look,
          builder: (context, look, _) {
            final filter = AmbientScope.filter(look.$1, look.$2);
            return AnimatedSwitcher(
              duration: const Duration(milliseconds: 600),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeOut,
              layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, if (current != null) current]),
              child: img == null
                  ? ColorFiltered(
                      key: ValueKey(_color ?? 'brand'),
                      colorFilter: filter,
                      child: _color != null ? _ColorGlow(color: _color!) : const _BrandGlow(),
                    )
                  : _LivingImage(
                      key: ValueKey(img),
                      base: img, blob: _blob[img] ?? img, clock: _clock, filter: filter,
                    ),
            );
          },
        ),
        ),
        // Global grain: Living Fields uses its existing scene shader; all
        // other backgrounds share a tiny cached texture and the same clock.
        ListenableBuilder(
          listenable: Listenable.merge([AmbientScope.style, desktopRenderMode]),
          builder: (context, _) => _isFields || _economy
              ? const SizedBox.shrink()
              : IgnorePointer(child: CustomPaint(
                  painter: AmbientGrainPainter(clock: _clock, amount: AmbientScope.grain,
                    dpr: MediaQuery.devicePixelRatioOf(context)),
                  child: const SizedBox.expand(),
                )),
        ),
        // Всё затемнение — в отдельном слое: оно не меняется, и каждый кадр перерисовывается только движущийся фон
        RepaintBoundary(
          child: Stack(fit: StackFit.expand, children: [
        // В кинотеатре фон ярче: часть затемнения убираем
        // «Призма» и так почти чёрная — общее затемнение ей не нужно, иначе свет тускнеет до серого
        ListenableBuilder(
          listenable: Listenable.merge([AmbientScope.vivid, AmbientScope.style]),
          builder: (context, _) => AnimatedOpacity(
            duration: const Duration(milliseconds: 600),
            opacity: AmbientScope.vivid.value || AmbientScope.style.value == 'prism' || AmbientScope.style.value == 'fields' ? 0 : 1,
            child: const ColoredBox(color: Color(0x4D000000)),
          ),
        ),
        // Затемнение: снизу темнее — там плеер. Переход по плавной кривой, без ступенек.
        // «Живому свету» оно не нужно: свет у плеера и панели ограничивает сам шейдер, читаемость держит стекло
        ValueListenableBuilder<String>(
          valueListenable: AmbientScope.style,
          builder: (context, style, child) => style == 'fields' ? const SizedBox.shrink() : child!,
          child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                for (var i = 0; i <= 16; i++)
                  Color.lerp(const Color(0x4D000000), const Color(0x80000000), () {
                    final t = i / 16;
                    return t * t * (3 - 2 * t);
                  }())!,
              ],
              stops: smoothFadeStops(),
            ),
          ),
        ),
        ),
        // Свечение страницы — на всё окно, плавно появляется и исчезает
        ListenableBuilder(
          listenable: Listenable.merge([AmbientScope.glow, AmbientScope.style, AmbientScope.quality, desktopRenderMode]),
          builder: (context, _) {
            if (_economyOff) return const SizedBox.expand();
            final c = AmbientScope.glow.value;
            return AnimatedSwitcher(
              duration: const Duration(milliseconds: 700),
              child: c == null ? const SizedBox.expand(key: ValueKey('no-glow')) : SmoothGlow(key: ValueKey(c), color: c),
            );
          },
        ),
          ]),
        ),
      ]),
    );
  }
}

/// Профиль без картинки: мягкое свечение его цветом
class _ColorGlow extends StatelessWidget {
  final Color color;
  const _ColorGlow({super.key, required this.color});

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(-0.2, -0.7),
            radius: 1.3,
            colors: [color.withValues(alpha: 0.75), color.withValues(alpha: 0.25), C.bg],
            stops: const [0.0, 0.55, 1.0],
          ),
        ),
      );
}

/// Пока ничего не играет: мягкое свечение фирменных цветов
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

/// Стеклянная панель: полупрозрачная, со светлой обводкой
class Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final Color color;
  const Glass({super.key, required this.child, this.radius = 24, this.padding, this.color = C.surface});

  @override
  Widget build(BuildContext context) => Container(
        padding: padding,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: C.line),
        ),
        child: child,
      );
}

/// Плавный градиент без «лесенки»: прозрачность меняется не по прямой, а по S-кривой
/// и разбита на много шагов — нет резких переломов, которые глаз ловит как полосы
List<Color> smoothFadeColors(Color c, {int steps = 16}) => [
      for (var i = 0; i <= steps; i++)
        () {
          final t = i / steps;
          final e = 1 - t * t * (3 - 2 * t); // smoothstep: мягкий вход и мягкий выход
          return c.withValues(alpha: c.a * e);
        }(),
    ];

List<double> smoothFadeStops({int steps = 16}) => [for (var i = 0; i <= steps; i++) i / steps];

/// Цветное свечение сверху страницы (шапка «Любимого», профили): плавно уходит в прозрачность
/// и медленно «дышит» — центр света неспешно смещается влево-вправо
class SmoothGlow extends StatefulWidget {
  final Color color;
  const SmoothGlow({super.key, required this.color});

  @override
  State<SmoothGlow> createState() => _SmoothGlowState();
}

class _SmoothGlowState extends State<SmoothGlow> with CappedTickerProviderStateMixin {
  // Свечение «дышит» за 16 секунд — 15 кадров хватает с запасом
  @override
  Duration get tickInterval => const Duration(milliseconds: 66);

  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(seconds: 16), value: .5);
  bool _reduceMotion = false;

  void _sync() {
    final style = AmbientScope.style.value;
    final noMotion = _reduceMotion || windowAway.value || AmbientScope.suspended.value ||
        (style == 'fields'
            ? const {'still', 'off'}.contains(AmbientScope.quality.value)
            : AmbientScope.mode.value == 'still');
    if (noMotion) {
      if (_anim.isAnimating) _anim.stop();
    } else if (!_anim.isAnimating) {
      _anim.repeat(reverse: true);
    }
  }

  @override
  void initState() {
    super.initState();
    AmbientScope.style.addListener(_sync);
    AmbientScope.mode.addListener(_sync);
    AmbientScope.quality.addListener(_sync);
    AmbientScope.suspended.addListener(_sync);
    windowAway.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _sync();
  }

  @override
  void dispose() {
    AmbientScope.style.removeListener(_sync);
    AmbientScope.mode.removeListener(_sync);
    AmbientScope.quality.removeListener(_sync);
    AmbientScope.suspended.removeListener(_sync);
    windowAway.removeListener(_sync);
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = smoothFadeColors(widget.color);
    final stops = smoothFadeStops();
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _anim,
        builder: (context, _) {
          final v = Curves.easeInOutSine.transform(_anim.value);
          return DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(-0.5 + v, -1.1),
                radius: 1.6,
                colors: colors,
                stops: stops,
              ),
            ),
          );
        },
      ),
    );
  }
}


/// «Живой» фон, как в Apple Music: размытая обложка в несколько слоёв — большой слой медленно вращается,
/// два пятна плывут по восьмёркам навстречу друг другу. Узор не повторяется ровно: у слоёв разные периоды
// AnimatedSwitcher retains outgoing widgets. Each owns independent image
// handles, so evicting a cache entry cannot invalidate a fading frame.
class _LivingImage extends StatefulWidget {
  final ui.Image base, blob;
  final ValueListenable<double> clock;
  final ColorFilter filter;
  const _LivingImage({super.key, required this.base, required this.blob, required this.clock, required this.filter});
  @override
  State<_LivingImage> createState() => _LivingImageState();
}
class _LivingImageState extends State<_LivingImage> {
  late final ui.Image base = widget.base.clone();
  late final ui.Image blob = widget.blob.clone();
  @override
  void initState() {
    super.initState();
    // Clone before a later source update can evict the cache entry.
    base;
    blob;
  }
  @override
  void dispose() {
    base.dispose();
    blob.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _LivingPainter(base, blob, widget.clock, widget.filter),
    child: const SizedBox.expand(),
  );
}

class _LivingPainter extends CustomPainter {
  final ui.Image base;
  final ui.Image blob;
  final ValueListenable<double> clock;
  final ColorFilter filter;
  _LivingPainter(this.base, this.blob, this.clock, this.filter) : super(repaint: clock);

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.value;
    final w = size.width, h = size.height;
    final m = math.max(w, h);
    final c = size.center(Offset.zero);
    final paint = Paint()
      ..filterQuality = FilterQuality.medium
      ..colorFilter = filter;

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

    // «Дыхание»: слои плавно увеличиваются и уменьшаются — фон живой даже там, где цвета почти одинаковые
    double breathe(double speed, double phase) => 1 + 0.12 * math.sin(t * speed + phase);
    // Основа: закрывает всё окно с запасом даже повёрнутая; вращается заметно, а не еле-еле
    layer(base, t * 0.16, Offset(math.sin(t * 0.33) * w * 0.1, math.cos(t * 0.27) * h * 0.1), 2.0 * breathe(0.4, 0), 0.9);
    // Пятна: восьмёрки (у y частота вдвое больше, чем у x) с разными периодами и направлениями — широко, через всё окно
    layer(blob, -t * 0.27 + 1.3, Offset(math.sin(t * 0.45 + 1) * w * 0.38, math.sin(t * 0.9 + 2) * h * 0.3), 1.2 * breathe(0.55, 1), 0.8);
    layer(blob, t * 0.35 + 2.6, Offset(math.cos(t * 0.38 + 3) * w * 0.4, math.sin(t * 0.76) * h * 0.34), 0.95 * breathe(0.7, 2), 0.65);
    layer(blob, t * 0.22 + 4.1, Offset(math.sin(t * 0.31 + 4) * w * 0.3, math.cos(t * 0.62 + 1) * h * 0.36), 0.75 * breathe(0.5, 3), 0.5);
  }

  @override
  bool shouldRepaint(_LivingPainter old) => !identical(old.base, base) || !identical(old.blob, blob) || old.filter != filter;
}
