import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import '../../core/perf.dart';

import 'oklab.dart';
import 'palette.dart';
import 'states.dart';
import 'composition.dart';

/// Профиль интенсивности: один материал, разная сила под задачу экрана
enum FieldProfile {
  library('Медиатека'),
  home('Главная'),
  album('Альбом'),
  settings('Настройки'),
  nowPlaying('Сейчас играет'),
  lyrics('Текст во весь экран'),
  wrapped('Итоги');

  final String label;
  const FieldProfile(this.label);
}

/// Качество фона: сначала падает разрешение промежуточного кадра, эстетика остаётся
enum FieldQuality {
  high('Высокое', 3.0, 24),
  balanced('Сбалансированное', 4.0, 15),
  low('Низкое', 5.5, 10),
  still('Статичное', 3.2, 12),
  off('Выключено', 6, 1);

  final String label;
  final double down;
  final int fps;
  const FieldQuality(this.label, this.down, this.fps);

  static FieldQuality parse(String? s) => values.firstWhere((q) => q.name == s, orElse: () => balanced);
}

/// Скалярные значения профиля: у них своя пружина — смена экрана не сбрасывает ни форму, ни цвет
class _ProfileVals {
  static const n = 12;
  // 7–11: soft content protection center x/y, half extent x/y, strength.
  // спокойствие, экспозиция, сдвиг масс к краям, доля звука, дисперсия, защита интерфейса, темп смены состояний
  static List<double> of(FieldProfile p) => switch (p) {
        FieldProfile.library => const [0.55, 0.82, 0.22, 0.35, 0.75, 0.6, 1.4, .60, .49, .49, .40, .32],
        FieldProfile.home => const [0.3, 0.95, 0.1, 0.6, 1.0, 0.45, 1.1, .59, .50, .47, .40, .16],
        FieldProfile.album => const [0.55, 0.82, 0.22, 0.35, 0.75, 0.6, 1.4, .58, .54, .49, .38, .36],
        FieldProfile.settings => const [0.55, 0.82, 0.22, 0.35, 0.75, 0.6, 1.4, .43, .47, .34, .43, .50],
        FieldProfile.nowPlaying => const [0.0, 1.1, 0.0, 1.0, 1.2, 0.25, 1.0, .50, .50, .36, .34, .08],
        FieldProfile.lyrics => const [0.55, 0.72, 0.22, 0.35, 0.75, 0.72, 1.4, .52, .48, .43, .45, .52],
        FieldProfile.wrapped => const [0.0, 1.15, -0.04, 1.1, 1.6, 0.2, 0.6, .50, .50, .40, .40, 0],
      };
}

/// Ручные настройки из «Лаборатории» (секретные настройки). Ничего не трогают, пока [enabled] выключен
class FieldsLab extends ChangeNotifier {
  static final instance = FieldsLab();

  bool enabled = false;

  /// Зафиксированное состояние и цель; [progress] — ручной прогресс перехода (null — пружина)
  FieldKind? lockKind;
  FieldKind? targetKind;
  double? progress;
  bool autoMorph = true;
  int seed = 0;
  int viewMode = 0; // 0 material, 1 density, 2 focus, 3 dispersion, 4 contrast mask

  /// Тестовая палитра вместо обложки (null — по обложке)
  FieldPalette? testPalette;
  String testPaletteName = '';
  FieldProfile? profile;

  double density = 1, warp = 1, exposure = 1, diffusion = 1, dispersion = 1, grain = 1, negative = 1;

  // Стекло
  double glassRoughness = 1, glassRefraction = 1, glassScatter = 1;
  bool glassGrainOn = true, glassRefractionOn = true, glassScatterOn = true, grainOn = true;
  bool smoothGlass = false;
  bool showStats = false;

  void changed() => notifyListeners();

