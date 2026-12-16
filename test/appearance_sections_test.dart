import 'package:cave_player/ui/appearance_sections.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('appearance navigation stays visible and only one group is mounted', (tester) async {
    final rebuild = ValueNotifier<int>(0);
    addTearDown(rebuild.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ValueListenableBuilder<int>(
          valueListenable: rebuild,
          builder: (context, revision, _) => AppearanceSectionSwitcher(
            builder: (context, section) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('group:${section.name}'),
                Text('revision:$revision'),
                SizedBox(height: section == AppearanceSection.interface ? 80 : 1400),
              ],
            ),
          ),
        ),
      ),
    ));

    void only(AppearanceSection active) {
      for (final section in AppearanceSection.values) {
        expect(find.byKey(ValueKey('appearance-tab:${section.name}')).hitTestable(), findsOneWidget);
        expect(find.byKey(ValueKey('appearance-content:${section.name}'), skipOffstage: false),
            section == active ? findsOneWidget : findsNothing);
        expect(find.text('group:${section.name}', skipOffstage: false),
            section == active ? findsOneWidget : findsNothing);
      }
    }

    only(AppearanceSection.background);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -1100));
    await tester.pumpAndSettle();
    only(AppearanceSection.background);
    // Switch directly from a deeply scrolled long section into a short one.
    // Previously a shared/restored offset could hide the whole settings body.
    expect(AppearanceSection.values, [AppearanceSection.background, AppearanceSection.interface]);
    for (final section in [AppearanceSection.interface, AppearanceSection.background,
      AppearanceSection.interface, AppearanceSection.background, AppearanceSection.interface]) {
      await tester.tap(find.byKey(ValueKey('appearance-tab:${section.name}')));
      await tester.pumpAndSettle();
      only(section);
      final scroll = tester.widget<SingleChildScrollView>(find.byType(SingleChildScrollView));
      expect(scroll.controller!.offset, 0);
      expect(find.text('group:${section.name}').hitTestable(), findsOneWidget);
      rebuild.value++;
      await tester.pumpAndSettle();
      only(section);
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -800));
      await tester.pumpAndSettle();
      only(section);
      expect(tester.takeException(), isNull);
    }
    // Remount the settings after navigating away: no saved scroll offset.
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpAndSettle();
  });
}
