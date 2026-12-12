import 'package:cave_player/ui/appearance_sections.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('one appearance group survives rebuild, scroll and selection', (tester) async {
    final rebuild = ValueNotifier<int>(0);
    addTearDown(rebuild.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ValueListenableBuilder<int>(
            valueListenable: rebuild,
            builder: (context, revision, _) => AppearanceSectionSwitcher(
              builder: (context, section) => Column(
                children: [
                  Text('group:${section.name}'),
                  Text('revision:$revision'),
                  const SizedBox(height: 1000),
                ],
              ),
            ),
          ),
        ),
      ),
    ));

    void only(AppearanceSection active) {
      for (final section in AppearanceSection.values) {
        expect(find.byKey(ValueKey('appearance-tab:${section.name}')), findsOneWidget);
        expect(find.byKey(ValueKey('appearance-content:${section.name}'), skipOffstage: false),
            section == active ? findsOneWidget : findsNothing);
        expect(find.text('group:${section.name}', skipOffstage: false),
            section == active ? findsOneWidget : findsNothing);
      }
    }

    only(AppearanceSection.background);
    for (final section in [AppearanceSection.glass, AppearanceSection.motion,
      AppearanceSection.interface, AppearanceSection.background, AppearanceSection.motion]) {
      await tester.tap(find.byKey(ValueKey('appearance-tab:${section.name}')));
      await tester.pumpAndSettle();
      only(section);
      rebuild.value++;
      await tester.pumpAndSettle();
      only(section);
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -350));
      await tester.pumpAndSettle();
      only(section);
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, 1000));
      await tester.pumpAndSettle();
      only(section);
      expect(tester.takeException(), isNull);
    }
  });
}