  void reset() {
    lockKind = null;
    targetKind = null;
    progress = null;
    autoMorph = true;
    seed = 0;
    viewMode = 0;
    testPalette = null;
    testPaletteName = '';
    profile = null;
    density = warp = exposure = diffusion = dispersion = grain = negative = 1;
    glassRoughness = glassRefraction = glassScatter = 1;
    glassGrainOn = glassRefractionOn = glassScatterOn = grainOn = true;
    smoothGlass = false;
    notifyListeners();
  }
}

/// Готовый кадр фона без зерна: его рисует фон и из него же сэмплирует стекло
class FieldsFrame {
  final ui.Image image;

  /// Логический размер окна, на который растянут кадр
  final ui.Size logical;
  const FieldsFrame(this.image, this.logical);
}

/// Мозг «Живого света»: палитра (OKLab, своя пружина), геометрия (параметры поля, своя пружина с
/// подбором соответствия масс), звук (attack/release), профиль экрана (своя пружина) и выбор состояний.
/// Один на приложение: фон один, а стёкол много
class FieldsEngine {
  static final instance = FieldsEngine();

  static ui.FragmentProgram? program;
  static ui.FragmentProgram? grainProgram;
  static ui.Image? grainTexture;
  static final visualReady = ValueNotifier<int>(0);
  static bool _asked = false;

  static void ensureLoaded() {
    if (_asked) return;
    _asked = true;
    unawaited(() async {
      try {
        program = await ui.FragmentProgram.fromAsset('shaders/fields.frag');
        visualReady.value++;
        grainProgram = await ui.FragmentProgram.fromAsset('shaders/fields_grain.frag');
        final random = math.Random(71);
        const side = 256;
        final pixels = Uint8List(side * side * 4);
        for (var i = 0; i < side * side; i++) {
          final v = (random.nextDouble() + random.nextDouble() + random.nextDouble()) / 3 - .5;
          final alpha = (v.abs() * 48).round();
          for (var j = 0; j < 3; j++) { pixels[i * 4 + j] = v > 0 ? alpha : 0; }
          pixels[i * 4 + 3] = alpha;
        }
        final done = Completer<ui.Image>();
        ui.decodeImageFromPixels(pixels, side, side, ui.PixelFormat.rgba8888, done.complete);
        grainTexture = await done.future;
        visualReady.value++;
      } catch (e) {
        debugPrint('Живой свет: шейдер не загрузился: $e');
      }
    }());
  }

  final lab = FieldsLab.instance;
  // User gain, background grain, optical expression, glass grain.
  final appearance = ValueNotifier<(double, double, double, double)>((1.0, 1.0, 1.0, 1.0));
  final musicReaction = ValueNotifier<double>(0.0);
  final glassOptics = ValueNotifier<(double, double, double)>((1.0, 1.0, 1.0)); // frost, refraction, transmission

  // ---------- геометрия ----------
  final FieldParams _p = makeState(FieldKind.diffused, FieldDna.neutral, 0);
  final FieldParams _v = Float64List(P.count);
  late FieldParams _target = Float64List.fromList(_p);
  FieldKind kind = FieldKind.diffused;
  FieldKind? previousKind;
  final List<FieldKind> _history = [];
  int _variant = 0;
  int _transition = 0;
  (FieldKind, int)? _labLock;
  (FieldKind, FieldKind, int, FieldDna)? _manualKey;
  FieldParams? _manualA, _manualB;
  double _compositionAspect = 16 / 9;
  final List<CompositionFingerprint> _compositions = [];
  CompositionFingerprint? get composition => _compositions.isEmpty ? null : _compositions.last;
  double _nextMorphIn = 14;

  /// Жёсткость пружины геометрии: при смене трека выше (3–7 с), в обычном морфинге ниже (10–25 с)
  final double _geoOmega = 0.42;
  double _geoBoost = 0;

  FieldDna dna = FieldDna.neutral;
  (String, String)? _trackKey;
  ArtworkInfo? _lastArtwork;
  bool _hasArtwork = false;

