import 'package:cave_player/ui/desktop_motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('detail header starts in place without a second-frame jump', (tester) async {
    final progress = ValueNotifier<double>(0);
    // Drive the same easing as the real header without depending on wall time.
    final animation = _TestProgress(progress);
    addTearDown(progress.dispose);
    const key = ValueKey('header-content');
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:Align(
      alignment:Alignment.topLeft,
      child:DesktopDetailHeader(progress:animation,child:const SizedBox(key:key,width:100,height:40)),
    ))));
    final first = tester.getTopLeft(find.byKey(key)).dy;
    expect(first,closeTo(desktopRevealDistance, .01));
    progress.value=.10;
    await tester.pump();
    final second = tester.getTopLeft(find.byKey(key)).dy;
    expect(second,lessThanOrEqualTo(first));
    expect(second,greaterThan(first-1));
    progress.value=.50;
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(key)).dy,closeTo(4,.01));
    progress.value=1;
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(key)).dy,closeTo(0,.01));
  });

  testWidgets('reduced motion leaves header stationary', (tester) async {
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:MediaQuery(
      data:const MediaQueryData(disableAnimations:true),
      child:Align(alignment:Alignment.topLeft,child:DesktopDetailHeader(
        progress:const AlwaysStoppedAnimation<double>(0),
        child:const SizedBox(key:ValueKey('reduced'),width:100,height:40),
      )),
    ))));
    expect(tester.getTopLeft(find.byKey(const ValueKey('reduced'))).dy,0);
  });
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
        activeId:id, active:id=='library'?list:Text(id),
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

// Read-only adapter for deterministic frame-by-frame motion testing.
class _TestProgress extends Animation<double> {
  _TestProgress(this.source);
  final ValueNotifier<double> source;
  @override double get value => source.value;
  @override AnimationStatus get status => AnimationStatus.forward;
  @override void addListener(VoidCallback listener) => source.addListener(listener);
  @override void removeListener(VoidCallback listener) => source.removeListener(listener);
  @override void addStatusListener(AnimationStatusListener listener) {}
  @override void removeStatusListener(AnimationStatusListener listener) {}
}
