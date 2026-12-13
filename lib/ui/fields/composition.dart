import 'dart:math' as math;
import 'dart:typed_data';

import 'states.dart';

/// Small, cheap approximation of the unwarped optical field. This is a
/// composition metric, not a rendered image or an exact shader simulation.
class CompositionFingerprint {
  static const cols = 24, rows = 14;
  final Float32List density;
  final double coverage, centerX, centerY;
  final int components;
  CompositionFingerprint._(this.density, this.coverage, this.centerX, this.centerY, this.components);

  factory CompositionFingerprint.of(FieldParams p, {double aspect = 16 / 9}) {
    final data = Float32List(cols * rows);
    final angles = [for (var i = 0; i < 3; i++) p[P.src(i) + P.ang]];
    final cosines = angles.map(math.cos).toList();
    final sines = angles.map(math.sin).toList();
    var sum = 0.0, mx = 0.0, my = 0.0;
    var filled = 0;
    for (var y = 0; y < rows; y++) {
      for (var x = 0; x < cols; x++) {
        final px = ((x + .5) / cols - .5) * aspect;
        final py = (y + .5) / rows - .5;
        var d = 0.0;
        for (var i = 0; i < 3; i++) {
          final b = P.src(i), k = P.curve(i);
          final weight = p[b + P.w];
          if (weight < .001) continue;
          final dx = px - p[b + P.cx] * aspect, dy = py - p[b + P.cy];
          final sx = math.max(.002, p[b + P.sx]), sy = math.max(.002, p[b + P.sy]);
          final xx = (cosines[i] * dx + sines[i] * dy) / sx;
          final yy = -sines[i] * dx + cosines[i] * dy;
          final xx2 = xx * xx;
          final influence = p[k];
          final center = sx * (p[b + P.bend] * xx2 + p[k+1] * xx * xx2 / (1 + xx2));
          final slope = 2 * p[b + P.bend] * xx + p[k+1] * xx2 * (3+xx2) / ((1+xx2)*(1+xx2));
          final residual = yy - center;
          final normal = 1 - influence + influence / math.sqrt(1 + slope*slope);
          final taper = 1 + p[k+2] * (-.55 + 1.15*xx2/(1+xx2));
          final side = 1 + p[k+3] * .65 * residual/(residual.abs()+sy);
          final cross = residual * normal / (sy * taper * side);
          final longitudinal = xx2 * (1 - influence) + xx2*xx2*influence*.35;
          d += weight * math.exp(-longitudinal-cross*cross);
        }
        final vx = px - p[P.voidX]*aspect, vy = py-p[P.voidY];
        final vr = math.max(.01, p[P.voidR]);
        d *= 1 - p[P.voidW]*math.exp(-(vx*vx+vy*vy)/(vr*vr));
        final value = (d / (d + math.max(.08, p[P.thr]))).clamp(0.0,1.0).toDouble();
        data[y*cols+x] = value;
        if (value > .52) filled++;
        sum += value;
        mx += value*(x+.5)/cols;
        my += value*(y+.5)/rows;
      }
    }
    // Count connected foreground regions, ignoring tiny isolated cells.
    final seen = Uint8List(data.length);
    final queue = <int>[];
    var components = 0;
    for (var i = 0; i < data.length; i++) {
      if (seen[i] != 0 || data[i] <= .52) continue;
      seen[i] = 1;
      queue..clear()..add(i);
      for (var j = 0; j < queue.length; j++) {
        final cell = queue[j], x = cell % cols, y = cell ~/ cols;
        void add(int next) {
          if (seen[next] == 0 && data[next] > .52) {
            seen[next] = 1;
            queue.add(next);
          }
        }
        if (x > 0) add(cell-1);
        if (x < cols-1) add(cell+1);
        if (y > 0) add(cell-cols);
        if (y < rows-1) add(cell+cols);
      }
      if (queue.length >= 3) components++;
    }
    return CompositionFingerprint._(data, filled/data.length,
        sum > 0 ? mx/sum : .5, sum > 0 ? my/sum : .5, components);
  }

  double distance(CompositionFingerprint other) {
    var pixel = 0.0;
    for (var i = 0; i < density.length; i++) {
      pixel += (density[i] - other.density[i]).abs();
    }
    return pixel/density.length + .18*(coverage-other.coverage).abs() +
        .08*((centerX-other.centerX).abs()+(centerY-other.centerY).abs()) +
        .04*math.min(3, (components-other.components).abs());
  }
}

/// Every candidate retains a chance. Novelty is a soft preference; no fixed
/// layout, forced rotation, or rejection of an otherwise valid composition.
(FieldParams, CompositionFingerprint) chooseComposition(FieldKind kind, FieldDna dna,
    int variant, List<CompositionFingerprint> recent, {double aspect = 16 / 9}) {
  final rng = math.Random(dna.track ^ dna.album ^ (variant * 65537) ^ (kind.index * 7919));
  final candidates = <(FieldParams, CompositionFingerprint, double)>[];
  var total = 0.0;
  for (var i = 0; i < 4; i++) {
    final p = makeState(kind, dna, variant * 4 + i);
    final f = CompositionFingerprint.of(p, aspect: aspect);
    var novelty = 1.0;
    for (final prev in recent) {
      novelty = math.min(novelty, (f.distance(prev)*5).clamp(0.0,1.0).toDouble());
    }
    // Softly discourage near-empty or near-full screens. Never reject a candidate.
    final coverage = f.coverage;
    final suitability = coverage < .045 || coverage > .76 ? .55 : 1.0;
    final weight = (.20 + .80*novelty)*suitability;
    candidates.add((p,f,weight));
    total += weight;
  }
  var ticket = rng.nextDouble()*total;
  for (final (p,f,w) in candidates) {
    ticket -= w;
    if (ticket <= 0) return (p,f);
  }
  return (candidates.last.$1,candidates.last.$2);
}