  // ---------- палитра ----------
  final Float64List _pal = Float64List(21);
  final Float64List _palV = Float64List(21);
  FieldPalette paletteTarget = FieldPalette.brand;

  // ---------- профиль, экспозиция, звук ----------
  FieldProfile profile = FieldProfile.library;
  final List<double> _prof = List.of(_ProfileVals.of(FieldProfile.library));
  final List<double> _profV = List.filled(_ProfileVals.n, 0);
  double bass = 0, mid = 0, high = 0, level = 0;
  double _expo = 0;
  double _expoV = 0;

  /// Время микродвижения: идёт со скоростью трека, на паузе почти стоит
  double time = 0;
  double _rate = 0.6;

  FieldQuality _quality = FieldQuality.balanced;
  FieldQuality get quality => _quality;
  set quality(FieldQuality value) {
    if (_quality == value) return;
    _quality = value;
    _adaptiveDown = 1.0;
    _slowFrames = _fastFrames = 0;
  }
  bool reducedMotion = false;

  /// Кадр для фона и стекла
  final ValueNotifier<FieldsFrame?> frame = ValueNotifier(null);

  /// Статистика для лаборатории
  double renderMs = 0;
  double fps = 0;
  int _frames = 0;
  DateTime _fpsAt = DateTime.now();

  FieldsEngine() {
    _setPalette(FieldPalette.brand, instant: true);
    _expo = 1;
  }

  // ---------- входы ----------

  /// Трек сменился (или обложка догрузилась). [albumKey] — общий для альбома, [trackKey] — свой
  void setTrack({required String albumKey, required String trackKey, ArtworkInfo? art}) {
    final key = (albumKey, trackKey);
    final sameTrack = key == _trackKey;
    if (sameTrack && _hasArtwork && identical(art, _lastArtwork)) return;
    if (!_hasArtwork || !identical(art, _lastArtwork)) {
      _setPalette(FieldPalette.fromArtwork(art));
      _lastArtwork = art;
      _hasArtwork = true;
    }
    _trackKey = key;
    dna = FieldDna.of(albumKey: albumKey, trackKey: trackKey, art: art);
    if (sameTrack) return; // обложка догрузилась — цвет сменится, форма остаётся
    // Новый трек: из текущего (уже интерполированного) состояния — к узнаваемому состоянию этого трека.
    // Скорость пружины сохраняется: прерванный переход плавно перенаправляется
    _variant = 0;
    _goTo(lab.enabled && lab.lockKind != null ? lab.lockKind! : _pickFor(first: true), trackChange: true);
    // Экспозиция чуть «вздыхает» при смене трека
    _expoV -= 0.6;
  }

  void setProfile(FieldProfile p) => profile = p;

  void _setPalette(FieldPalette p, {bool instant = false}) {
    // Rapid retargeting must not carry momentum from an unrelated hue.
    if (!identical(paletteTarget, p)) _palV.fillRange(0, 21, 0);
    paletteTarget = p;
    if (instant) {
      _pal.setAll(0, _lchOf(p));
      _palV.fillRange(0, 21, 0);
    }
  }

  /// Палитра пружины хранится в OKLCH (светлота, насыщенность, оттенок в градусах): переход между
  /// противоположными оттенками идёт по кругу оттенков, а не через серую середину. Оттенок цели
  /// приводится к ближайшему обороту от текущего; у почти бесцветного цвета оттенок не важен — он остаётся
  Float64List _lchOf(FieldPalette p) {
    final r = p.roles;
    final t = Float64List(21);
    for (var i = 0; i < 7; i++) {
      final c = r[i];
      t[i * 3] = c.l;
      t[i * 3 + 1] = c.chroma;
      final cur = _pal[i * 3 + 2];
      final curC = _pal[i * 3 + 1];
      if (c.chroma < 0.008) {
        t[i * 3 + 2] = cur;
      } else if (curC < 0.008) {
        // Из бесцветного: оттенок сразу ставим целевой — серое не «прокручивается» через радугу
        _pal[i * 3 + 2] = c.hue;
        t[i * 3 + 2] = c.hue;
      } else {
        t[i * 3 + 2] = cur + hueDelta(cur, c.hue);
      }
    }
    return t;
  }

