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
