import 'dart:convert';

import 'package:http/http.dart' as http;

import 'better_lyrics.dart';
import 'models.dart';

/// Public AMLL TTML DB API; no account or API key required.
class AmllLyrics {
  final http.Client client;
  DateTime? _retryAfter;
  AmllLyrics(this.client);

  static String _norm(String s) => s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static bool _has(dynamic names, String name) =>
      names is List && names.whereType<String>().any((s) => _norm(s) == _norm(name));

  Future<Map?> _get(String path, Map<String, String> query) async {
    if (_retryAfter != null && DateTime.now().isBefore(_retryAfter!)) {
      throw StateError('AMLL rate limit');
    }
    final response = await client.get(Uri.https('api.amll.dev', path, query),
        headers: {'Accept': 'application/json', 'User-Agent': 'CavePlayer'})
        .timeout(const Duration(seconds: 5));
    if (response.statusCode == 404) return null;
    if (response.statusCode == 429) {
      final seconds = int.tryParse(response.headers['retry-after'] ?? '') ?? 60;
      _retryAfter = DateTime.now().add(Duration(seconds: seconds > 0 ? seconds : 60));
    }
    if (response.statusCode != 200) throw StateError('AMLL HTTP ' + response.statusCode.toString());
    final root = jsonDecode(utf8.decode(response.bodyBytes));
    if (root is! Map || root['status'] != 200 || root['data'] is! Map) {
      throw const FormatException('Invalid AMLL response');
    }
    return root['data'] as Map;
  }

  Future<BetterLyricsResult?> fetch(Track track, Duration duration) async {
    final title = track.title.trim();
    final artist = track.displayArtist.trim();
    if (title.isEmpty || artist.isEmpty) return null;
    final data = await _get('/v1/lyrics/search', {
      'musicName': title, 'artistName': artist, 'pageSize': '20',
    });
    if (data == null) return null;
    final items = data['items'];
    if (items is! List) throw const FormatException('Invalid AMLL search results');
    final matches = items.whereType<Map>().where((item) =>
        item['id'] is int && _has(item['musicNames'], title) &&
        _has(item['artistNames'], artist)).toList();
    final album = track.album.trim();
    final candidates = [
      ...matches.where((item) => album.isNotEmpty && _has(item['albumNames'], album)),
      ...matches.where((item) => album.isEmpty || !_has(item['albumNames'], album)),
    ];
    // Bounded requests; a provider failure is not a permanent cache miss.
    for (final item in candidates.take(2)) {
      final song = await _get('/v1/lyrics/get', {'id': item['id'].toString()});
      if (song == null) continue;
      if (!_has(song['musicNames'], title) || !_has(song['artistNames'], artist)) continue;
      final raw = song['lyrics'];
      if (raw is! String || raw.isEmpty) continue;
      final lyrics = BetterLyrics.parse(raw, origin: 'amll');
      if (lyrics == null || !lyrics.synced || !lyrics.lines.any((l) => l.words?.isNotEmpty == true)) continue;
      if (duration > Duration.zero) {
        final limit = duration + const Duration(seconds: 3);
        if (lyrics.lines.any((l) => l.at! > limit ||
            (l.words?.any((w) => w.end > limit) ?? false))) continue;
      }
      return BetterLyricsResult(raw, lyrics);
    }
    return null;
  }
}
