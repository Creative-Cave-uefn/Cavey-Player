import 'package:cave_player/ui/menu_layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('moves actions between preview and hidden list without duplicates', () {
    final layout = MenuLayout({});
    expect(layout.top.length, 5);
    expect(layout.move('wave', 0, 0), isFalse);
    expect(layout.move('delete', 2, 0), isTrue);
    expect(layout.move('wave', 0, 0), isTrue);
    expect(layout.top.first, 'wave');
    expect(layout.move('wave', 0, layout.top.length), isTrue);
    expect(layout.top.last, 'wave');
    expect(layout.move('delete', 1, 0), isTrue);
    expect(layout.main.first, 'delete');
    final all = layout.groups.expand((g) => g).toList();
    expect(all.length, actionsMap.length);
    expect(all.toSet(), actionsMap.keys.toSet());
    final restored = MenuLayout(layout.values);
    expect(restored.groups, layout.groups);
  });

  test('invalid drops leave the layout unchanged', () {
    final layout = MenuLayout({});
    final before = layout.values;
    expect(layout.move('unknown', 1, 0), isFalse);
    expect(layout.move('like', -1, 0), isFalse);
    expect(layout.values, before);
  });
}
