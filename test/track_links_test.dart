import 'package:cave_player/ui/tracks_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('artist line keeps early artists intact and truncated link opens all artists', (tester) async {
    var selected = '';
    final artists = [
      LinkPart('One', () => selected = 'One'),
      LinkPart('SecondLongName', () => selected = 'Second'),
      LinkPart('Third', () => selected = 'Third'),
    ];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
      child: SizedBox(width: 115, child: Links(parts: [
        artists[0], const LinkPart(', '), artists[1], const LinkPart(', '), artists[2],
      ], overflowMenuParts: artists, style: const TextStyle(fontSize: 14))),
    ))));
    expect(find.text('One'), findsOneWidget);
    expect(find.text('SecondLongName'), findsOneWidget);
    expect(find.text('Third'), findsNothing);
    final first = tester.getSize(find.text('One'));
    expect(first.width, greaterThanOrEqualTo(40));
    await tester.tap(find.text('One'));
    expect(selected, 'One');
    await tester.tap(find.text('SecondLongName'));
    await tester.pumpAndSettle();
    expect(find.text('Third'), findsOneWidget);
    await tester.tap(find.text('Third'));
    await tester.pumpAndSettle();
    expect(selected, 'Third');
    expect(tester.takeException(), isNull);
  });
}
