// Снимки «Живого света» настоящим шейдером. Запуск: flutter test test/visual/fields_snap_test.dart
// (пишет PNG в build/fields/). Не входит в обычный прогон: файл без суффикса _test подключается оттуда.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cave_player/ui/fields/engine.dart';
import 'package:cave_player/ui/fields/noise.dart';
import 'package:cave_player/ui/fields/glass.dart';
import 'package:cave_player/ui/fields/palette.dart';
import 'package:cave_player/ui/fields/states.dart';

final covers = <String, ArtworkInfo?>{
  'нет обложки': null,
  'оранжевый+бирюза': ArtworkInfo.samples['Оранжевый и бирюза'],
  'розово-фиолетовый': ArtworkInfo.samples['Розово-фиолетовая'],
  'синий+розовый': ArtworkInfo.samples['Синий и розовый на чёрном'],
  'чёрно-белая': ArtworkInfo.samples['Чёрно-белая'],
  'зелёная моно': ArtworkInfo.samples['Зелёная моно'],
  'красно-жёлтая': ArtworkInfo.samples['Красно-жёлтая'],
  'кислотная': ArtworkInfo.samples['Кислотная'],
  'почти чёрная': ArtworkInfo.samples['Почти чёрная'],
  'почти белая': ArtworkInfo.samples['Почти белая'],
};

Future<void> save(ui.Image img, String path) async {
  final b = await img.toByteData(format: ui.ImageByteFormat.png);
  File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(b!.buffer.asUint8List());
}

/// Рисует сетку кадров с подписями в одну картинку
Future<ui.Image> grid(List<ui.Image> tiles, int cols, int tw, int th) async {
  final rows = (tiles.length / cols).ceil();
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  for (var i = 0; i < tiles.length; i++) {
    final x = (i % cols) * (tw + 6.0), y = (i ~/ cols) * (th + 6.0);
    c.drawImageRect(tiles[i], ui.Rect.fromLTWH(0, 0, tiles[i].width.toDouble(), tiles[i].height.toDouble()),
        ui.Rect.fromLTWH(x, y, tw.toDouble(), th.toDouble()), ui.Paint()..filterQuality = ui.FilterQuality.medium);
  }
  return rec.endRecording().toImage(cols * (tw + 6), rows * (th + 6));
}

/// Кадр в полном разрешении с зерном — как на экране
Future<ui.Image> fullFrame(FieldsEngine e, int w, int h, {double down = 3.2, bool grain = true}) async {
  final lw = (w / down).ceil(), lh = (h / down).ceil();
  final low = e.renderImage(FieldsEngine.program!, lw, lh);
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  if (grain && e.grainAmount > 0) {
    final g = FieldsEngine.grainProgram!.fragmentShader()
      ..setFloat(0, w.toDouble())
      ..setFloat(1, h.toDouble())
      ..setFloat(2, e.grainAmount)
      ..setFloat(3, 1)
      ..setFloat(4, lw.toDouble())
      ..setFloat(5, lh.toDouble())
      ..setFloat(6, 1)
      ..setFloat(7, e.grainFrame.toDouble())
      ..setImageSampler(0, low)
      ..setImageSampler(1, FieldsNoise.grain!);
    c.drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint()..shader = g);
  } else {
    c.drawImageRect(low, ui.Rect.fromLTWH(0, 0, lw.toDouble(), lh.toDouble()), ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint()..filterQuality = ui.FilterQuality.medium);
  }
  final picture = rec.endRecording();
  try {
    return await picture.toImage(w, h);
  } finally {
    picture.dispose();
    low.dispose();
  }
}

Future<void> loadPrograms() async {
  await FieldsNoise.load();
  FieldsEngine.program = await ui.FragmentProgram.fromAsset('shaders/fields.frag');
  FieldsEngine.grainProgram = await ui.FragmentProgram.fromAsset('shaders/fields_grain.frag');
}

FieldsEngine engineFor(String coverName, FieldKind k, {FieldProfile profile = FieldProfile.nowPlaying, String track = 't1'}) {
  final e = FieldsEngine();
  e.setProfile(profile);
  e.setTrack(albumKey: 'a-$coverName', trackKey: track, art: covers[coverName]);
  e.debugSetState(k);
  e.debugJump();
  e.time = 3;
  return e;
}

/// Сцена с панелями стекла поверх кадра: слева сравнение (гладкое / травлёное / травлёное без зерна)
Future<ui.Image> glassScene(FieldsEngine e, int w, int h) async {
  final program = await ui.FragmentProgram.fromAsset('shaders/glass.frag');
  GlassShader.program = program;
  const down = 3.2;
  final lw = (w / down).ceil(), lh = (h / down).ceil();
  final low = e.renderImage(FieldsEngine.program!, lw, lh);
  final frame = FieldsFrame(low, ui.Size(w.toDouble(), h.toDouble()));
  final bg = await fullFrame(e, w, h);
  final blank = await ui.FragmentProgram.fromAsset('shaders/glass.frag');
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  c.drawImage(bg, ui.Offset.zero, ui.Paint());
  final img1 = await _blank();
  final noGrain = FieldsLab()..glassGrainOn = false;
  void panel(ui.Rect r, GlassMaterial m, double radius, {bool grain = true}) {
    c.save();
    c.translate(r.left, r.top);
    paintGlass(c, r.size,
        shader: blank.fragmentShader(), blank: img1, material: m, frame: frame, origin: r.topLeft, radius: radius, dpr: 1.25, lab: grain ? null : noGrain);
    c.restore();
  }
  // Боковая панель, плеер, три вкладки
  panel(ui.Rect.fromLTWH(12, 12, 230, h - 112.0), GlassMaterial.sidebar, 24);
  panel(ui.Rect.fromLTWH(12, h - 88.0, w - 24.0, 76), GlassMaterial.player, 38);
  for (var i = 0; i < 3; i++) {
    panel(ui.Rect.fromLTWH(270 + i * 110.0, 40, 100, 38), GlassMaterial.control, 19);
  }
  // Сравнение: гладкое и травлёное на одном участке
  // Сравнение над яркой материей: гладкое | травлёное без зерна стекла | травлёное с зерном
  panel(ui.Rect.fromLTWH(w * 0.24, h * 0.3, w * 0.17, h * 0.36), GlassMaterial.player.smooth, 24);
  panel(ui.Rect.fromLTWH(w * 0.42, h * 0.3, w * 0.17, h * 0.36), GlassMaterial.player, 24, grain: false);
  panel(ui.Rect.fromLTWH(w * 0.60, h * 0.3, w * 0.17, h * 0.36), GlassMaterial.player, 24);
  return rec.endRecording().toImage(w, h);
}

Future<ui.Image> _blank() async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawRect(const ui.Rect.fromLTWH(0, 0, 1, 1), ui.Paint()..color = const ui.Color(0xFF000000));
  return rec.endRecording().toImage(1, 1);
}

/// Увеличенный фрагмент без сглаживания — чтобы разглядеть микроструктуру
Future<ui.Image> crop(ui.Image src, ui.Rect r, double zoom) async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawImageRect(src, r, ui.Rect.fromLTWH(0, 0, r.width * zoom, r.height * zoom), ui.Paint()..filterQuality = ui.FilterQuality.none);
  return rec.endRecording().toImage((r.width * zoom).round(), (r.height * zoom).round());
}
