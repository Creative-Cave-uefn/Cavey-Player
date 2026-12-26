import 'package:cave_player/core/track_table_layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const all = {'title', 'tags', 'album', 'by', 'padded', 'added', 'likes', 'dur'};
  test('resize in logical pixels freezes all neighboring columns independently', () {
    final initial = TrackTablePreferences();
    final displayed = initial.layout(all, 1100);
    final oldTitle = displayed.widths['title']!;
    final oldTags = displayed.widths['tags']!;
    final resized = initial.resize('title', oldTitle + 37, displayed.widths);
    final after = resized.layout(all, 1100);
    expect(after.widths['title'], closeTo(oldTitle + 37, .001));
    expect(after.widths['tags'], oldTags);
    for (final id in all.where((id) => id != 'title')) {
      expect(after.widths[id], displayed.widths[id]);
    }
    expect(after.width, closeTo(displayed.width + 37, .001));
    final narrow = resized.layout(all, 500);
    expect(narrow.widths, after.widths);
    expect(narrow.width, greaterThan(500));
    final differentPlaylist = resized.layout({...all}..remove('padded'), 900);
    expect(differentPlaylist.widths['title'], after.widths['title']);
    expect(differentPlaylist.widths['tags'], oldTags);
  });

  test('album keeps playlist column positions with saved widths and tags hidden', () {
    final prefs = TrackTablePreferences(
      order: ['title', 'album', 'padded', 'added', 'by', 'likes', 'dur'],
      widths: {'title': 560, 'album': 390, 'padded': 160,
        'added': 130, 'by': 190, 'dur': 115},
    );
    final visible = {...all}..remove('tags');
    for (final viewport in [900.0, 1740.0]) {
      final playlist = prefs.layout(visible, viewport);
      final album = playlist.withoutColumns({'album', 'padded'});
      expect(album.width, playlist.width);
      expect(album.order, ['title', 'added', 'by', 'likes', 'dur']);
      expect(album.widths['title'], 560 + 390 + 160);
      for (final id in album.order.where((id) => id != 'title')) {
        expect(album.leftOf(id), playlist.leftOf(id));
        expect(album.widths[id], playlist.widths[id]);
      }
      final resized = prefs.resize('title', album.resizeWidths['title']! + 20,
        album.resizeWidths);
      expect(resized.widths['title'], 580);
      expect(resized.widths['album'], 390);
      expect(resized.layout(visible, viewport).width, playlist.width + 20);
    }
  });

  test('album preserves shared columns after custom reorder and hidden options', () {
    final prefs = TrackTablePreferences(order: ['padded', 'title', 'by', 'album', 'tags', 'added', 'likes', 'dur']);
    for (final visible in [all, {...all}..remove('padded'), {...all}..remove('album'), {...all}..removeAll({'album', 'padded', 'tags'})]) {
      final playlist = prefs.layout(visible, 1400);
      final album = playlist.withoutColumns({'album', 'padded'});
      expect(album.order, playlist.order.where((id) => id != 'album' && id != 'padded'));
      expect(album.width, closeTo(playlist.width, .001));
      for (final id in album.order) {
        expect(album.leftOf(id), closeTo(playlist.leftOf(id), .001));
        expect(album.columnAt(album.leftOf(id) + 1), id);
      }
      if (visible.contains('album')) {
        expect(album.columnAt(playlist.leftOf('album') + 1), isNull);
      }
      final preview = album.previewLayout('title', 'dur');
      final applied = prefs.move('title', 'dur').layout(visible, 1400)
          .withoutColumns({'album', 'padded'});
      expect(preview.order, applied.order);
      for (final id in applied.order) {
        expect(preview.leftOf(id), closeTo(applied.leftOf(id), .001));
        expect(preview.widths[id], closeTo(applied.widths[id]!, .001));
      }
    }
  });

  test('minimum widths protect text and artwork, bad preferences are sanitized', () {
    final prefs = TrackTablePreferences.decode('tags,title,tags,nope', 'title:1,tags:4,album:NaN,by:Infinity,dur:9999');
    expect(prefs.order.take(2), ['tags', 'title']);
    expect(prefs.order.toSet(), all);
    expect(prefs.widths['title'], TrackTablePreferences.minimum['title']);
    expect(prefs.widths['tags'], TrackTablePreferences.minimum['tags']);
    expect(prefs.widths.containsKey('album'), false);
    expect(prefs.widths.containsKey('by'), false);
    expect(prefs.widths['dur'], TrackTablePreferences.maximum['dur']);
  });

  test('reordering and resizing persist together, hidden columns retain their place', () {
    final initial = TrackTablePreferences(widths: {'title': 240, 'tags': 170});
    final moved = initial.move('tags', 'dur').move('title', 'album');
    final decoded = TrackTablePreferences.decode(moved.encodedOrder, moved.encodedWidths);
    expect(decoded.order, moved.order);
    expect(decoded.widths, initial.widths);
    expect(decoded.layout({'title', 'tags', 'dur'}, 500).order,
      moved.order.where({'title', 'tags', 'dur'}.contains));
    expect(decoded.move('not-a-column', 'title').order, decoded.order);
  });
}
