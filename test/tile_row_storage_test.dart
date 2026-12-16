import 'package:cave_player/ui/profile_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('horizontal home shelves restore only their own scroll position', (tester) async {
    final bucket = PageStorageBucket();
    final mode = ValueNotifier<int>(0);
    addTearDown(mode.dispose);
    Widget shelf(String id) => TileRow(
      key: ValueKey(id),
      storageId: id,
      title: id,
      tileWidth: 100,
      height: 80,
      tiles: [for (var i = 0; i < 20; i++) Text('$id-$i')],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PageStorage(bucket: bucket, child: ValueListenableBuilder<int>(
        valueListenable: mode,
        builder: (_, value, __) => ListView(
          key: const PageStorageKey('library:home'),
          children: [if (value != 1) shelf('a'), if (value != 2) shelf('b')],
        ),
      ))),
    ));
    ScrollController controller(String id) => tester.widget<ListView>(
      find.byKey(PageStorageKey('tile-row:$id')),
    ).controller!;

    expect(controller('a').offset, 0);
    expect(controller('b').offset, 0);
    controller('a').jumpTo(280);
    controller('b').jumpTo(120);
    await tester.pumpAndSettle();
    mode.value = 1;
    await tester.pumpAndSettle();
    mode.value = 0;
    await tester.pumpAndSettle();
    expect(controller('a').offset, 280);
    expect(controller('b').offset, 120);
    controller('a').jumpTo(0);
    await tester.pumpAndSettle();
    mode.value = 1;
    await tester.pumpAndSettle();
    mode.value = 0;
    await tester.pumpAndSettle();
    expect(controller('a').offset, 0);
    expect(controller('b').offset, 120);
  });
}
