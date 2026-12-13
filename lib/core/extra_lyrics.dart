import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../config.dart';
import 'lyrics.dart';
import 'models.dart';

class ExtraLyricsResult {
  final Lyrics lyrics;
  final Map<String, dynamic> cache;
  ExtraLyricsResult(this.lyrics, this.cache);
}

class ExtraLyrics {
  final http.Client client;
  final Directory dir;
  ExtraLyrics(this.client, this.dir);
  final Map<String, DateTime> _retryAfter = {};
  late final Future<String> _clientId = _loadId();

  Future<String> _loadId() async {
    await dir.create(recursive: true);
    final file = File([dir.path, 'liriqo-client-id'].join(Platform.pathSeparator));
    if (await file.exists()) {
      final old = (await file.readAsString()).trim();
      if (RegExp(r'^[a-f0-9]{32}$').hasMatch(old)) return old;
    }
    final random = Random.secure();
    final id = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    await file.writeAsString(id, flush: true);
    return id;
  }

  Future<Map?> _get(String host, String path, Map<String, String> query, {Map<String, String> headers = const {}, int seconds = 8}) async {
    final until = _retryAfter[host];
    if (until != null && DateTime.now().isBefore(until)) throw StateError('Provider in backoff');
    final response = await client.get(Uri.https(host, path, query), headers: {
      'Accept': 'application/json',
      'User-Agent': 'CavePlayer/' + (kAppVersion.isEmpty ? '0.4.6' : kAppVersion),
      ...headers,
    }).timeout(Duration(seconds: seconds));
    if (response.statusCode == 429 || response.statusCode == 503 || response.statusCode == 403) {
      final delay = int.tryParse(response.headers['retry-after'] ?? '') ??
          (response.statusCode == 403 ? 86400 : 60);
      _retryAfter[host] = DateTime.now().add(Duration(seconds: max(1, delay)));
    }
    if (response.statusCode == 404 || response.headers['x-cache-status'] == 'NEGATIVE_HIT') return null;
    if (response.statusCode != 200) throw StateError('Provider HTTP ' + response.statusCode.toString());
    if (response.bodyBytes.length > 4 * 1024 * 1024) throw const FormatException('Lyrics response too large');
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    if (data is! Map) throw const FormatException('Invalid lyrics response');
    return data;
  }

  Future<ExtraLyricsResult?> better(Track t, Duration duration, String provider) async {
    if (provider != 'qq' && provider != 'kugou') throw ArgumentError.value(provider);
    final data = await _get('api.betterlyrics.org', '/' + provider + '/getLyrics', {
      's': t.title.trim(), 'a': t.displayArtist.trim(), 'al': t.album.trim(), 'd': duration.inSeconds.toString(),
    });
    if (data == null) return null;
    final score = data['score'];
    if (score is num && (!score.isFinite || score < 0.8)) return null;
    final raw = data['lyrics'];
    if (raw is! String || raw.trim().isEmpty) return null;
    return fromCache({'provider': provider, 'raw': raw}, duration);
  }

  Future<ExtraLyricsResult?> liriqo(Track t, Duration duration) async {
    final data = await _get('api.liriqo-alfarrizi.my.id', '/v1/lyrics', {
      'title': t.title.trim(), 'artist': t.displayArtist.trim(),
      if (t.album.trim().isNotEmpty) 'album': t.album.trim(),
      if (duration > Duration.zero) 'duration': duration.inSeconds.toString(),
      'fast': '1',
    }, headers: {'X-Client-ID': await _clientId}, seconds: 12);
    if (data == null) return null;
    if (data['error'] != null) throw StateError('LiriQo returned an error');
    return parseLiriqo(data, t, duration);
  }

  static String _norm(String s) => s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  static bool _same(dynamic a, String b) => a is String && _norm(a) == _norm(b);
  static int? _ms(dynamic n) => n is num && n.isFinite && n >= 0 && n <= 86400000 ? n.round() : null;

