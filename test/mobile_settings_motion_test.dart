import 'package:cave_player/mobile/mobile_home.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Account sheet closes before a settings route can be pushed', (tester) async {
    late ModalBottomSheetRoute<String> route;
    String? result;
    var removed = false;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
      body: TextButton(
        onPressed: () async {
          route = accountSheetRoute<String>(context, builder: (sheet) => SizedBox(
            height: 220,
            child: Center(child: TextButton(
              onPressed: () => Navigator.of(sheet).pop('settings'),
              child: const Text('Settings'),
            )),
          ));
          result = await Navigator.of(context).push(route);
          await route.completed;
          removed = true;
        },
        child: const Text('Open'),
      ),
    ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    await tester.tap(find.text('Settings'));
    await tester.pump();
    expect(removed, isFalse);
    await tester.pumpAndSettle();
    expect(result, 'settings');
    expect(removed, isTrue);
    expect(find.text('Settings'), findsNothing);
  });

  testWidgets('Account sheet follows a downward gesture and dismisses', (tester) async {
    const contentKey = ValueKey('account-content');
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
      body: TextButton(
        onPressed: () => Navigator.of(context).push(accountSheetRoute<void>(
          context,
          builder: (_) => const SizedBox(key: contentKey, height: 220, child: Center(child: Text('Account'))),
        )),
        child: const Text('Open'),
      ),
    ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final content = find.byKey(contentKey);
    final start = tester.getTopLeft(content);
    final gesture = await tester.startGesture(Offset(tester.getCenter(content).dx, start.dy - 20));
    // Первая часть проходит touch slop, вторая двигает уже захваченный лист.
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, 180));
    await tester.pump();
    expect(tester.getTopLeft(content).dy, greaterThan(start.dy + 60));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(content, findsNothing);
  });

  testWidgets('Account sheet honors reduced motion and can be dismissed', (tester) async {
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: Builder(builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () {
            final route = accountSheetRoute<void>(context, builder: (_) =>
              const SizedBox(height: 200, child: Center(child: Text('Account'))));
            expect(route.sheetAnimationStyle?.duration, Duration.zero);
            expect(route.sheetAnimationStyle?.reverseDuration, Duration.zero);
            Navigator.of(context).push(route);
          },
          child: const Text('Open'),
        ),
      )),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Account'), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(find.text('Account'), findsNothing);
  });
}
