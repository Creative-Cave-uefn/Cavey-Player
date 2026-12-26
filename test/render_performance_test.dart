import 'package:cave_player/core/render_performance.dart';
import 'package:cave_player/ui/ambient.dart';
import 'package:cave_player/ui/fields/glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('saved desktop render policy is backward compatible', () {
    expect(DesktopRenderMode.parse('unknown'), DesktopRenderMode.balanced);
    expect(DesktopRenderMode.parse('balanced').maxFps, 60);
    expect(DesktopRenderMode.parse('economy').maxFps, 30);
    expect(DesktopRenderMode.parse('native').maxFps, isNull);
  });

  testWidgets('frame requests from multiple animations are coalesced', (tester) async {
    var now = Duration.zero;
    final pacer = FrameRequestPacer(now: () => now);
    var requests = 0;
    var visible = true;
    void request([int? limit = 30]) => pacer.request(
      maxFps: limit, canRequest: () => visible, send: () { requests++; });
    Future<void> advance(int ms) async {
      now += Duration(milliseconds: ms);
      await tester.pump(Duration(milliseconds: ms));
    }
    request();
    expect(requests, 1);
    for (var i = 0; i < 30; i++) {
      await advance(1);
      request();
    }
    expect(requests, 1);
    await advance(4);
    expect(requests, 2);
    // No requests means there are no periodic wakeups.
    await advance(100);
    expect(requests, 2);
    request();
    request();
    expect(requests, 3);
    visible = false;
    await advance(40);
    expect(requests, 3);
    visible = true;
    request();
    expect(requests, 4);
    request();
    request(null); // switch to native while a frame is pending
    expect(requests, 5);
    await advance(40);
    expect(requests, 5);
    pacer.cancel();
  });

  testWidgets('economy glass bypasses shader and backdrop and can be restored', (tester) async {
    final old = desktopRenderMode.value;
    addTearDown(() => desktopRenderMode.value = old);
    desktopRenderMode.value = DesktopRenderMode.economy;
    await tester.pumpWidget(const MaterialApp(home: Center(
      child: EtchedGlass(material: GlassMaterial.menu, backdropBlur: 12,
        child: SizedBox(width: 200, height: 100)),
    )));
    expect(find.byKey(const ValueKey('economy-glass-surface')), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    desktopRenderMode.value = DesktopRenderMode.balanced;
    await tester.pump();
    expect(find.byKey(const ValueKey('economy-glass-surface')), findsNothing);
    expect(find.byType(BackdropFilter), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('page glow does not keep requesting frames when fields are off', (tester) async {
    final oldStyle = AmbientScope.style.value;
    final oldQuality = AmbientScope.quality.value;
    addTearDown(() {
      AmbientScope.style.value = oldStyle;
      AmbientScope.quality.value = oldQuality;
    });
    AmbientScope.style.value = 'fields';
    AmbientScope.quality.value = 'off';
    await tester.pumpWidget(const MaterialApp(home: SmoothGlow(color: Colors.blue)));
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
  });
}
