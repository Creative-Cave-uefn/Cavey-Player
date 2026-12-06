import 'dart:math' as math;

/// Pure layout helpers, independent of Flutter rendering.
List<String?> homePlaylistSlots(List<String> ranked, List<String> pins, {int count = 6}) {
  final slots = List<String?>.filled(count, null);
  final valid = ranked.toSet();
  final used = <String>{};
  for (var i = 0; i < count && i < pins.length; i++) {
    final id = pins[i];
    if (valid.contains(id) && used.add(id)) slots[i] = id;
  }
  final remaining = ranked.where((id) => !used.contains(id)).iterator;
  for (var i = 0; i < count; i++) {
    if (slots[i] != null) continue;
    while (remaining.moveNext()) {
      if (used.add(remaining.current)) {
        slots[i] = remaining.current;
        break;
      }
    }
  }
  return slots;
}

/// A fraction must remain unchanged when the progress surface changes width.
double progressWidth(double fraction, double width) =>
    fraction.isFinite && width.isFinite && width > 0
        ? fraction.clamp(0.0, 1.0).toDouble() * width
        : 0.0;

/// Keep a complete square image and two caption lines inside each grid cell.
double albumGridRowExtent(double width, int columns, double spacing, double textScale) =>
    math.max(0.0, (width - spacing * (columns - 1)) / columns) + 56 * textScale;

double albumCoverSide(double width, double height, double textScale) =>
    math.max(0.0, math.min(width - 10, height.isFinite ? height - 60 * textScale : width - 10));

List<T> newestFirst<T>(Iterable<T> values, String Function(T) id, int Function(T) date) {
  final items = values.toList();
  final dates = {for (final item in items) id(item): date(item)};
  items.sort((a, b) { final n = dates[id(b)]!.compareTo(dates[id(a)]!); return n == 0 ? id(a).compareTo(id(b)) : n; });
  return items;
}
