import '../core/models.dart';
import '../core/track_tags.dart';

enum MobileTrackSort { added, title, artist, album, year, duration }

List<Track> filterMobileTracks(Iterable<Track> tracks, {
  required TagBook tags,
  String query = '',
  String artist = '',
  String year = '',
  bool likedOnly = false,
  bool Function(String)? isLiked,
  MobileTrackSort sort = MobileTrackSort.added,
  bool reverse = false,
  bool preserveOrder = false,
  int Function(Track)? addedAt,
}) {
  final parsed = parseTagQuery(query);
  final tagMatch = tagFilterFor(tags, parsed);
  final words = parsed.text.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  final artistKey = artist.trim().toLowerCase();
  final yearKey = year.trim();
  final out = <Track>[];
  for (final t in tracks) {
    if (likedOnly && !(isLiked?.call(t.id) ?? false)) continue;
    if (artistKey.isNotEmpty && !t.displayArtist.toLowerCase().contains(artistKey)
        && !t.artist.toLowerCase().contains(artistKey)) continue;
    if (yearKey.isNotEmpty && t.year != yearKey) continue;
    if (tagMatch != null && !tagMatch(t)) continue;
    final text = '${t.title} ${t.displayArtist} ${t.artist} ${t.displayAlbum} ${t.year}'.toLowerCase();
    if (words.every(text.contains)) out.add(t);
  }
  if (preserveOrder) return reverse ? out.reversed.toList() : out;
  String added(Track t) => t.added.isNotEmpty ? t.added : t.modified;
  int compare(Track a, Track b) => switch (sort) {
    MobileTrackSort.added => addedAt == null ? added(b).compareTo(added(a)) : addedAt(b).compareTo(addedAt(a)),
    MobileTrackSort.title => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
    MobileTrackSort.artist => a.displayArtist.toLowerCase().compareTo(b.displayArtist.toLowerCase()),
    MobileTrackSort.album => a.displayAlbum.toLowerCase().compareTo(b.displayAlbum.toLowerCase()),
    MobileTrackSort.year => (int.tryParse(b.year) ?? 0).compareTo(int.tryParse(a.year) ?? 0),
    MobileTrackSort.duration => (b.durationMs ?? 0).compareTo(a.durationMs ?? 0),
  };
  out.sort((a, b) {
    final primary = compare(a, b);
    if (primary != 0) return reverse ? -primary : primary;
    final title = a.title.toLowerCase().compareTo(b.title.toLowerCase());
    return title != 0 ? title : a.id.compareTo(b.id);
  });
  return out;
}
