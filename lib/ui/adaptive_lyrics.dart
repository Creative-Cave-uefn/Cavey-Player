import 'dart:math' as math;
import 'package:characters/characters.dart';
import '../core/lyrics.dart';

/// Visual parameters are independent of provider timestamps.
class AdaptiveLyricsTuning {
  static const specs = <String, (String, double, double, double, double)>{
    'minMs': ('Минимум для акцента, мс', 300, 2400, 1000, 50),
    'fullMs': ('Полная сила, мс', 500, 5000, 2000, 100),
    'minLetters': ('Минимум букв', 1, 12, 2, 1),
    'maxLetters': ('Максимум букв', 2, 20, 7, 1),
    'scale': ('Макс. увеличение букв, %', 0, 35, 14, 1),
    'glow': ('Сила свечения, %', 0, 100, 50, 5),
    'lift': ('Подъём букв, % высоты шрифта', 0, 20, 6, 1),
    'stagger': ('Задержка волны, % слова', 0, 100, 40, 5),
    'staggerMax': ('Макс. задержка буквы, мс', 0, 600, 400, 25),
    'release': ('Затухание после пения, мс', 0, 2000, 450, 50),
    'edge': ('Мягкость градиента, % шрифта', 5, 100, 50, 5),
    'gap': ('Минимум паузы, сек', 1, 12, 3, 0.5),
    'spring': ('Жёсткость пружины', 2, 12, 6, 0.5),
  };
  final Map<String, double> values;
  final bool mergeSyllables, keepPace, animateBackground;
  const AdaptiveLyricsTuning({this.values = const {}, this.mergeSyllables = true,
    this.keepPace = true, this.animateBackground = false});
  double get(String key) {
    final s = specs[key]!;
    final value = values[key] ?? s.$4;
    return value.isFinite ? value.clamp(s.$2, s.$3).toDouble() : s.$4;
  }
  double get minMs => get('minMs');
  double get fullMs => math.max(minMs + 1, get('fullMs'));
  double get release => get('release');
  bool eligible(int count, double duration, bool background) =>
    (!background || animateBackground) && count >= get('minLetters') &&
    count <= math.max(get('minLetters'), get('maxLetters')) && duration >= minMs;
  double strength(double duration) => ((duration - minMs) / (fullMs - minMs)).clamp(0.0, 1.0).toDouble();
  AdaptiveLyricsTuning copyWith({String? key, double? value, bool? mergeSyllables,
    bool? keepPace, bool? animateBackground}) => AdaptiveLyricsTuning(
      values: key == null || value == null ? values : {...values, key: value},
      mergeSyllables: mergeSyllables ?? this.mergeSyllables,
      keepPace: keepPace ?? this.keepPace,
      animateBackground: animateBackground ?? this.animateBackground);
  factory AdaptiveLyricsTuning.read(Map<String, String> view) => AdaptiveLyricsTuning(
    values: {for (final k in specs.keys) if (double.tryParse(view['lyrics.adaptive.' + k] ?? '') != null)
      k: double.parse(view['lyrics.adaptive.' + k]!)},
    mergeSyllables: view['lyrics.adaptive.merge'] != '0',
    keepPace: view['lyrics.adaptive.pace'] != '0',
    animateBackground: view['lyrics.adaptive.background'] == '1');
  void write(Map<String, String> view) {
    for (final k in specs.keys) { view['lyrics.adaptive.' + k] = get(k).toString(); }
    view['lyrics.adaptive.merge'] = mergeSyllables ? '1' : '0';
    view['lyrics.adaptive.pace'] = keepPace ? '1' : '0';
    view['lyrics.adaptive.background'] = animateBackground ? '1' : '0';
  }
  String get signature => [specs.keys.map(get).join(','), mergeSyllables, keepPace, animateBackground].join('/');
}

