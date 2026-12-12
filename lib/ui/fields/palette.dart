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

  /// Средняя насыщенность (OKLab chroma), средняя и разброс светлоты
  final double chroma, lightness, contrast;

  /// Плотность деталей 0..1 (средний перепад между соседними точками)
  final double detail;

  /// Где на обложке светлое (центр тяжести яркости, -1..1) и насколько она симметрична 0..1
  final double brightX, brightY, symmetry;

  const ArtworkInfo({
    required this.clusters,
    required this.weights,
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
    'Чёрно-белая': synthetic([(Lab.lch(0.1, 0.0, 0), 0.5), (Lab.lch(0.9, 0.005, 90), 0.3), (Lab.lch(0.5, 0.0, 0), 0.2)]),
    'Почти чёрная': synthetic([(Lab.lch(0.06, 0.01, 260), 0.85), (Lab.lch(0.2, 0.03, 250), 0.15)], noise: 0.005),
    'Почти белая': synthetic([(Lab.lch(0.96, 0.008, 90), 0.85), (Lab.lch(0.8, 0.02, 60), 0.15)], noise: 0.005),
    'Зелёная моно': synthetic([(Lab.lch(0.5, 0.13, 140), 0.6), (Lab.lch(0.3, 0.08, 140), 0.4)]),
    'Красно-жёлтая': synthetic([(Lab.lch(0.55, 0.2, 25), 0.5), (Lab.lch(0.85, 0.16, 95), 0.3), (Lab.lch(0.15, 0.03, 25), 0.2)]),
    'Кислотная': synthetic([(Lab.lch(0.85, 0.2, 125), 0.4), (Lab.lch(0.6, 0.25, 330), 0.35), (Lab.lch(0.55, 0.15, 250), 0.25)]),
  };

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
    if (info.chroma < 0.028) {
      final tint = cl.reduce((x, y) => x.chroma > y.chroma ? x : y);
      final h = tint.chroma > 0.012 ? tint.hue : 260.0;
      // Почти белая обложка — светлее материя, почти чёрная — свет тише, но не пропадает
      final bright = info.lightness.clamp(0.15, 0.85);
      final p = Lab.lch(0.42 + 0.25 * bright, 0.018, h);
      final s = Lab.lch(0.32 + 0.2 * bright, 0.012, h + 20);
      final acc = Lab.lch(0.85, 0.035, h);
      return _build(p, s, acc, 0.35, neutral: true);
    }

    // Основной: самый весомый насыщенный кластер
    Lab primary = cl.first;
    for (final c in cl) {
      if (c.chroma > 0.045) {
        primary = c;
        break;
      }
    }
    // Второй: заметно другой оттенок; если обложка однотонная — соседний оттенок того же цвета
    Lab? second;
    for (final c in cl) {
      if (identical(c, primary) || c.chroma < 0.035) continue;
      if (hueDelta(primary.hue, c.hue).abs() > 28) {
        second = c;
        break;
      }
    }
    final mono = second == null;
    second ??= primary.withLch(h: primary.hue + (primary.hue > 180 ? -32 : 32), c: primary.chroma * 0.9);

    // Акцент: из обложки, если там есть третий яркий цвет, иначе — процедурно, рядом по кругу
    Lab? acc;
    for (final c in cl) {
      if (identical(c, primary) || identical(c, second) || c.chroma < 0.06) continue;
      if (hueDelta(primary.hue, c.hue).abs() > 40 && hueDelta(second.hue, c.hue).abs() > 30) {
        acc = c;
        break;
      }
    }
    acc ??= primary.withLch(h: primary.hue + (mono ? 55 : 120), c: math.max(primary.chroma, 0.1));
    final sat = (info.chroma / 0.09).clamp(0.6, 1.25);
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
    final p = primary.withLch(l: primary.l.clamp(0.52, 0.72), c: math.min(0.2, math.max(c * sat, c)));
    final s2 = second.withLch(l: second.l.clamp(0.5, 0.78), c: math.min(0.2, second.chroma * sat));
    return FieldPalette(
      Lab.lch(0.035, math.min(0.012, c * 0.15), shadowHue).inGamut(),
      Lab.lch(0.17, math.min(0.075, c * 0.6), shadowHue).inGamut(),
      Lab.lch(0.36, math.min(0.13, c * 0.85), warm ? h - 40 : h).inGamut(),
      p.inGamut(),
      s2.inGamut(),
      Lab.lch(0.93, math.min(0.05, c * 0.35), h).inGamut(),
      // У нейтральной палитры акцент тоже почти бесцветный — чёрно-белая обложка не становится радугой
      accent.withLch(l: accent.l.clamp(0.62, 0.84), c: neutral ? math.min(0.04, accent.chroma) : math.min(0.19, math.max(0.09, accent.chroma))).inGamut(),
    );
  }

  @override
  String toString() => 'FieldPalette(primary $primary, secondary $secondary, accent $accent)';
}
