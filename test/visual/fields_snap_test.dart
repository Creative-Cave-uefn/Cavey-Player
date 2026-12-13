
import 'package:cave_player/ui/fields/engine.dart';
import 'package:cave_player/ui/fields/states.dart';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fields_snap.dart';

void main() {
  test('six states × palettes', () async {
    await loadPrograms();
    for (final cv in ['оранжевый+бирюза', 'нет обложки', 'чёрно-белая', 'розово-фиолетовый']) {
      final tiles = [
        for (final k in FieldKind.values) await fullFrame(engineFor(cv, k), 960, 600),
      ];
      await save(await grid(tiles, 3, 640, 400), 'build/fields/states_${covers.keys.toList().indexOf(cv)}.png');
    }
  }, skip: _skip);

  test('blue and pink across diverse geometry seeds', () async {
    await loadPrograms();
    final engine=engineFor('синий+розовый',FieldKind.contact);
    final preview=engine.createPreviewEngine();
    final tiles=<ui.Image>[];
    ui.Image? sheet;
    try {
      for(final family in FieldKind.values) {
        for(var seed=0;seed<4;seed++) {
          tiles.add(preview.renderSeedPreview(FieldsEngine.program!,family,seed,480,270));
        }
      }
      sheet=await grid(tiles,4,480,270);
      await save(sheet,'build/fields/blue_pink_seeds.png');
    } finally {
      sheet?.dispose();
      for(final image in tiles) {image.dispose();}
      preview.releaseVisualResources();
      preview.frame.dispose();
      preview.appearance.dispose();
      preview.musicReaction.dispose();
      preview.glassOptics.dispose();
    }
  }, skip: _skip);

  test('transitions', () async {
    await loadPrograms();
    final lab = FieldsLab.instance;
    final tiles = <ui.Image>[];
    for (final (from, to, cv) in [
      (FieldKind.terrain, FieldKind.islands, 'розово-фиолетовый'),
      (FieldKind.contact, FieldKind.voidField, 'оранжевый+бирюза'),
      (FieldKind.fold, FieldKind.diffused, 'кислотная'),
    ]) {
      final e = engineFor(cv, from);
      lab
        ..enabled = true
        ..lockKind = from
        ..targetKind = to;
      for (var i = 0; i < 6; i++) {
        lab.progress = i / 5;
        e.step(0.001, speed: 0, playing: false);
        tiles.add(await fullFrame(e, 640, 400));
      }
    }
    lab.reset();
    lab.enabled = false;
    await save(await grid(tiles, 6, 320, 200), 'build/fields/transitions.png');
  }, skip: _skip);

  test('profiles', () async {
    await loadPrograms();
    final tiles = [
      for (final p in FieldProfile.values) await fullFrame(engineFor('кислотная', FieldKind.terrain, profile: p), 640, 400),
    ];
    await save(await grid(tiles, 4, 400, 250), 'build/fields/profiles.png');
  }, skip: _skip);

  test('glass', () async {
    await loadPrograms();
    final e = engineFor('оранжевый+бирюза', FieldKind.terrain);
    final scene = await glassScene(e, 1280, 800);
    await save(scene, 'build/fields/glass.png');
    // Крупно: гладкое и травлёное рядом
    await save(await crop(scene, const Rect.fromLTWH(1280 * 0.36, 800 * 0.42, 420, 110), 2), 'build/fields/glass_zoom.png');
  }, skip: _skip);
}

final Object _skip = const bool.fromEnvironment('fieldsSnap') ? false : 'снимки: --dart-define=fieldsSnap=true';
