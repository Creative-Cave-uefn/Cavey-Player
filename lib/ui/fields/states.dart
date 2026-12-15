import 'dart:math' as math;
import 'dart:typed_data';

import 'palette.dart';

/// Шесть семейств состояний «Живого света». Это не картинки, а наборы параметров одного поля
/// (shaders/fields.frag): у всех одинаковое представление, поэтому любое переходит в любое интерполяцией.
enum FieldKind {
  terrain('Спектральный рельеф'),
  fold('Оптическая складка'),
  contact('Хроматический контакт'),
  voidField('Текучая пустота'),
  islands('Спектральные острова'),
  diffused('Рассеянная материя');

  final String label;
  const FieldKind(this.label);
}

/// Номера параметров в [FieldParams]
abstract final class P {
  /// Источник i: база i*8 — центр x, центр y, длина, ширина, угол, изгиб, вес, цвет
  static int src(int i) => i * 8;
  static const cx = 0, cy = 1, sx = 2, sy = 3, ang = 4, bend = 5, w = 6, mix = 7;
  static const voidX = 24, voidY = 25, voidR = 26, voidW = 27;
  static const warp = 28, warpFreq = 29, soft = 30, thr = 31;
  static const wide = 32, disp = 33, bands = 34, inner = 35;
  static const exposure = 36, negative = 37, contact = 38;
  static const lightX = 39, lightY = 40;
  static const seedX = 41, seedY = 42;
  // Four continuously interpolated curve controls per source:
  // influence, S-bend, width taper, one-sided spread.
  static int curve(int i) => 43 + i * 4;
  static const focus = 55, contrast = 56, spread = 57, motion = 58;
  static const count = 59;

  static bool isAngle(int i) => i < 24 && i % 8 == ang;
}

typedef FieldParams = Float64List;

/// Устойчивая «ДНК» трека и альбома: из неё — предпочтения состояний, масштаб, ориентация, асимметрия,
/// скорость и seed шума. Один и тот же трек всегда получает одну и ту же ДНК
class FieldDna {
  /// Seed альбома: общий характер материала у всех треков альбома
  final int album;

  /// Seed трека: своя композиция
  final int track;
  final double scale, orient, mirror, asym, speed, complexity;
  final double seedX, seedY;
  final Map<FieldKind, double> prefs;

  const FieldDna._({
    required this.album,
    required this.track,
    required this.scale,
    required this.orient,
    required this.mirror,
    required this.asym,
    required this.speed,
    required this.complexity,
    required this.seedX,
    required this.seedY,
    required this.prefs,
  });

  static int stableHash(String s) {
    // FNV-1a: одинаковый на всех запусках (String.hashCode в Dart не обязан быть стабильным)
    var h = 0x811C9DC5;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return h;
  }

