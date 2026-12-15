import 'dart:math' as math;
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'oklab.dart';

/// Что фон «Живой свет» знает об обложке: цветовые кластеры и мягкие подсказки для композиции.
/// Считается один раз на картинку (см. [ArtworkInfo.of]) — не на каждом кадре.
class ArtworkInfo {
  /// Значимые цветовые кластеры в OKLab, по убыванию веса (площадь × заметность)
  final List<Lab> clusters;
  final List<double> weights;
  /// Perceptually prominent, observed chromatic swatches, in score order.
  final List<Lab> accents;

  /// Средняя насыщенность (OKLab chroma), средняя и разброс светлоты
  final double chroma, lightness, contrast;

  /// Плотность деталей 0..1 (средний перепад между соседними точками)
  final double detail;

  /// Где на обложке светлое (центр тяжести яркости, -1..1) и насколько она симметрична 0..1
  final double brightX, brightY, symmetry;

  const ArtworkInfo({
    required this.clusters,
    required this.weights,
    this.accents = const [],
    required this.chroma,
    required this.lightness,
    required this.contrast,
    required this.detail,
    required this.brightX,
    required this.brightY,
    required this.symmetry,
  });

  static final Expando<ArtworkInfo> _cache = Expando();

  static Future<ArtworkInfo?> of(ui.Image img) async {
    final known = _cache[img];
    if (known != null) return known;
    try {
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return null;
      final w = img.width, h = img.height;
      final info = await Isolate.run(() => fromPixels(data, w, h));
      _cache[img] = info;
      return info;
    } catch (_) {
      return null;
    }
  }

  /// Пиксели RGBA → сетка 32×32 → кластеры k-means в OKLab
  static ArtworkInfo fromPixels(ByteData data, int w, int h) {
    const n = 32;
    final grid = List<Lab>.filled(n * n, const Lab(0, 0, 0));
    for (var gy = 0; gy < n; gy++) {
      for (var gx = 0; gx < n; gx++) {
        // Среднее по клетке — в линейном свете
        final x0 = gx * w ~/ n, x1 = math.max(x0 + 1, (gx + 1) * w ~/ n);
        final y0 = gy * h ~/ n, y1 = math.max(y0 + 1, (gy + 1) * h ~/ n);
        var r = 0.0, g = 0.0, b = 0.0, cnt = 0;
        final sx = math.max(1, (x1 - x0) ~/ 4), sy = math.max(1, (y1 - y0) ~/ 4);
        for (var y = y0; y < y1; y += sy) {
          for (var x = x0; x < x1; x += sx) {
            final o = (y * w + x) * 4;
            r += srgbToLinear(data.getUint8(o) / 255);
            g += srgbToLinear(data.getUint8(o + 1) / 255);
            b += srgbToLinear(data.getUint8(o + 2) / 255);
            cnt++;
          }
        }
        grid[gy * n + gx] = Lab.fromLinear(r / cnt, g / cnt, b / cnt);
      }
    }
    return fromGrid(grid, n);
  }

