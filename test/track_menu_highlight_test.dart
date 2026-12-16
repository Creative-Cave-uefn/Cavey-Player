import 'package:cave_player/ui/tracks_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('menu highlight is local to the row and clears on close', (tester) async {
    final callbacks = <String, ValueChanged<bool>>{};
    Widget row(String id) => TrackMenuHighlight(
      key: ValueKey(id),
      builder: (_, open, change) {
        callbacks[id] = change;
        return Text('$id:$open');
      },
    );
    await tester.pumpWidget(MaterialApp(home: Column(children: [row('a'), row('b')])));
    callbacks['a']!(true);
    await tester.pump();
    expect(find.text('a:true'), findsOneWidget);
    expect(find.text('b:false'), findsOneWidget);
    callbacks['a']!(false);
    await tester.pump();
    expect(find.text('a:false'), findsOneWidget);
    expect(find.text('b:false'), findsOneWidget);
  });
}