  Lab _role(int i) => Lab.lch(_pal[i * 3], math.max(0, _pal[i * 3 + 1]), _pal[i * 3 + 2]);

  FieldPalette get paletteNow => FieldPalette.fromRoles([for (var i = 0; i < 7; i++) _role(i)]);

  FieldKind _pickFor({bool first = false}) {
    final seed = first ? dna.track ^ dna.album ^ 0x517cc1b7
        : dna.track ^ (_variant * 104729) ^ (_transition * 65537);
    final calm = profile == FieldProfile.library || profile == FieldProfile.home || profile == FieldProfile.lyrics || profile == FieldProfile.settings || profile == FieldProfile.album;
    return dna.choose(math.Random(seed), recent: _history, calm: calm);
  }

  void _goTo(FieldKind k, {bool trackChange = false}) {
    previousKind = kind;
    kind = k;
    _history.add(k);
    if (_history.length > 8) _history.removeAt(0);
    final locked = lab.enabled && lab.lockKind != null;
    final variant = locked ? lab.seed * 13 : _variant + (lab.enabled ? lab.seed * 13 : 0);
    final FieldParams raw;
    final CompositionFingerprint fingerprint;
    if (locked) {
      _labLock = (k, lab.seed);
      raw = makeState(k, dna, variant);
      fingerprint = CompositionFingerprint.of(raw, aspect: _compositionAspect);
    } else {
      final selected = chooseComposition(k, dna, variant, _compositions, aspect: _compositionAspect);
      raw = selected.$1;
      fingerprint = selected.$2;
    }
    _compositions.add(fingerprint);
    if (_compositions.length > 4) _compositions.removeAt(0);
    _transition++;
    _target = alignTarget(_p, raw);
    placeHidden(_p, _target);
    if (trackChange) _geoBoost = 1;
    _nextMorphIn = _morphPeriod();
  }

  double _morphPeriod() {
    final r = math.Random(dna.track ^ (_transition * 104729) ^ (_variant * 65537));
    return (10 + r.nextDouble() * 15) * _prof[6];
  }

  // ---------- шаг ----------