  // Provider credits and standalone vocalist headings are not sung words.
  // Keep the original response in cache; normalize the rendered projection.
  static final _credit = RegExp(
    r'^\s*(?:lyrics?\s+by|composed\s+by|written\s+by|music\s+by|lyricist|composer|arranged\s+by|produced\s+by|作词|作曲|编曲|作詞|作曲者)\s*[:：]',
    caseSensitive: false);
  static final _speaker = RegExp(r'^\s*([\p{L}\p{N}][\p{L}\p{N} .&’\-]{0,39})\s+[:：]\s*$', unicode: true);

  static List<LyricLine> _normalize(List<LyricLine> lines) {
    final result = <LyricLine>[];
    String? speaker;
    for (final line in lines) {
      if (_credit.hasMatch(line.text)) continue;
      final heading = _speaker.firstMatch(line.text);
      if (heading != null) {
        speaker = heading.group(1)!.trim();
        continue;
      }
      result.add(LyricLine(line.at, line.text, line.words, line.end,
          line.background, line.speaker ?? speaker));
    }
    return result;
  }

  static int quality(Lyrics l) {
    if (l.instrumental || l.lines.isEmpty) return 0;
    if (!l.synced) return 1;
    return l.lines.any((line) => line.words?.isNotEmpty == true) ? 3 : 2;
  }

  static bool _valid(Lyrics l, Duration duration) {
    if (quality(l) == 0) return false;
    if (duration <= Duration.zero || !l.synced) return true;
    final limit = duration + const Duration(seconds: 3);
    return !l.lines.any((line) => line.at! > limit ||
        (line.vocalEnd != null && line.vocalEnd! > limit));
  }

  static ExtraLyricsResult? parseLiriqo(Map data, Track t, Duration duration) {
    final m = data['metadata'];
    if (m is! Map || !_same(m['title'], t.title) || !_same(m['artist'], t.displayArtist)) return null;
    final d = m['duration'];
    double? seconds;
    if (d is num && d.isFinite) {
      seconds = d.toDouble();
    } else if (d is String) {
      final parts = d.split(':');
      if (parts.length == 2) {
        final minutes = int.tryParse(parts[0]);
        final sec = double.tryParse(parts[1]);
        if (minutes != null && sec != null) seconds = minutes * 60 + sec;
      }
    }
    if (duration > Duration.zero && (seconds == null ||
        (seconds - duration.inMilliseconds / 1000).abs() > 5)) return null;
    final tracks = data['tracks'];
    final candidates = [if (data['primary'] is Map) data['primary'] as Map,
      if (tracks is List) ...tracks.whereType<Map>()];
    ExtraLyricsResult? best;
    for (final item in candidates) {
      final provider = item['provider'];
      if (provider is! String || provider.isEmpty) continue;
      final cache = <String, dynamic>{'provider': 'liriqo', 'track': item};
      final result = fromCache(cache, duration);
      if (result != null && (best == null || quality(result.lyrics) > quality(best.lyrics))) best = result;
    }
    return best;
  }

  static ExtraLyricsResult? fromCache(Map data, Duration duration) {
    final provider = data['provider'];
    Lyrics? lyrics;
    if (provider == 'qq' && data['raw'] is String) {
      lyrics = parseQrc(data['raw'] as String);
    } else if (provider == 'kugou' && data['raw'] is String) {
      lyrics = Lyrics.fromLrclib({'syncedLyrics': data['raw']})?.copyWith(origin: 'kugou');
    } else if (provider == 'liriqo' && data['track'] is Map) {
      lyrics = _parseTrack(data['track'] as Map);
    }
    if (lyrics == null) return null;
    lyrics = Lyrics(_normalize(lyrics.lines), synced: lyrics.synced,
        origin: lyrics.origin, instrumental: lyrics.instrumental, approx: lyrics.approx);
    if (!_valid(lyrics, duration)) return null;
    return ExtraLyricsResult(lyrics, Map<String, dynamic>.from(data));
  }

