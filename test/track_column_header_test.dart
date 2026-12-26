import 'package:cave_player/core/track_table_layout.dart';
import 'package:cave_player/ui/track_column_header.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('headers animate positions before release; only release commits', (tester) async {
    var layout = const TrackTableLayout(['title', 'album', 'by'], {'title': 180, 'album': 130, 'by': 100});
    final commits = <(String, String)>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
      child: StatefulBuilder(builder: (context, setState) => TrackColumnHeader(
        layout: layout,
        labelBuilder: (id, dragging) => Text(id),
        resizeBuilder: (_) => const SizedBox.expand(),
        titleOf: (id) => id,
        onReorder: (from, to) {
          commits.add((from, to));
          setState(() => layout = TrackTableLayout(layout.previewOrder(from, to), layout.widths));
        },
      )),
    ))));
    Finder position(String id) => find.byKey(ValueKey('column-position:$id'));
    final start = tester.getCenter(find.byKey(const ValueKey('column-drag:album')));
    final titleLeft = tester.getTopLeft(position('title')).dx;
    final albumLeft = tester.getTopLeft(position('album')).dx;
    final gesture = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await gesture.moveTo(Offset(titleLeft + 60, start.dy));
    await gesture.moveTo(Offset(titleLeft + 50, start.dy));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    final movingLeft = tester.getTopLeft(position('title')).dx;
    expect(movingLeft, greaterThan(titleLeft));
    expect(movingLeft, lessThan(titleLeft + 130));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(position('album')).dx, closeTo(titleLeft, .01));
    expect(tester.getTopLeft(position('title')).dx, closeTo(titleLeft + 130, .01));
    expect(find.byKey(const ValueKey('column-drag-feedback')), findsOneWidget);
    expect(commits, isEmpty);
    expect(layout.order, ['title', 'album', 'by']);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(commits, [('album', 'title')]);
    expect(layout.order, ['album', 'title', 'by']);
    expect(find.byKey(const ValueKey('column-drag-feedback')), findsNothing);

    final cancel = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('column-drag:album'))), kind: PointerDeviceKind.mouse);
    await cancel.moveTo(Offset(albumLeft + 60, start.dy));
    await cancel.moveTo(Offset(albumLeft + 70, start.dy));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('column-drag-feedback')), findsOneWidget);
    expect(commits, hasLength(1));
    await cancel.cancel();
    await tester.pumpAndSettle();
    expect(commits, hasLength(1));
    expect(layout.order, ['album', 'title', 'by']);
    expect(tester.getTopLeft(position('album')).dx, closeTo(titleLeft, .01));
    expect(find.byKey(const ValueKey('column-drag-feedback')), findsNothing);

    // Releasing off the header must restore it, not commit the last preview.
    final offHeader = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('column-drag:album'))),
      kind: PointerDeviceKind.mouse,
    );
    await offHeader.moveTo(Offset(albumLeft + 60, start.dy));
    await offHeader.moveTo(Offset(albumLeft + 70, start.dy));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(position('album')).dx, greaterThan(titleLeft));
    await offHeader.moveTo(Offset(albumLeft + 70, start.dy + 100));
    await offHeader.up();
    await tester.pumpAndSettle();
    expect(commits, hasLength(1));
    expect(layout.order, ['album', 'title', 'by']);
    expect(tester.getTopLeft(position('album')).dx, closeTo(titleLeft, .01));
    expect(find.byKey(const ValueKey('column-drag-feedback')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
