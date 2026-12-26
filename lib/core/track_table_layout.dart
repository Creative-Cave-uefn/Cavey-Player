/// Shared logical-pixel column preferences. Widths never represent flex ratios.
class TrackTablePreferences {
  static const defaultOrder = ['title', 'tags', 'album', 'by', 'padded', 'added', 'likes', 'dur'];
  static const minimum = <String, double>{
    'title': 172, 'tags': 134, 'album': 82, 'by': 84,
    'padded': 94, 'added': 90, 'likes': 92, 'dur': 64,
  };
  static const maximum = <String, double>{
    'title': 850, 'tags': 600, 'album': 600, 'by': 360,
    'padded': 320, 'added': 320, 'likes': 92, 'dur': 180,
  };
  static const preferred = <String, double>{
    'title': 300, 'tags': 190, 'album': 165, 'by': 120,
    'padded': 120, 'added': 110, 'likes': 92, 'dur': 72,
  };
  static const fixedSpace = 100.0; // 48 number, 40 menu, 12 right margin
  final List<String> order;
  final Map<String, double> widths;

  TrackTablePreferences({List<String> order = defaultOrder, Map<String, double> widths = const {}})
      : order = List.unmodifiable(_normalizeOrder(order)),
        widths = Map.unmodifiable({
          for (final e in widths.entries)
            if (minimum.containsKey(e.key) && e.value.isFinite)
              e.key: clampWidth(e.key, e.value),
        });

  static List<String> _normalizeOrder(List<String> value) =>
      [...{...value.where(defaultOrder.contains), ...defaultOrder}];

  static double clampWidth(String id, double value) =>
      value.clamp(minimum[id]!, maximum[id]!).toDouble();

  factory TrackTablePreferences.decode(String? order, String? widths) {
    final values = <String, double>{};
    for (final pair in (widths ?? '').split(',')) {
      final item = pair.split(':');
      if (item.length != 2) continue;
      final n = double.tryParse(item[1]);
      if (n != null) values[item[0]] = n;
    }
    return TrackTablePreferences(order: (order ?? '').split(','), widths: values);
  }

  String get encodedOrder => order.join(',');
  String get encodedWidths => widths.entries.map((e) => '${e.key}:${e.value.toStringAsFixed(2)}').join(',');

  TrackTablePreferences resize(String id, double width, Map<String, double> displayed) =>
      TrackTablePreferences(order: order, widths: {...widths, ...displayed, id: width});

  TrackTablePreferences move(String from, String to) {
    if (from == to || !order.contains(from) || !order.contains(to)) return this;
    final next = List<String>.of(order);
    final target = next.indexOf(to);
    next.remove(from);
    next.insert(target, from);
    return TrackTablePreferences(order: next, widths: widths);
  }

  TrackTableLayout layout(Set<String> visible, double available) {
    final ids = order.where(visible.contains).toList();
    final actual = <String, double>{for (final id in ids) id: widths[id] ?? minimum[id]!};
    // Before customization, fill available space using preferred widths. Once
    // dragged, the visible widths are frozen, so resizing a neighbor never
    // changes another column (overflow is handled by horizontal scrolling).
    var spare = available - fixedSpace - actual.values.fold(0.0, (a, b) => a + b);
    final flexible = ids.where((id) => !widths.containsKey(id) && preferred[id]! > actual[id]!).toList();
    final wanted = flexible.fold(0.0, (a, id) => a + preferred[id]! - actual[id]!);
    if (spare > 0 && wanted > 0) {
      final fraction = (spare / wanted).clamp(0.0, 1.0);
      for (final id in flexible) {
        final add = (preferred[id]! - actual[id]!) * fraction;
        actual[id] = actual[id]! + add;
        spare -= add;
      }
    }
    if (spare > 0 && actual.containsKey('title') && !widths.containsKey('title')) {
      actual['title'] = clampWidth('title', actual['title']! + spare);
    }
    return TrackTableLayout(ids, actual);
  }
}

class TrackTableLayout {
  final List<String> order;
  final Map<String, double> widths;
  const TrackTableLayout(this.order, this.widths);
  /// Fixed content slots for a drag preview; hovering an animated header
  /// does not alter this geometry.
  String? columnAt(double x) {
    if (x < 0) return null;
    for (final id in order) {
      final w = widths[id]!;
      if (x < w) return id;
      x -= w;
    }
    return null;
  }

  List<String> previewOrder(String from, String to) {
    if (from == to || !order.contains(from) || !order.contains(to)) return order;
    final next = List<String>.of(order);
    final target = next.indexOf(to);
    next.remove(from);
    next.insert(target, from);
    return next;
  }

  double get width => TrackTablePreferences.fixedSpace + widths.values.fold(0.0, (a, b) => a + b);
}