  /// [art] — мягкое влияние обложки на геометрию; без обложки всё решает seed
  factory FieldDna.of({required String albumKey, required String trackKey, ArtworkInfo? art}) {
    final a = stableHash('album:$albumKey');
    final t = stableHash('track:$trackKey');
    final ra = math.Random(a);
    final rt = math.Random(t);
    // Альбом задаёт базу, трек — отклонение от неё
    final baseScale = 0.9 + ra.nextDouble() * 0.25;
    final baseOrient = (ra.nextDouble() - 0.5) * 1.2;
    final baseSpeed = 0.8 + ra.nextDouble() * 0.4;
    final detail = art?.detail ?? 0.4;
    final contrast = art?.contrast ?? 0.18;
    final light = art?.lightness ?? 0.4;
    final many = art == null ? 1 : art.weights.where((w) => w > 0.14).length;
    final sym = art?.symmetry ?? 0.5;

    final prefs = <FieldKind, double>{
      FieldKind.terrain: 0.8 + detail * 1.2,
      FieldKind.fold: 0.7 + contrast * 2.5,
      FieldKind.contact: 0.6 + (many >= 2 ? 0.8 : 0.0) + contrast * 1.5,
      FieldKind.voidField: 0.6 + (1 - light) * 1.0,
      FieldKind.islands: 0.5 + (many >= 3 ? 0.9 : 0.2) + detail * 0.6,
      FieldKind.diffused: 0.6 + (1 - detail) * 1.1,
    };
    // Альбом и трек слегка перемешивают предпочтения: у разных треков одного альбома разные любимые состояния
    for (final k in FieldKind.values) {
      prefs[k] = prefs[k]! * (0.75 + ra.nextDouble() * 0.5) * (0.6 + rt.nextDouble() * 0.8);
    }
    return FieldDna._(
      album: a,
      track: t,
      scale: baseScale * (0.92 + rt.nextDouble() * 0.16),
      orient: baseOrient + (rt.nextDouble() - 0.5) * 0.8,
      // Светлое на обложке справа — массы тянутся вправо (и наоборот)
      mirror: (art != null && art.brightX.abs() > 0.08) ? art.brightX.sign : (rt.nextBool() ? 1 : -1),
      asym: (1 - sym) * 0.6 + rt.nextDouble() * 0.4,
      speed: baseSpeed * (0.9 + rt.nextDouble() * 0.2),
      complexity: (0.3 + detail * 0.7).clamp(0.0, 1.0),
      seedX: rt.nextDouble() * 1.2,
      seedY: rt.nextDouble() * 1.2,
      prefs: prefs,
    );
  }

  static final neutral = FieldDna.of(albumKey: '', trackKey: '');

  /// Deterministic weighted lottery, rather than always selecting the maximum.
  /// Every family retains a non-zero chance; recent families are softly penalized.
  FieldKind choose(math.Random random, {List<FieldKind> recent = const [], bool calm = false}) {
    final weights = <FieldKind, double>{};
    for (final k in FieldKind.values) {
      // Flatten strong cover preferences, without discarding them.
      var weight = math.sqrt(math.max(0.01, prefs[k]!));
      if (calm && (k == FieldKind.voidField || k == FieldKind.diffused)) weight *= 1.15;
      for (var i = 0; i < recent.length && i < 4; i++) {
        if (recent[recent.length - 1 - i] == k) {
          weight *= [0.24, 0.55, 0.75, 0.9][i];
        }
      }
      weights[k] = weight;
    }
    var x = random.nextDouble() * weights.values.fold<double>(0, (a, b) => a + b);
    for (final entry in weights.entries) {
      x -= entry.value;
      if (x <= 0) return entry.key;
    }
    return FieldKind.values.last;
  }

  FieldKind get signature => choose(math.Random(track ^ album ^ 0x517cc1b7));
}