  /// Синтетическая обложка из долей цветов — для лаборатории и тестов
  static ArtworkInfo synthetic(List<(Lab, double)> parts, {double noise = 0.02}) {
    const n = 32;
    final grid = <Lab>[];
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final t = (x + y * 0.6) / (n * 1.6);
        var acc = 0.0;
        var pick = parts.first.$1;
        for (final (c, w) in parts) {
          acc += w;
          if (t <= acc) {
            pick = c;
            break;
          }
        }
        final j = ((x * 7 + y * 13) % 5 - 2) * noise;
        grid.add(Lab(pick.l + j, pick.a, pick.b));
      }
    }
    return fromGrid(grid, n);
  }

  /// Тестовые обложки: разные случаи палитры
  static final Map<String, ArtworkInfo?> samples = {
    'Без обложки': null,
    'Оранжевый и бирюза': synthetic([(Lab.lch(0.7, 0.17, 55), 0.5), (Lab.lch(0.6, 0.12, 200), 0.35), (Lab.lch(0.2, 0.02, 250), 0.15)]),
    'Розово-фиолетовая': synthetic([(Lab.lch(0.55, 0.18, 330), 0.45), (Lab.lch(0.45, 0.16, 290), 0.4), (Lab.lch(0.85, 0.05, 330), 0.15)]),
    'Синий и розовый на чёрном': synthetic([
      (Lab.fromLinear(srgbToLinear(.08), srgbToLinear(.20), srgbToLinear(.93)), .19),
      (Lab.fromLinear(srgbToLinear(.94), srgbToLinear(.10), srgbToLinear(.54)), .23),
      (const Lab(.09, 0, 0), .58),
    ], noise: .005),
    'Чёрно-белая': synthetic([(Lab.lch(0.1, 0.0, 0), 0.5), (Lab.lch(0.9, 0.005, 90), 0.3), (Lab.lch(0.5, 0.0, 0), 0.2)]),
    'Почти чёрная': synthetic([(Lab.lch(0.06, 0.01, 260), 0.85), (Lab.lch(0.2, 0.03, 250), 0.15)], noise: 0.005),
    'Почти белая': synthetic([(Lab.lch(0.96, 0.008, 90), 0.85), (Lab.lch(0.8, 0.02, 60), 0.15)], noise: 0.005),
    'Зелёная моно': synthetic([(Lab.lch(0.5, 0.13, 140), 0.6), (Lab.lch(0.3, 0.08, 140), 0.4)]),
    'Красно-жёлтая': synthetic([(Lab.lch(0.55, 0.2, 25), 0.5), (Lab.lch(0.85, 0.16, 95), 0.3), (Lab.lch(0.15, 0.03, 25), 0.2)]),
    'Кислотная': synthetic([(Lab.lch(0.85, 0.2, 125), 0.4), (Lab.lch(0.6, 0.25, 330), 0.35), (Lab.lch(0.55, 0.15, 250), 0.25)]),
  };

  /// Lightweight prominence heuristic: support, chroma and local/global contrast.
  /// Inspired by Lin & Hanrahan (2013) and Jahanian et al. (2015);
  /// not a reproduction of their learned models or saliency algorithms.
  static List<Lab> _accentFamilies(List<Lab> grid, int n) {
    const bins = 36;
    final scores = List<double>.filled(bins, 0);
    final weighted = List<double>.filled(grid.length, 0);
    final hues = [for (final c in grid) c.hue];
    var ml = 0.0, ma = 0.0, mb = 0.0;
    for (final c in grid) { ml += c.l; ma += c.a; mb += c.b; }
    final mean = Lab(ml / grid.length, ma / grid.length, mb / grid.length);
    for (var i = 0; i < grid.length; i++) {
      final c = grid[i];
      if (c.chroma < .045 || c.l < .13 || c.l > .98) continue;
      final x = i % n, y = i ~/ n;
      var contrast = 0.0, agreement = 0.0;
      var count = 0;
      for (final (dx, dy) in const [(2,0),(-2,0),(0,2),(0,-2)]) {
        final xx = x + dx, yy = y + dy;
        if (xx < 0 || xx >= n || yy < 0 || yy >= n) continue;
        final j = yy * n + xx;
        contrast += c.distance(grid[j]);
        if (grid[j].chroma > .035 && hueDelta(hues[i], hues[j]).abs() < 25) agreement++;
        count++;
      }
      final local = count == 0 ? 0.0 : contrast / count;
      final coherence = count == 0 ? 1.0 : .55 + .45 * agreement / count;
      final w = c.chroma * (.55 + .45 * c.l) * coherence
          * (1 + 1.8 * local.clamp(0.0, .5) + .8 * c.distance(mean).clamp(0.0, .5));
      weighted[i] = w;
      final bin = (hues[i] / 10).floor() % bins;
      scores[bin] += w;
    }
    final order = List<int>.generate(bins, (i) => i)
      ..sort((a,b) => scores[b].compareTo(scores[a]));
    final total = scores.fold<double>(0, (a,b) => a+b);
    if (total <= 0) return const [];
    final out = <Lab>[];
    for (final bin in order) {
      if (scores[bin] <= 0) break;
      double w = 0, l = 0, a = 0, b = 0;
      var area = 0;
      final h = bin * 10 + 5.0;
      for (var i = 0; i < grid.length; i++) {
        final v = weighted[i];
        if (v == 0 || hueDelta(h, hues[i]).abs() > 15) continue;
        final c = grid[i];
        area++; w += v; l += c.l * v; a += c.a * v; b += c.b * v;
      }
      if (area < math.max(3, grid.length * .008) || w < total * .025) continue;
      final centroid = Lab(l / w, a / w, b / w);
      if (out.any((c) => hueDelta(c.hue, centroid.hue).abs() < 33)) continue;
      // Use a representative observed swatch, not a new average hue.
      Lab? representative;
      var distance = double.infinity;
      for (var i = 0; i < grid.length; i++) {
        if (weighted[i] == 0 || hueDelta(h, hues[i]).abs() > 15) continue;
        final d = grid[i].distance(centroid);
        if (d < distance) { representative = grid[i]; distance = d; }
      }
      if (representative != null) out.add(representative);
      if (out.length == 4) break;
    }
    return out;
  }

  static ArtworkInfo fromGrid(List<Lab> grid, int n) {
    // Общие характеристики
    var sumL = 0.0, sumL2 = 0.0, sumC = 0.0, det = 0.0, bx = 0.0, by = 0.0, bw = 0.0, asym = 0.0;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final c = grid[y * n + x];
        sumL += c.l;
        sumL2 += c.l * c.l;
        sumC += c.chroma;
        if (x + 1 < n) det += c.distance(grid[y * n + x + 1]);
        if (y + 1 < n) det += c.distance(grid[(y + 1) * n + x]);
        final wgt = math.pow(c.l, 3).toDouble();
        bx += wgt * (x / (n - 1) * 2 - 1);
        by += wgt * (y / (n - 1) * 2 - 1);
        bw += wgt;
        if (x < n ~/ 2) asym += (c.l - grid[y * n + (n - 1 - x)].l).abs();
      }
    }
    final count = n * n;
    final meanL = sumL / count;
    final contrast = math.sqrt(math.max(0, sumL2 / count - meanL * meanL));
    final detail = (det / (2 * n * (n - 1)) / 0.12).clamp(0.0, 1.0);
    final symmetry = (1 - asym / (count / 2) / 0.25).clamp(0.0, 1.0);

    // k-means на 6 кластеров; заметные (насыщенные) точки весят больше серых
    const k = 6;
    final rnd = math.Random(17);
    final centers = <Lab>[for (var i = 0; i < k; i++) grid[rnd.nextInt(count)]];
    final assign = List<int>.filled(count, 0);
    for (var it = 0; it < 8; it++) {
      for (var i = 0; i < count; i++) {
        var best = 0;
        var bd = double.infinity;
        for (var j = 0; j < k; j++) {
          final d = grid[i].distance(centers[j]);
          if (d < bd) {
            bd = d;
            best = j;
          }
        }
        assign[i] = best;
      }
      for (var j = 0; j < k; j++) {
        var l = 0.0, a = 0.0, b = 0.0, wsum = 0.0;
        for (var i = 0; i < count; i++) {
          if (assign[i] != j) continue;
          final c = grid[i];
          final wgt = 0.3 + c.chroma * 6;
          l += c.l * wgt;
          a += c.a * wgt;
          b += c.b * wgt;
          wsum += wgt;
        }
        if (wsum > 0) centers[j] = Lab(l / wsum, a / wsum, b / wsum);
      }
    }
    final weight = List<double>.filled(k, 0);
    for (var i = 0; i < count; i++) {
      final c = grid[i];
      // Площадь × заметность: насыщенное и не слишком тёмное важнее
      weight[assign[i]] += (0.25 + c.chroma * 5) * (0.35 + math.min(c.l, 0.8));
    }
    final order = List<int>.generate(k, (i) => i)..sort((x, y) => weight[y].compareTo(weight[x]));
    final total = weight.fold<double>(0, (s, v) => s + v);
    final clusters = <Lab>[];
    final weights = <double>[];
    for (final j in order) {
      if (weight[j] / total < 0.04) continue;
      // Почти одинаковые кластеры сливаем
      if (clusters.any((c) => c.distance(centers[j]) < 0.06)) continue;
      clusters.add(centers[j]);
      weights.add(weight[j] / total);
    }
    return ArtworkInfo(
      accents: _accentFamilies(grid, n),
      clusters: clusters,
      weights: weights,
      chroma: sumC / count,
      lightness: meanL,
      contrast: contrast,
      detail: detail,
      brightX: bw > 0 ? bx / bw : 0,
      brightY: bw > 0 ? by / bw : 0,
      symmetry: symmetry,
    );
  }
}

