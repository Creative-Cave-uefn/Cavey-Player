import 'package:cave_player/ui/aura.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final red = MeshColors.fromSeed(Colors.red);
  final blue = MeshColors.fromSeed(Colors.blue);

  test('retargeting starts from the currently interpolated palette', () {
    final transition = MeshPaletteTransition();
    addTearDown(transition.dispose);
    transition.retarget(red);
    for (var i = 0; i < 6; i++) {
      transition.advance(0.1);
    }
    final before = transition.current;
    expect(before.same(red), isFalse);
    transition.retarget(blue);
    expect(transition.current.same(before), isTrue);
    for (var i = 0; i < 20; i++) {
      transition.advance(0.1);
    }
    expect(transition.current.same(blue), isTrue);
    expect(transition.isAnimating, isFalse);
  });

  test('duplicate target does not restart a transition', () {
    final transition = MeshPaletteTransition();
    addTearDown(transition.dispose);
    transition.retarget(red);
    for (var i = 0; i < 8; i++) {
      transition.advance(0.1);
    }
    final before = transition.current;
    transition.retarget(red);
    expect(transition.current.same(before), isTrue);
    for (var i = 0; i < 5; i++) {
      transition.advance(0.1);
    }
    expect(transition.current.same(red), isTrue);
  });

  test('a stalled tick cannot jump to the final palette', () {
    final stalled = MeshPaletteTransition();
    final regular = MeshPaletteTransition();
    addTearDown(stalled.dispose);
    addTearDown(regular.dispose);
    stalled.retarget(red);
    regular.retarget(red);
    stalled.advance(8);
    regular.advance(0.1);
    expect(stalled.current.same(regular.current), isTrue);
    expect(stalled.isAnimating, isTrue);
  });

  test('palette waits for an in-flight mesh frame', () {
    final transition = MeshPaletteTransition();
    addTearDown(transition.dispose);
    final owner = Object();
    transition.retarget(red);
    transition.advance(0.1);
    final before = transition.current;
    transition.beginFrame(owner);
    for (var i = 0; i < 30; i++) {
      transition.advance(0.1);
    }
    transition.endFrame(Object());
    transition.advance(0.1);
    expect(transition.current.same(before), isTrue);
    transition.endFrame(owner);
    transition.advance(0.1);
    expect(transition.current.same(before), isFalse);
    expect(transition.isAnimating, isTrue);
  });

  test('reduced motion applies the palette immediately', () {
    final transition = MeshPaletteTransition();
    addTearDown(transition.dispose);
    transition.retarget(red, animate: false);
    expect(transition.current.same(red), isTrue);
    expect(transition.isAnimating, isFalse);
    transition.retarget(blue);
    transition.finish();
    expect(transition.current.same(blue), isTrue);
    expect(transition.isAnimating, isFalse);
  });
}