/// Генератор параметров состояния. [variant] — номер варианта (разные композиции одного семейства)
FieldParams makeState(FieldKind kind, FieldDna dna, int variant) {
  final r = math.Random(dna.track ^ (kind.index * 7919) ^ (variant * 104729));
  double j(double a) => (r.nextDouble() * 2 - 1) * a;
  final p = Float64List(P.count);
  final m = dna.mirror;
  final s = dna.scale;

  void src(int i, double cx, double cy, double sx, double sy, double ang, double bend, double w, double mix) {
    final b = P.src(i);
    p[b + P.cx] = cx * m;
    p[b + P.cy] = cy;
    p[b + P.sx] = sx * s;
    p[b + P.sy] = sy * s;
    p[b + P.ang] = (ang + dna.orient) * m;
    p[b + P.bend] = bend * m;
    p[b + P.w] = w;
    p[b + P.mix] = mix;
  }

  // Общие значения: каждое семейство меняет только своё
  p[P.voidX] = 0;
  p[P.voidY] = 0;
  p[P.voidR] = 0.3;
  p[P.voidW] = 0;
  p[P.warp] = 0.3;
  p[P.warpFreq] = 1.3;
  p[P.soft] = 0.12;
  p[P.thr] = 0.35;
  p[P.wide] = 0.5;
  p[P.disp] = 0.12;
  p[P.bands] = 2.0;
  p[P.inner] = 0.4;
  p[P.exposure] = 1.3;
  p[P.negative] = 0.12;
  p[P.contact] = 0.7;
  final la = -2.2 + j(0.6);
  p[P.lightX] = math.cos(la) * m;
  p[P.lightY] = math.sin(la);
  p[P.seedX] = dna.seedX;
  p[P.seedY] = dna.seedY;
  final asym = dna.asym;

  switch (kind) {
    case FieldKind.terrain:
      // Крупная масса с вложенными областями разной плотности + вторая, перетекающая в неё
      src(0, -0.12 + j(0.06), 0.06 + j(0.05), 0.5, 0.34, 0.5 + j(0.3), 0.25 + j(0.2), 1.05, 0);
      src(1, 0.16 + j(0.06), -0.1 + j(0.05), 0.36, 0.26, -0.3 + j(0.3), -0.3 + j(0.2), 0.75 + asym * 0.2, 1);
      src(2, 0.02 + j(0.08), 0.02 + j(0.06), 0.18, 0.12, j(1.5), 0.4, 0.45 + dna.complexity * 0.3, 0.4);
      p[P.warp] = 0.34 + j(0.05);
      p[P.warpFreq] = 1.35;
      p[P.soft] = 0.1;
      p[P.thr] = 0.3;
      p[P.bands] = 3.2 + dna.complexity * 1.2;
      p[P.inner] = 0.8;
      p[P.wide] = 0.45;
      p[P.disp] = 0.12;
      p[P.contact] = 0.5;
    case FieldKind.fold:
      // Одна вытянутая масса, сложенная дугой; вторая — её «изнанка» с обратным изгибом
      final ang = -0.45 + j(0.35);
      src(0, -0.02 + j(0.06), 0.02 + j(0.05), 0.72, 0.15, ang, 1.5 + j(0.3), 1.15, 0);
      src(1, 0.05 + j(0.05), -0.04 + j(0.04), 0.46, 0.2, ang + 0.25, -0.8 + j(0.3), 0.42, 0.85);
      src(2, 0, 0, 0.2, 0.2, 0, 0, 0, 0.5);
      p[P.warp] = 0.22;
      p[P.warpFreq] = 1.1;
      p[P.soft] = 0.16;
      p[P.thr] = 0.3;
      p[P.bands] = 1.4;
      p[P.inner] = 0.3;
      p[P.wide] = 0.75;
      p[P.disp] = 0.2;
      p[P.contact] = 0.9;
    case FieldKind.contact:
      // Две массы на грани касания: свет и дисперсия собираются в узкой точке контакта
      final gap = 0.205 + j(0.015);
      final tilt = j(0.25);
      src(0, -gap, tilt * -0.3 + j(0.03), 0.3, 0.28 + asym * 0.05, j(0.6), 0.15, 1.0, 0);
      src(1, gap, tilt * 0.3 + j(0.03), 0.28 + asym * 0.06, 0.3, j(0.6), -0.15, 1.0, 1);
      src(2, 0, 0, 0.12, 0.12, 0, 0, 0, 0.5);
      p[P.warp] = 0.2;
      p[P.warpFreq] = 1.2;
      p[P.soft] = 0.07;
      p[P.thr] = 0.5;
      p[P.bands] = 1.2;
      p[P.inner] = 0.25;
      p[P.wide] = 0.55;
      p[P.disp] = 0.45;
      p[P.contact] = 1.8;
    case FieldKind.voidField:
      // Большая тёмная область неправильной формы; цвет только по её краям
      src(0, j(0.08), 0.06 + j(0.05), 0.7, 0.4, j(0.4), 0.2, 1.05, 0);
      src(1, 0.3 + j(0.08), -0.22 + j(0.06), 0.35, 0.22, 0.7 + j(0.4), -0.4, 0.7, 1);
      src(2, -0.34 + j(0.06), 0.24 + j(0.05), 0.24, 0.16, j(1.0), 0.3, 0.45, 0.3);
      p[P.voidX] = 0.02 * m + j(0.06);
      p[P.voidY] = 0.02 + j(0.05);
      p[P.voidR] = 0.27 + j(0.04);
      p[P.voidW] = 0.95;
      p[P.warp] = 0.3;
      p[P.soft] = 0.13;
      p[P.thr] = 0.3;
      p[P.bands] = 2.0;
      p[P.inner] = 0.45;
      p[P.wide] = 0.32;
      p[P.negative] = 0.3;
      p[P.exposure] = 1.2;
      p[P.disp] = 0.15;
    case FieldKind.islands:
      // Две–три обособленные массы с ядрами и большими промежутками; одна может уходить за край
      src(0, -0.3 + j(0.05), -0.16 + j(0.05), 0.24, 0.17, j(1.2), 0.35, 1.0, 0);
      src(1, 0.24 + j(0.05), 0.2 + j(0.05), 0.27, 0.19, j(1.2), -0.3, 0.95, 1);
      src(2, 0.43 + j(0.04), -0.33 + j(0.04), 0.16, 0.12, j(1.2), 0.2, 0.35 + dna.complexity * 0.4, 0.5);
      p[P.warp] = 0.3;
      p[P.warpFreq] = 1.5;
      p[P.soft] = 0.09;
      p[P.thr] = 0.48;
      p[P.bands] = 2.6;
      p[P.inner] = 0.6;
      p[P.wide] = 0.3;
      p[P.negative] = 0.25;
      p[P.disp] = 0.16;
    case FieldKind.diffused:
      // Почти без границ: широкое неоднородное облако цвета, растворяющееся в темноте
      src(0, -0.12 + j(0.08), 0.06 + j(0.06), 0.55, 0.38, j(0.6), 0.15, 0.62, 0);
      src(1, 0.22 + j(0.08), -0.1 + j(0.06), 0.42, 0.3, j(0.6), -0.2, 0.48, 1);
      src(2, -0.02 + j(0.1), -0.2 + j(0.08), 0.3, 0.22, j(1.0), 0.1, 0.3, 0.5);
      p[P.warp] = 0.48;
      p[P.warpFreq] = 0.95;
      p[P.soft] = 0.34;
      p[P.thr] = 0.26;
      p[P.negative] = 0.2;
      p[P.bands] = 0.8;
      p[P.inner] = 0.15;
      p[P.wide] = 0.85;
      p[P.disp] = 0.05;
      p[P.contact] = 0.4;
      p[P.exposure] = 1.05;
  }
  // Layout selection is independent of family selection. Each layout remains
  // possible, with gentle family-specific preferences rather than hard locks.
  final layoutWeights = switch (kind) {
    FieldKind.terrain => [3.0, 2.0, 2.6, 1.4, 1.0, 1.0],
    FieldKind.fold => [1.0, 4.0, 2.0, 1.2, .7, .8],
    FieldKind.contact => [3.5, 1.2, 1.0, 1.0, 2.0, .8],
    FieldKind.voidField => [1.1, 1.5, 1.4, 4.0, 1.0, 1.3],
    FieldKind.islands => [2.3, .9, .8, 1.0, 4.0, .8],
    FieldKind.diffused => [1.2, 1.0, 1.6, 1.3, .9, 4.0],
  };
  var ticket = r.nextDouble() * layoutWeights.fold<double>(0, (a, b) => a + b);
  var layout = 0;
  while (layout < layoutWeights.length - 1 && ticket >= layoutWeights[layout]) {
    ticket -= layoutWeights[layout++];
  }
  void curve(int i, double influence, double twist, double taper, double spread) {
    final b = P.curve(i);
    p[b] = influence;
    p[b + 1] = twist;
    p[b + 2] = taper;
    p[b + 3] = spread;
  }
  p[P.focus] = switch (kind) {
    FieldKind.fold => .85, FieldKind.contact => .75, FieldKind.diffused => .15, _ => .45,
  };
  p[P.contrast] = .45;
  p[P.spread] = .35;
  p[P.motion] = r.nextDouble();
  switch (layout) {
    case 0: {
      // Preserve the familiar masses as one legitimate outcome.
      for (var i = 0; i < 3; i++) {
        curve(i, .08 + r.nextDouble() * .24, j(.15), .12, j(.25));
      }
      break;
    }
    case 1: {
      // Long open curve; independently varying secondary light is optional.
      final angle = j(1.35);
      src(0, j(.18), j(.16), .95 + r.nextDouble() * .48, .105 + r.nextDouble() * .10,
          angle, j(.65), 1.12, r.nextBool() ? 0 : 1);
      curve(0, .95, j(.95), .45 + r.nextDouble() * .45, j(.65));
      src(1, j(.18), j(.12), .68, .25, angle + j(.25), j(.25), r.nextDouble() * .24, .65);
      curve(1, .7, j(.35), .15, j(.5));
      p[P.src(2) + P.w] *= .12;
      p[P.voidW] *= .35;
      p[P.thr] = .23;
      p[P.soft] = .14;
      p[P.focus] = .72;
      p[P.spread] = .72;
      break;
    }
    case 2: {
      // Edge-anchored sheet / horizon: not a closed blob.
      final side = r.nextBool() ? 1.0 : -1.0;
      final angle = j(.48) + (r.nextBool() ? 0 : 1.15);
      src(0, j(.16), side * (.25 + j(.07)), 1.45, .16 + r.nextDouble() * .14,
          angle, j(.25), 1.0, r.nextBool() ? 0 : 1);
      curve(0, .98, j(.28), .15, side * .8);
      src(1, j(.28), side * .42, .85, .32, angle, j(.18), .12 + r.nextDouble() * .18, .75);
      curve(1, .7, j(.2), .1, side * .6);
      p[P.src(2) + P.w] *= .2;
      p[P.voidW] *= .25;
      p[P.thr] = .22;
      p[P.soft] = .17;
      p[P.focus] = .56;
      p[P.spread] = .8;
      break;
    }
    case 3: {
      // A soft negative field carves a continuous boundary out of a wide sheet.
      final angle = j(1.0);
      src(0, j(.12), j(.14), .85, .4, angle, j(.3), 1.05, 0);
      curve(0, .5, j(.45), .2, j(.6));
      src(1, j(.32), j(.26), .52, .26, angle + j(.5), j(.35), .2 + r.nextDouble() * .32, 1);
      curve(1, .35, j(.3), .2, j(.5));
      p[P.src(2) + P.w] *= .2;
      p[P.voidX] = j(.24);
      p[P.voidY] = j(.19);
      p[P.voidR] = .28 + r.nextDouble() * .17;
      p[P.voidW] = .88;
      p[P.thr] = .27;
      p[P.focus] = .52;
      p[P.spread] = .65;
      break;
    }
    case 4: {
      // Islands vary in scale, strength, location and aspect, not just rotation.
      final side = r.nextBool() ? 1.0 : -1.0;
      src(0, side * (.22 + j(.09)), .16 + j(.2), .43 + j(.10), .15 + r.nextDouble() * .1,
          j(1.3), j(.45), 1.05, 0);
      src(1, -side * (.35 + j(.1)), -.23 + j(.15), .16 + r.nextDouble() * .1, .10 + r.nextDouble() * .07,
          j(1.4), j(.35), .35 + r.nextDouble() * .38, 1);
      curve(0, .35 + r.nextDouble() * .35, j(.4), .3, j(.5));
      curve(1, .2, j(.2), .15, j(.3));
      p[P.src(2) + P.w] *= r.nextDouble() * .75;
      p[P.voidW] *= .35;
      p[P.focus] = .42;
      break;
    }
    case 5: {
      // A low-energy, very broad atmosphere is also a first-class composition.
      src(0, j(.3), (r.nextBool() ? 1 : -1) * (.28 + j(.1)), 1.05, .43,
          j(.8), j(.28), .64, 0);
      src(1, j(.35), j(.35), .63, .34, j(.8), j(.25), .2 + r.nextDouble() * .3, 1);
      curve(0, .48, j(.3), .12, j(.65));
      curve(1, .2, j(.15), .1, j(.4));
      p[P.src(2) + P.w] *= .2;
      p[P.voidW] *= .45;
      p[P.thr] = .22;
      p[P.soft] = .32;
      p[P.wide] = .8;
      p[P.focus] = .14;
      p[P.contrast] = .18;
      p[P.spread] = .85;
      break;
    }
  }
  return p;
}