class AdaptiveGlyph {
  final int from, to, segment, ordinal, count, localOrdinal, localCount;
  final Duration start, end, groupStart, groupEnd;
  const AdaptiveGlyph(this.from, this.to, this.segment, this.ordinal, this.count,
    this.localOrdinal, this.localCount, this.start, this.end, this.groupStart, this.groupEnd);
  double get groupMs => (groupEnd - groupStart).inMilliseconds.toDouble();
  double fillAt(Duration pos) {
    final duration = (end - start).inMicroseconds;
    if (duration <= 0) return pos >= start ? 1 : 0;
    final progress = (pos - start).inMicroseconds / duration;
    return (progress * localCount - localOrdinal).clamp(0.0, 1.0).toDouble();
  }
  double envelopeAt(Duration pos, AdaptiveLyricsTuning tuning) {
    final duration = groupMs;
    final step = math.min(tuning.get('staggerMax'), duration * tuning.get('stagger') / 100 / count);
    final native = tuning.keepPace
        ? math.max(0, (start - groupStart).inMilliseconds).toDouble() : 0.0;
    final onset = math.max(native, ordinal * step);
    final elapsed = (pos - groupStart).inMicroseconds / 1000 - onset;
    if (elapsed < 0) return 0;
    final rise = math.max(80.0, math.min(1000.0, duration / count * 1.6));
    final after = (pos - groupEnd).inMicroseconds / 1000;
    if (after > 0 && (tuning.release <= 0 || after >= tuning.release)) return 0;
    final up = (elapsed / rise).clamp(0.0, 1.0).toDouble();
    final spring = tuning.get('spring');
    final response = (1 - (1 + spring * up) * math.exp(-spring * up)) /
        (1 - (1 + spring) * math.exp(-spring));
    final down = after <= 0 ? 0.0 : (after / tuning.release).clamp(0.0, 1.0).toDouble();
    final tail = 1 - down * down * (3 - 2 * down);
    return (response * tail).clamp(0.0, 1.0).toDouble();
  }
}

/// Grapheme groups retain original segment timing. Unsupported shaping and
/// incomplete timing use the ordinary karaoke renderer.
Map<int, List<AdaptiveGlyph>> planAdaptiveGlyphs(String text, List<KWord> words,
    AdaptiveLyricsTuning tuning, {bool background = false}) {
  final result = <int, List<AdaptiveGlyph>>{};
  final ranges = <(int, int)>[];
  if (tuning.mergeSyllables) {
    for (final m in RegExp(r'\S+').allMatches(text)) { ranges.add((m.start, m.end)); }
  } else {
    for (final w in words) {
      final a = w.from.clamp(0, text.length), b = w.to.clamp(a, text.length);
      final raw = text.substring(a, b);
      final lead = raw.length - raw.trimLeft().length;
      if (raw.trim().isNotEmpty) ranges.add((a + lead, a + lead + raw.trim().length));
    }
  }
  for (final range in ranges) {
    final (from, to) = range;
    final raw = text.substring(from, to);
    if (RegExp(r'[\u0590-\u08ff\ufb1d-\ufeff]').hasMatch(raw)) continue;
    final parts = <(int, int, int)>[];
    var offset = from;
    var valid = true;
    for (final grapheme in raw.characters) {
      final next = offset + grapheme.length;
      final k = words.indexWhere((w) => w.from <= offset && w.to >= next && w.end > w.start);
      if (k < 0) { valid = false; break; }
      final w = words[k];
      if ((w.from < from && text.substring(w.from.clamp(0, from), from).trim().isNotEmpty) ||
          (w.to > to && text.substring(to, w.to.clamp(to, text.length)).trim().isNotEmpty)) {
        valid = false; break;
      }
      parts.add((offset, next, k));
      offset = next;
    }
    if (!valid || parts.isEmpty) continue;
    final start = parts.map((p) => words[p.$3].start).reduce((a,b) => a < b ? a : b);
    final end = parts.map((p) => words[p.$3].end).reduce((a,b) => a > b ? a : b);
    if (!tuning.eligible(parts.length, (end - start).inMilliseconds.toDouble(), background)) continue;
    final counts = <int,int>{};
    for (final p in parts) { counts[p.$3] = (counts[p.$3] ?? 0) + 1; }
    final cursors = <int,int>{};
    for (var i = 0; i < parts.length; i++) {
      final p = parts[i], w = words[p.$3];
      final j = cursors[p.$3] ?? 0;
      cursors[p.$3] = j + 1;
      (result[p.$3] ??= []).add(AdaptiveGlyph(p.$1,p.$2,p.$3,i,parts.length,j,
          counts[p.$3]!,w.start,w.end,start,end));
    }
  }
  return result;
}
