import 'package:cave_player/ui/glass_popup.dart';
import 'package:cave_player/ui/shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('shell navigation dismisses context menus without popping the page', (tester) async {
    final nav = NavController();
    addTearDown(nav.dispose);
    final contextKey = GlobalKey();
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: SizedBox(key: contextKey, width: 100, height: 100),
    )));
    Future<String?> open() => showGlassMenu<String>(
      context: contextKey.currentContext!,
      position: const RelativeRect.fromLTRB(40, 40, 100, 100),
      items: const [PopupMenuItem(value: 'action', child: Text('Menu action'))],
    );
    final first = open();
    await tester.pumpAndSettle();
    expect(find.text('Menu action'), findsOneWidget);
    nav.go(const Nav('accounts'));
    await tester.pumpAndSettle();
    expect(await first, isNull);
    expect(find.text('Menu action'), findsNothing);
    expect(find.byKey(contextKey), findsOneWidget);

    final second = open();
    await tester.pumpAndSettle();
    nav.back();
    await tester.pumpAndSettle();
    expect(await second, isNull);
    expect(nav.value.kind, 'all');

    final third = open();
    await tester.pumpAndSettle();
    nav.forward();
    await tester.pumpAndSettle();
    expect(await third, isNull);
    expect(nav.value.kind, 'accounts');
    expect(find.byKey(contextKey), findsOneWidget);
  });
}