  /// [dt] — секунды, [speed] — общая скорость фона (на паузе почти 0), [bands] — звук (бас-удар, низ, середина, верх)
  void step(double dt, {required double speed, required bool playing, (double, double, double, double)? bands}) {
    dt = dt.clamp(0.0, 0.1);
    final still = quality == FieldQuality.still || reducedMotion;

    // Звук: мягкие attack/release, амплитуда ограничена; на паузе поле успокаивается
    final b = playing && !still ? bands : null;
    final gain = _prof[3] * musicReaction.value.clamp(0.0, 2.0);
    double follow(double cur, double target, double attack, double release) {
      final k = target > cur ? attack : release;
      return cur + (target - cur) * (1 - math.exp(-dt / k));
    }

    bass = follow(bass, ((b?.$1 ?? 0) * gain).clamp(0.0, 1.0), 0.09, 0.7);
    mid = follow(mid, ((b?.$3 ?? 0) * gain).clamp(0.0, 1.0), 0.4, 1.3);
    high = follow(high, ((b?.$4 ?? 0) * gain).clamp(0.0, 1.0), 0.12, 0.6);
    level = follow(level, ((((b?.$2 ?? 0) + (b?.$3 ?? 0)) / 2) * gain).clamp(0.0, 1.0), 0.5, 1.6);

    // Скорость микродвижения: плавно (2–4 с), звук добавляет до 20%
    final rateTarget = still ? 0.0 : speed * dna.speed * (0.85 + 0.25 * level);
    _rate += (rateTarget - _rate) * (1 - math.exp(-dt / 1.2));
    time += dt * _rate;

    // Профиль экрана
    final pt = _ProfileVals.of(lab.enabled && lab.profile != null ? lab.profile! : profile);
    _spring(_prof, _profV, pt, 1.4, dt);

    // Палитра: 1,5–3 с
    _springF(_pal, _palV, _lchOf(lab.enabled && lab.testPalette != null ? lab.testPalette! : paletteTarget), 2.1, dt);

    // Экспозиция: 1–2 с
    final ea = -2.6 * 2.6 * (_expo - 1) - 2 * 2.6 * _expoV;
    _expoV += ea * dt;
    _expo += _expoV * dt;

    // Геометрия
    if (lab.enabled && lab.lockKind != null && lab.progress != null) {
      // Ручной прогресс перехода — точное, воспроизводимое состояние
      final from = lab.lockKind!, to = lab.targetKind ?? lab.lockKind!;
      final key = (from, to, lab.seed, dna);
      if (_manualKey != key) {
        final a = makeState(from, dna, lab.seed * 13);
        _manualA = a;
        _manualB = alignTarget(a, makeState(to, dna, lab.seed * 13));
        _manualKey = key;
      }
      final t = lab.progress!;
      final e = t * t * (3 - 2 * t);
      final a = _manualA!, b = _manualB!;
      for (var i = 0; i < P.count; i++) { _p[i] = a[i] + (b[i] - a[i]) * e; }
      _v.fillRange(0, P.count, 0);
      kind = lab.lockKind!;
      _labLock = null; // Re-target when leaving manual scrub.
    } else {
      _manualKey = null;
      _manualA = _manualB = null;
      if (lab.enabled && lab.lockKind != null) {
        if (_labLock != (lab.lockKind!, lab.seed) || lab.lockKind != kind) _goTo(lab.lockKind!);
      } else {
        _labLock = null;
      }
      final auto = !(lab.enabled && (!lab.autoMorph || lab.lockKind != null)) && !still;
      if (auto) {
        _nextMorphIn -= dt * math.max(0.25, _rate);
        if (_nextMorphIn <= 0) {
          _variant++;
          _goTo(_pickFor());
        }
      }
      _geoBoost = math.max(0, _geoBoost - dt / 6);
      final omega = _geoOmega + 0.75 * _geoBoost;
      _springF(_p, _v, _target, omega, dt);
    }
  }

  /// Критически демпфированная пружина: прерванный переход продолжается без рывка, скорость сохраняется
  static void _springF(Float64List x, Float64List v, Float64List target, double omega, double dt) {
    final steps = (dt / (1 / 60)).ceil().clamp(1, 8);
    final h = dt / steps;
    for (var s = 0; s < steps; s++) {
      for (var i = 0; i < x.length; i++) {
        final a = omega * omega * (target[i] - x[i]) - 2 * omega * v[i];
        v[i] += a * h;
        x[i] += v[i] * h;
      }
    }
  }

  static void _spring(List<double> x, List<double> v, List<double> target, double omega, double dt) {
    final steps = (dt / (1 / 60)).ceil().clamp(1, 8);
    final h = dt / steps;
    for (var s = 0; s < steps; s++) {
      for (var i = 0; i < x.length; i++) {
        final a = omega * omega * (target[i] - x[i]) - 2 * omega * v[i];
        v[i] += a * h;
        x[i] += v[i] * h;
      }
    }
  }

  /// Насколько переход ещё идёт (для статичного режима: когда всё улеглось, кадры не нужны)
  bool get settling {
    var e = 0.0;
    for (var i = 0; i < P.count; i++) {
      e += _v[i].abs();
    }
    for (var i = 0; i < 21; i++) {
      e += _palV[i].abs() * 10;
    }
    for (final v in _profV) { e += v.abs(); }
    e += _expoV.abs();
    return e > 0.004;
  }

  // ---------- кадр ----------