double wrapPi(double a) {
  a = (a + math.pi) % (2 * math.pi);
  if (a < 0) a += 2 * math.pi;
  return a - math.pi;
}

const _perms = [
  [0, 1, 2],
  [0, 2, 1],
  [1, 0, 2],
  [1, 2, 0],
  [2, 0, 1],
  [2, 1, 0],
];

/// Готовит цель перехода к текущему состоянию: массы цели раздаются источникам так, чтобы путь был
/// кратчайшим (масса переезжает, а не исчезает в одном месте и появляется в другом). Источник, которому
/// в цели массы нет, гаснет на месте; новый источник появляется там, где будет (он пока невидим).
/// Углы приводятся к ближайшему обороту
FieldParams alignTarget(FieldParams cur, FieldParams target) {
  var best = _perms.first;
  var bestCost = double.infinity;
  for (final perm in _perms) {
    var cost = 0.0;
    for (var i = 0; i < 3; i++) {
      final a = P.src(i), b = P.src(perm[i]);
      final wa = cur[a + P.w], wb = target[b + P.w];
      final dx = cur[a + P.cx] - target[b + P.cx], dy = cur[a + P.cy] - target[b + P.cy];
      final shape = (cur[P.curve(i)] - target[P.curve(perm[i])]).abs();
      cost += ((dx * dx + dy * dy) + .04 * shape) * math.min(wa, wb) + (wa - wb).abs() * 0.05;
    }
    if (cost < bestCost) {
      bestCost = cost;
      best = perm;
    }
  }
  final out = Float64List.fromList(target);
  for (var i = 0; i < 3; i++) {
    final a = P.src(i), b = P.src(best[i]);
    for (var k = 0; k < 8; k++) {
      out[a + k] = target[b + k];
    }
    for (var k = 0; k < 4; k++) {
      out[P.curve(i) + k] = target[P.curve(best[i]) + k];
    }
    if (out[a + P.w] < 0.02) {
      // Гаснет на месте
      out[a + P.cx] = cur[a + P.cx];
      out[a + P.cy] = cur[a + P.cy];
      out[a + P.ang] = cur[a + P.ang];
    }
    out[a + P.ang] = cur[a + P.ang] + wrapPi(out[a + P.ang] - cur[a + P.ang]);
  }
  return out;
}

/// Невидимые источники текущего состояния сразу ставим туда, где они появятся — без скачка на экране
void placeHidden(FieldParams cur, FieldParams target) {
  for (var i = 0; i < 3; i++) {
    final a = P.src(i);
    if (cur[a + P.w] < 0.01 && target[a + P.w] > 0.02) {
      for (final k in [P.cx, P.cy, P.sx, P.sy, P.ang, P.bend, P.mix]) {
        cur[a + k] = target[a + k];
      }
    }
  }
}

FieldParams lerpParams(FieldParams a, FieldParams b, double t) {
  final out = Float64List(P.count);
  for (var i = 0; i < P.count; i++) {
    out[i] = a[i] + (b[i] - a[i]) * t;
  }
  return out;
}
