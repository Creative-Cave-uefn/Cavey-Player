import 'package:cave_player/ui/desktop_motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('library keeps scroll and search across album navigation, then evicts', (tester) async {
    final active=ValueNotifier<String>('library');
    addTearDown(active.dispose);
    final controller=ScrollController();
    final search=TextEditingController();
    addTearDown(controller.dispose);
    addTearDown(search.dispose);
    final list=Column(children:[
      TextField(controller:search),
      Expanded(child:ListView.builder(controller:controller,itemExtent:48,itemCount:120,
        itemBuilder:(_,i)=>Text('track $i'))),
    ]);
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:ValueListenableBuilder<String>(
      valueListenable:active,builder:(_,id,__)=>DesktopPageHost(
        activeId:id, active:id=='library'?list:Text(id), animate:true,
        retainedId:id=='album'?'library':null,retained:id=='album'?list:null,
      ),
    ))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField),'search');
    controller.jumpTo(1200);
    await tester.pumpAndSettle();
    active.value='album';
    await tester.pumpAndSettle();
    expect(find.text('album'),findsOneWidget);
    expect(find.byType(TextField),findsNothing);
    expect(controller.hasClients,isTrue);
    active.value='library';
    await tester.pumpAndSettle();
    expect(controller.offset,1200);
    expect(search.text,'search');
    // Repeat the detail round trip; a retained list has the same scroll position.
    active.value='album';
    await tester.pumpAndSettle();
    active.value='library';
    await tester.pumpAndSettle();
    expect(controller.offset,1200);
    active.value='company';
    await tester.pumpAndSettle();
    expect(controller.hasClients,isFalse);
    expect(tester.takeException(),isNull);
  });
}