  /// Итоговые параметры кадра: состояние + микродвижение + профиль (композиция) + настройки лаборатории
  FieldParams frameParams() {
    final p = Float64List.fromList(_p);
    final t = time;
    final motion = p[P.motion].clamp(0.0, 1.0);
    final drift = .65 + .7 * motion;
    final fold = 1.35 - .7 * motion;
    // Микродвижение 5–15 с: у каждой массы свои периоды, ничего не движется синхронно
    for (var i = 0; i < 3; i++) {
      final b = P.src(i);
      // Фазы постоянные для каждой массы: от трека они не зависят, иначе смена трека дёрнула бы форму
      final ph = i * 2.1 + 0.9;
      p[b + P.cx] += 0.028 * drift * math.sin(t * 2 * math.pi / (9.0 + i * 2.7) + ph);
      p[b + P.cy] += 0.022 * drift * math.sin(t * 2 * math.pi / (12.5 - i * 1.9) + ph * 1.3);
      p[b + P.ang] += 0.09 * math.sin(t * 2 * math.pi / (14.0 + i * 1.3) + ph * 0.7);
      p[b + P.w] *= 1 + 0.08 * math.sin(t * 2 * math.pi / (6.5 + i * 2.3) + ph * 1.9);
      p[b + P.bend] += 0.12 * fold * math.sin(t * 2 * math.pi / (11.0 + i * 3.1) + ph * 0.4);
    }
    p[P.voidR] *= 1 + 0.06 * math.sin(t * 2 * math.pi / 13.0);
    // Композиция профиля: в медиатеке массы уходят к краям, центр — спокойный
    final push = _prof[2];
    // Спокойные профили ещё и уменьшают массы: в медиатеке 70–85% кадра — тёмное и тихое
    final shrink = 1 - 0.32 * _prof[0];
    for (var i = 0; i < 3; i++) {
      final b = P.src(i);
      p[b + P.cx] *= 1 + push * 1.2;
      p[b + P.cy] *= 1 + push * 0.8;
      p[b + P.sx] *= shrink;
      p[b + P.sy] *= shrink;
    }
    p[P.exposure] *= _prof[1] * _expo * appearance.value.$1;
    p[P.disp] *= _prof[4] * appearance.value.$3;
    if (lab.enabled) {
      for (var i = 0; i < 3; i++) {
        p[P.src(i) + P.w] *= lab.density;
      }
      p[P.warp] *= lab.warp;
      p[P.exposure] *= lab.exposure;
      p[P.wide] *= lab.diffusion;
      p[P.disp] *= lab.dispersion;
      p[P.negative] = (p[P.negative] * lab.negative).clamp(0.0, 0.9);
    }
    return p;
  }

  ui.FragmentShader? _shader;
  ui.FragmentShader? _liveShader;
  bool _rendering = false;
  int _renderGeneration = 0;
  bool _reportedRenderError = false;
  bool get rendering => _rendering;

  /// Release the published scene and its producer; keep all morph/colour state.
  void releaseVisualResources() {
    _renderGeneration++;
    final old = frame.value;
    frame.value = null;
    old?.image.dispose();
    // An in-flight picture owns its shader until rasterization completes.
    // Detach it now; the completion will dispose it if it is obsolete.
    if (!_rendering) _liveShader?.dispose();
    _liveShader = null;
    _shader?.dispose();
    _shader = null;
    fps = 0;
    _frames = 0;
    _fpsAt = DateTime.now();
  }
  double _adaptiveDown = 1.0;
  int _slowFrames = 0, _fastFrames = 0;
  double get adaptiveDown => _adaptiveDown;

