import 'package:cave_player/ui/pin_drag.dart';
import 'package:cave_player/ui/tags_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('collection chips use natural width with full Cyrillic and long names', (tester) async {
    const short = 'алиби';
    const long = 'оченьдлинныйтегбезпробелов';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
      child: SizedBox(width: 350, child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final name in [short, long])
          PinDrag(token: name, onDrop: (_, __) {}, naturalWidth: true,
            child: TagChip(name: name, small: false, fullName: true)),
      ])),
    ))));
    for (final name in [short, long]) {
      final text = tester.renderObject<RenderParagraph>(find.text(name));
      expect(text.didExceedMaxLines, isFalse);
      expect(tester.widget<Text>(find.text(name)).maxLines, isNull);
    }
    final pills = find.byType(TagChip);
    expect(tester.getSize(pills.first).width, lessThan(350));
    expect(tester.getSize(pills.last).width, greaterThan(tester.getSize(pills.first).width));
    expect(tester.takeException(), isNull);
  });
}