  static Lyrics? parseQrc(String raw) {
    if (raw.length > 2 * 1024 * 1024) return null;
    var body = raw;
    if (raw.trimLeft().startsWith('<')) {
      try {
        final doc = XmlDocument.parse(raw);
        final values = doc.descendants.whereType<XmlElement>()
            .map((e) => e.getAttribute('LyricContent')).whereType<String>();
        if (values.isEmpty) return null;
        body = values.first;
      } catch (_) { return null; }
    }
    final header = RegExp(r'\[(\d+),(\d+)\]');
    final token = RegExp(r'\((\d+),(\d+)\)');
    final lines = <LyricLine>[];
    final headers = header.allMatches(body).toList();
    for (var i = 0; i < headers.length; i++) {
      final h = headers[i];
      final start = int.tryParse(h[1]!);
      if (start == null || start > 86400000) continue;
      final rest = body.substring(h.end, i + 1 < headers.length ? headers[i + 1].start : body.length).trimRight();
      var pos = 0;
      final text = StringBuffer();
      final words = <KWord>[];
      for (final m in token.allMatches(rest)) {
        final value = rest.substring(pos, m.start);
        pos = m.end;
        final a = int.tryParse(m[1]!);
        final d = int.tryParse(m[2]!);
        final from = text.length;
        text.write(value);
        if (a != null && d != null && a >= 0 && d > 0 && a + d <= 86400000 && value.trim().isNotEmpty) {
          words.add(KWord(from, text.length, Duration(milliseconds: a), Duration(milliseconds: a + d)));
        }
      }
      if (pos < rest.length) text.write(rest.substring(pos));
      if (text.toString().trim().isNotEmpty && words.isNotEmpty) {
        final duration = int.tryParse(h[2]!);
        lines.add(LyricLine(Duration(milliseconds: start), text.toString(), words,
            duration != null && duration > 0 && start + duration <= 86400000
                ? Duration(milliseconds: start + duration) : null));
      }
    }
    if (lines.isEmpty) return null;
    lines.sort((a, b) => a.at!.compareTo(b.at!));
    final clean = _normalize(lines);
    return clean.isEmpty ? null : Lyrics(clean, synced: true, origin: 'qq');
  }

  static Lyrics? _parseTrack(Map item) {
    final origin = 'liriqo:' + (item['upstreamProvider'] ?? item['lyricsSource'] ?? item['provider'] ?? 'unknown').toString();
    final timed = item['timed'];
    final lines = <LyricLine>[];
    if (timed is List) {
      for (final row in timed.whereType<Map>()) {
        final text = row['text'];
        final start = _ms(row['start']);
        if (text is! String || text.trim().isEmpty || start == null || row['isInstrumental'] == true) continue;
        dynamic source = row['words'];
        final external = item['words'];
        final id = row['id'];
        if (source is! List && external is Map) source = external[id.toString()];
        if (source is! List && external is List && id is int && id >= 0 && id < external.length) source = external[id];
        final words = <KWord>[];
        var cursor = 0;
        if (source is List) {
          for (final word in source.whereType<Map>()) {
            final value = word['text'];
            final a = _ms(word['start']), b = _ms(word['end']);
            if (value is! String || value.isEmpty || a == null || b == null || b <= a) continue;
            final from = text.indexOf(value, cursor);
            if (from < 0 || text.substring(cursor, from).trim().isNotEmpty) { words.clear(); break; }
            cursor = from + value.length;
            words.add(KWord(from, cursor, Duration(milliseconds: a), Duration(milliseconds: b)));
          }
        }
        // Never invent timing for text missing from the provider's word array.
        if (text.substring(cursor).trim().isNotEmpty) words.clear();
        final end = _ms(row['end']);
        final background = row['isBackground'] == true || row['isBackgroundVocal'] == true || row['role'] == 'x-bg';
        final agent = row['agent'] ?? row['speaker'];
        lines.add(LyricLine(Duration(milliseconds: start), text, words.isEmpty ? null : words,
            end != null && end > start ? Duration(milliseconds: end) : null,
            background, agent is String ? agent : null));
      }
    }
    if (lines.isNotEmpty) {
      lines.sort((a, b) => a.at!.compareTo(b.at!));
      return Lyrics(lines, synced: true, origin: origin);
    }
    final plain = item['plain'];
    if (plain is String && plain.trim().isNotEmpty) {
      return Lyrics.fromLrclib({'plainLyrics': plain})?.copyWith(origin: origin);
    }
    return null;
  }
}