  /// Hysteresis based on total Flutter raster time, not synchronous submission time.
  void reportRasterMicros(int micros) {
    if (quality == FieldQuality.off || quality == FieldQuality.still) return;
    if (micros > 12000) {
      _fastFrames = 0;
      if (++_slowFrames >= 12) {
        _adaptiveDown = math.min(1.75, _adaptiveDown * 1.15);
        _slowFrames = 0;
      }
    } else if (micros < 6500) {
      _slowFrames = 0;
      if (++_fastFrames >= 120) {
        _adaptiveDown = math.max(1.0, _adaptiveDown / 1.10);
        _fastFrames = 0;
      }
    } else {
      _slowFrames = _fastFrames = 0;
    }
  }

  /// Рисует кадр поля в уменьшенном разрешении и публикует его. Вызывается из тика фона
  void render(ui.Size logical, {double dpr = 1.0}) {
    final program = FieldsEngine.program;
    if (program == null || logical.isEmpty || _rendering ||
        quality == FieldQuality.off) return;
    _compositionAspect = (logical.width / logical.height).clamp(.45, 3.5).toDouble();
    final down = quality.down * _adaptiveDown;
    final budget = switch (quality) {
      FieldQuality.high => 500000.0,
      FieldQuality.balanced => 260000.0,
      _ => 120000.0,
    };
    final scale = math.min(math.min(dpr, 1.5) / down,
        math.sqrt(budget / (logical.width * logical.height)));
    final w = math.max(8, (logical.width * scale).ceil());
    final h = math.max(8, (logical.height * scale).ceil());
    _rendering = true;
    final generation = _renderGeneration;
    unawaited(_renderLive(program, logical, w, h, generation));
  }