/// Семантическая палитра фона. Цвета хранятся в OKLab: в нём палитры и смешиваются при смене трека
class FieldPalette {
  final Lab base, shadow, ambient, primary, secondary, highlight, accent;
  const FieldPalette(this.base, this.shadow, this.ambient, this.primary, this.secondary, this.highlight, this.accent);

  List<Lab> get roles => [base, shadow, ambient, primary, secondary, highlight, accent];

  static FieldPalette fromRoles(List<Lab> r) => FieldPalette(r[0], r[1], r[2], r[3], r[4], r[5], r[6]);

  static FieldPalette lerp(FieldPalette a, FieldPalette b, double t) {
    final ra = a.roles, rb = b.roles;
    return fromRoles([for (var i = 0; i < 7; i++) Lab.lerp(ra[i], rb[i], t)]);
  }

  /// Фирменная палитра Cavey — когда обложки нет: глубокий синий с фиолетовым и тёплым акцентом
  static final brand = _build(Lab.lch(0.56, 0.15, 285), Lab.lch(0.6, 0.13, 250), Lab.lch(0.82, 0.14, 85), 1);

  /// Палитра по обложке. Основной цвет узнаваемо из обложки; остальные роли достраиваются вокруг него
  static FieldPalette fromArtwork(ArtworkInfo? info) {
    if (info == null || info.clusters.isEmpty) return brand;
    final cl = info.clusters;

    // Чёрно-белая или почти бесцветная обложка: нейтральная эстетика, лёгкий оттенок самой обложки
    if (info.chroma < 0.028 && info.accents.isEmpty) {
      final tint = cl.reduce((x, y) => x.chroma > y.chroma ? x : y);
      final h = tint.chroma > 0.012 ? tint.hue : 260.0;
      // Почти белая обложка — светлее материя, почти чёрная — свет тише, но не пропадает
      final bright = info.lightness.clamp(0.15, 0.85);
      final p = Lab.lch(0.42 + 0.25 * bright, 0.018, h);
      final s = Lab.lch(0.32 + 0.2 * bright, 0.012, h + 20);
      final acc = Lab.lch(0.85, 0.035, h);
      return _build(p, s, acc, 0.35, neutral: true);
    }

    final candidates = info.accents.isNotEmpty ? info.accents : cl;
    Lab primary = candidates.first;
    for (final c in candidates) {
      if (c.chroma > .045) { primary = c; break; }
    }
    Lab? second;
    double best = -1;
    for (var i = 0; i < candidates.length; i++) {
      final c = candidates[i];
      final separation = hueDelta(primary.hue, c.hue).abs();
      if (c.chroma < .035 || separation < 34) continue;
      final rank = 1.0 / (1.0 + .18 * i);
      final score = rank * c.chroma * (.55 + .45 * math.min(1.0, separation / 100));
      if (score > best) { best = score; second = c; }
    }
    // Monochrome covers stay monochrome. No invented purple/complementary accent.
    second ??= primary.withLch(l: (primary.l + .07).clamp(0.0, 1.0), c: primary.chroma * .82);
    Lab? acc;
    for (final c in candidates) {
      if (c.chroma < .06) continue;
      if (hueDelta(primary.hue, c.hue).abs() > 40 && hueDelta(second.hue, c.hue).abs() > 36) {
        acc = c; break;
      }
    }
    acc ??= second.withLch(l: math.max(.68, second.l));
    // Black pixels are negative space, not evidence that a salient hue is dull.
    final accentChroma = (primary.chroma + second.chroma) * 0.5;
    final sat = (math.max(info.chroma, accentChroma * 0.62) / 0.09).clamp(0.85, 1.25);
    return _build(primary, second, acc, sat);
  }

