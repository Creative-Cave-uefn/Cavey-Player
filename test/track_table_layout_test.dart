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