  /// Keep one asynchronous scene in flight. All glass surfaces sample the
  /// last published frame, and hidden/obsolete renders cannot publish.
  Future<void> _renderLive(ui.FragmentProgram program, ui.Size logical,
      int w, int h, int generation) async {
    final timer = Stopwatch()..start();
    ui.Picture? picture;
    ui.FragmentShader? shader;
    try {
      final s = shader = _liveShader ??= program.fragmentShader();
      setUniforms(s, w.toDouble(), h.toDouble());
      final rec = ui.PictureRecorder();
      ui.Canvas(rec).drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
          ui.Paint()..shader = s);
      picture = rec.endRecording();
      final img = await picture.toImage(w, h);
      if (generation != _renderGeneration || quality == FieldQuality.off) {
        img.dispose();
        return;
      }
      final old = frame.value;
      frame.value = FieldsFrame(img, logical);
      old?.image.dispose();
      PerfLog.meshFrame(w, h, timer.elapsedMicroseconds,
          quality == FieldQuality.high ? 0 : quality == FieldQuality.balanced ? 1 : 2);
      reportRasterMicros(timer.elapsedMicroseconds);
      renderMs = renderMs * 0.9 + timer.elapsedMicroseconds / 1000 * 0.1;
      _frames++;
      final since = DateTime.now().difference(_fpsAt).inMilliseconds;
      if (since > 1000) {
        fps = _frames * 1000 / since;
        _frames = 0;
        _fpsAt = DateTime.now();
      }
    } catch (e) {
      if (!_reportedRenderError) {
        _reportedRenderError = true;
        debugPrint('Живой свет: кадр не создан: $e');
      }
    } finally {
      picture?.dispose();
      if (shader != null && !identical(shader, _liveShader)) shader.dispose();
      _rendering = false;
    }
  }

  /// Кадр поля размером [w]×[h] (используется и в тестах для снимков)
  ui.Image renderImage(ui.FragmentProgram program, int w, int h, {int? debugMode}) {
    final s = _shader ??= program.fragmentShader();
    setUniforms(s, w.toDouble(), h.toDouble(), debugMode: debugMode);
    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint()..shader = s);
    final picture = rec.endRecording();
    try {
      return picture.toImageSync(w, h);
    } finally {
      picture.dispose();
    }
  }

  void setUniforms(ui.FragmentShader s, double w, double h, {int? debugMode}) {
    final p = frameParams();
    var i = 0;
    void f(double v) => s.setFloat(i++, v);
    f(w);
    f(h);
    f(time);
    for (var k = 0; k < 24; k++) {
      f(p[k]);
    }
    f(p[P.voidX]);
    f(p[P.voidY]);
    f(p[P.voidR]);
    f(p[P.voidW]);
    f(p[P.warp]);
    f(p[P.warpFreq]);
    f(p[P.soft]);
    f(p[P.thr]);
    f(p[P.wide]);
    f(p[P.disp]);
    f(p[P.bands]);
    f(p[P.inner]);
    f(p[P.exposure]);
    f(p[P.negative]);
    f(_prof[0]);
    f(p[P.contact]);
    f(p[P.seedX]);
    f(p[P.seedY]);
    f(p[P.lightX]);
    f(p[P.lightY]);
    f(bass);
    f(mid);
    f(high);
    f(level);
    // Защита интерфейса: плеер снизу, панель слева, шапка сверху
    f(0.16);
    f(0.2);
    f(0.08);
    f(_prof[5]);
    for (var k = 0; k < 7; k++) {
      final c = _role(k);
      f(c.l);
      f(c.a);
      f(c.b);
    }
    // Appended uniform ABI: 3 vec4 curve controls, then material vec4.
    for (var k = P.curve(0); k < P.focus; k++) {
      f(p[k]);
    }
    f(p[P.focus]);
    f(p[P.contrast]);
    f(p[P.spread]);
    final a = _role(6), primary = _role(3), secondary = _role(4);
    final separation = math.min(hueDelta(a.hue, primary.hue).abs(), hueDelta(a.hue, secondary.hue).abs());
    final third = ((separation - 30) / 30).clamp(0.0, 1.0) *
        ((a.chroma - .035) / .05).clamp(0.0, 1.0);
    f(third.toDouble());
    for (var k = 7; k < _ProfileVals.n; k++) { f(_prof[k]); }
    f((debugMode ?? (lab.enabled ? lab.viewMode : 0)).toDouble());
  }

  /// Detached gallery renderer, with no published scene or audio subscription.
  FieldsEngine createPreviewEngine() {
    final preview = FieldsEngine();
    preview.dna = dna;
    preview.profile = profile;
    preview._prof.setAll(0, _prof);
    preview._setPalette(paletteNow, instant: true);
    preview.appearance.value = appearance.value;
    preview.time = time;
    return preview;
  }

  /// Call only on a detached preview engine.
  ui.Image renderSeedPreview(ui.FragmentProgram program, FieldKind family, int seed, int w, int h) {
    _p.setAll(0, makeState(family, dna, seed * 13));
    return renderImage(program, w, h, debugMode: 0);
  }

  /// Сила зерна фона (для отдельного прохода во всё разрешение)
  double get grainAmount => 0.22 * appearance.value.$2 * (lab.enabled ? (lab.grainOn ? lab.grain : 0.0) : 1.0);

  @visibleForTesting
  void debugJump() {
    _p.setAll(0, _target);
    _v.fillRange(0, P.count, 0);
    _pal.setAll(0, _lchOf(paletteTarget));
    _palV.fillRange(0, 21, 0);
    for (var i = 0; i < _prof.length; i++) {
      _prof[i] = _ProfileVals.of(profile)[i];
      _profV[i] = 0;
    }
  }

  @visibleForTesting
  void debugSetState(FieldKind k) {
    kind = k;
    _target = makeState(k, dna, _variant);
  }

  @visibleForTesting
  FieldParams get debugParams => _p;
}

/// Какой профиль у страницы
FieldProfile fieldProfileFor(String navKind) => switch (navKind) {
      'cinema' => FieldProfile.lyrics,
      'wrapped' => FieldProfile.wrapped,
      'accounts' || 'secret' => FieldProfile.settings,
      'album' => FieldProfile.album,
      'all' || 'wave' || 'new' || 'recent' || 'websection' => FieldProfile.home,
      _ => FieldProfile.library,
    };