  /// Роли вокруг основного и второго цвета. [sat] — насколько сочной делать материю
  static FieldPalette _build(Lab primary, Lab second, Lab accent, double sat, {bool neutral = false}) {
    final h = primary.hue;
    // Тень: тот же оттенок, но тёмный. Тёплые (оранжевые, жёлтые) оттенки в темноте становятся
    // коричневыми — уводим тень к красно-пурпурному, где темнота остаётся цветной
    final warm = h > 35 && h < 110;
    final shadowHue = warm ? h - 35 : h;
    final c = primary.chroma;
    // Saturated blue/red covers often sit at a much lower lightness than
    // pastel colors. Raising all anchors to the same L sacrifices chroma
    // during gamut mapping. Prefer observed cover L for chromatic anchors.
    Lab material(Lab source, {required bool secondary}) {
      if (neutral) {
        return source.withLch(
          l: source.l.clamp(secondary ? .50 : .52, secondary ? .78 : .72),
          c: secondary ? source.chroma * sat : source.chroma,
        ).inGamut();
      }
      final chroma = source.chroma;
      final vivid = ((chroma - .045) / .12).clamp(0.0, 1.0);
      final minL = (secondary ? .50 : .52) - .16 * vivid;
      final maxL = (secondary ? .78 : .72) - .025 * vivid;
      final targetL = source.l.clamp(minL, maxL);
      final targetC = math.min(.28, chroma * math.max(1.0, math.min(1.15, sat)));
      final mapped = Lab.lch(targetL, targetC, source.hue).inGamut();
      if (mapped.chroma < chroma * .88 && chroma > .08) {
        final observed = Lab.lch(source.l.clamp(.27, .85), targetC, source.hue).inGamut();
        if (observed.chroma > mapped.chroma) return observed;
      }
      return mapped;
    }
    final p = material(primary, secondary: false);
    final s2 = material(second, secondary: true);
    return FieldPalette(
      Lab.lch(0.035, math.min(0.012, c * 0.15), shadowHue).inGamut(),
      Lab.lch(0.17, math.min(0.075, c * 0.6), shadowHue).inGamut(),
      Lab.lch(0.36, math.min(0.13, c * 0.85), warm ? h - 40 : h).inGamut(),
      p.inGamut(),
      s2.inGamut(),
      Lab.lch(neutral ? .93 : .79, neutral ? math.min(.05, c * .35) : math.min(.17, c * .8), h).inGamut(),
      // У нейтральной палитры акцент тоже почти бесцветный — чёрно-белая обложка не становится радугой
      accent.withLch(l: accent.l.clamp(0.62, 0.84), c: neutral ? math.min(0.04, accent.chroma) : math.min(0.19, math.max(0.09, accent.chroma))).inGamut(),
    );
  }

  @override
  String toString() => 'FieldPalette(primary $primary, secondary $secondary, accent $accent)';
}
