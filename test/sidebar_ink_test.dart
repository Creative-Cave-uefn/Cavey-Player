import 'dart:ui' show PointerDeviceKind;
import 'package:cave_player/ui/sidebar_ink.dart';
import 'package:cave_player/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [52.0, 220.0]) {
    testWidgets('sidebar hover and tap at width $width, including selected row', (tester) async {
      final states = WidgetStatesController();
      final selected = WidgetStatesController();
      addTearDown(states.dispose);
      addTearDown(selected.dispose);
      var taps = 0;
      const normalKey = ValueKey('normal');
      const selectedKey = ValueKey('selected');
      final background = Color.alphaBlend(C.accent.withAlpha(40), C.hover);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Align(
        alignment: Alignment.topLeft,
        child: ColoredBox(
          // Stand-in for the opaque painted glass: ink on the Scaffold
          // below this layer would not be visible.
          color: Colors.black,
          child: SidebarInkLayer(child: SizedBox(width: width, child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SidebarAction(key: normalKey, statesController: states,
                onTap: () => taps++, child: const SizedBox(height: 40)),
              SidebarAction(key: selectedKey, statesController: selected,
                background: background, onTap: () => taps++,
                child: const SizedBox(height: 40)),
            ],
          ))),
        ),
      ))));
      final normalInk = find.descendant(of: find.byKey(normalKey), matching: find.byType(InkWell));
      final selectedInk = find.descendant(of: find.byKey(selectedKey), matching: find.byType(InkWell));
      expect(tester.widget<InkWell>(normalInk).hoverColor, C.hover);
      final normalMaterial = tester.element(normalInk).findAncestorWidgetOfExactType<Material>();
      final selectedMaterial = tester.element(selectedInk).findAncestorWidgetOfExactType<Material>();
      expect(normalMaterial?.color, Colors.transparent);
      expect(selectedMaterial?.color, background);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(400, 200));
      await mouse.moveTo(tester.getCenter(normalInk));
      await tester.pumpAndSettle();
      expect(states.value, contains(WidgetState.hovered));
      expect(selected.value, isNot(contains(WidgetState.hovered)));
      await mouse.moveTo(tester.getCenter(selectedInk));
      await tester.pumpAndSettle();
      expect(states.value, isNot(contains(WidgetState.hovered)));
      expect(selected.value, contains(WidgetState.hovered));
      await tester.tap(selectedInk);
      expect(taps, 1);
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(selected.value, isNot(contains(WidgetState.hovered)));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }
}
