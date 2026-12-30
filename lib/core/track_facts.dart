/// Темп и жанры прослушанных треков — для итогов года.
///
/// Темп и код записи (ISRC) даёт Deezer, жанры — MusicBrainz, открытая база с редактируемым сообществом списком
/// жанров. Сначала ищем по ISRC (это ровно та запись), потом по названию и исполнителю. Жанр самой записи точнее
/// жанра альбома, а тот — жанра исполнителя: что нашли, то и помечаем в [TrackFact.level].
///
/// Послушали без сети — трек ждёт в очереди в файле и узнаётся, когда связь вернётся.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import 'log.dart';
import 'models.dart';
import 'social.dart';
import 'store.dart';

class TrackFact {
  final double? bpm;

  /// По-английски, как в MusicBrainz; главный первым, не больше трёх
  final List<String> genres;

  /// Чей это жанр: track, album или artist; пусто — не нашли
  final String level;
  final DateTime at;
  const TrackFact(this.bpm, this.genres, this.level, this.at);

  /// Не всё нашли: через месяц спросим ещё раз, базу постоянно дополняют
  bool get complete => bpm != null && level == 'track';

  Map<String, dynamic> toJson() =>
      {if (bpm != null) 'b': bpm, if (genres.isNotEmpty) 'g': genres, if (level.isNotEmpty) 'l': level, 'at': at.toUtc().toIso8601String()};

  static TrackFact? fromJson(Object? j) {
    final at = j is Map ? DateTime.tryParse('${j['at']}') : null;
    if (j is! Map || at == null) return null;
    return TrackFact((j['b'] as num?)?.toDouble(), [for (final g in (j['g'] as List? ?? const [])) '$g'], '${j['l'] ?? ''}', at);
  }
}

typedef RecordingLookup = Future<({double? bpm, String isrc})?> Function(String artist, String title, {int? durationMs});

class TrackFacts {
  final AppStore store;
  final RecordingLookup recording;
  final http.Client _http;

  /// MusicBrainz разрешает один запрос в секунду с адреса
  final Duration gap;
  TrackFacts(this.store, this.recording, {http.Client? client, this.gap = const Duration(milliseconds: 1200)})
      : _http = client ?? http.Client();

  static const _file = 'track_facts.json';
  final Map<String, TrackFact> known = {};
  final Map<String, List<Object?>> _todo = {}; // id → исполнитель, название, длительность
  Future<void>? _loading;
  bool _running = false;
  Timer? _retry;

  void attach(SocialController social) {
    social.onListened = want;
    // То, что наслушали раньше, узнаём понемногу: до ста треков за запуск, самые любимые первыми
    Timer(const Duration(minutes: 2), () => unawaited(() async {
          await _load();
          social.myMostPlayed.where(_needs).take(100).toList().forEach(want);
        }()));
  }

  Future<void> _load() => _loading ??= () async {
        final j = await store.readJson(_file);
        if (j is! Map) return;
        (j['known'] as Map? ?? const {}).forEach((id, v) {
          final f = TrackFact.fromJson(v);
          if (f != null) known['$id'] = f;
        });
        (j['todo'] as Map? ?? const {}).forEach((id, v) {
          if (v is List && v.length == 3) _todo.putIfAbsent('$id', () => v);
        });
      }();

  Future<void> _save() => store.writeJson(_file, {'known': {for (final e in known.entries) e.key: e.value.toJson()}, 'todo': _todo});

  bool _needs(Track t) {
    if (t.artists.isEmpty || t.title.trim().isEmpty) return false;
    final f = known[t.id];
    return f == null || (!f.complete && DateTime.now().difference(f.at) > const Duration(days: 30));
  }

  void want(Track t) => unawaited(() async {
        await _load();
        if (!_needs(t) || _todo.containsKey(t.id)) return;
        _todo[t.id] = [t.artists.first, t.title, t.durationMs];
        await _save();
        await run();
      }()
          .catchError((Object e) => AppLog.warn('Темп и жанр', e)));

  /// Разбирает очередь по одному. Нет сети — оставляет её на потом
  Future<void> run() async {
    if (_running) return;
    _running = true;
    _retry?.cancel();
    var id = '';
    try {
      await _load();
      while (_todo.isNotEmpty) {
        id = _todo.keys.first;
        final [artist, title, ms] = _todo[id]!;
        final rec = await recording('$artist', '$title', durationMs: (ms as num?)?.toInt());
        final (genres, level) = await _genres('$artist', '$title', rec?.isrc ?? '');
        known[id] = TrackFact(rec?.bpm, genres, level, DateTime.now());
        _todo.remove(id);
        await _save();
      }
    } catch (e) {
      // В конец очереди: трек, на котором база спотыкается, не должен держать остальные
      final stuck = _todo.remove(id);
      if (stuck != null) _todo[id] = stuck;
      AppLog.info('Темп и жанр: продолжу позже ($e)');
      _retry = Timer(const Duration(minutes: 10), () => unawaited(run()));
    } finally {
      _running = false;
    }
  }

  static const _inc = 'genres+artist-credits+releases+release-groups';

  Future<(List<String>, String)> _genres(String artist, String title, String isrc) async {
    if (RegExp(r'^[A-Z]{2}[A-Z0-9]{3}\d{7}$').hasMatch(isrc)) {
      final j = await _mb('isrc/$isrc', {'inc': _inc});
      final got = pickGenres([for (final r in (j?['recordings'] as List? ?? const [])) if (r is Map) r]);
      if (got.$1.isNotEmpty) return got;
    }
    String q(String s) => s.replaceAll(RegExp(r'[\\"]'), ' ').trim();
    final found = await _mb('recording', {'query': 'recording:"${q(title)}" AND artist:"${q(artist)}"', 'limit': '3'});
    for (final r in (found?['recordings'] as List? ?? const [])) {
      if (r is! Map || ((r['score'] as num?) ?? 0) < 95) continue;
      final full = await _mb('recording/${r['id']}', {'inc': _inc});
      if (full != null) return pickGenres([full]);
    }
    return (const <String>[], '');
  }

  /// Самый точный уровень, на котором есть жанры; внутри — по числу голосов
  static (List<String>, String) pickGenres(List<Map> recordings) {
    List<String> top(Iterable<Object?> holders) {
      final votes = <String, int>{};
      for (final h in holders) {
        if (h is! Map) continue;
        for (final g in (h['genres'] as List? ?? const [])) {
          if (g is Map && '${g['name'] ?? ''}'.isNotEmpty) {
            votes['${g['name']}'] = (votes['${g['name']}'] ?? 0) + ((g['count'] as num?)?.toInt() ?? 0);
          }
        }
      }
      final names = votes.keys.where((n) => votes[n]! > 0).toList()
        ..sort((a, b) => votes[a] != votes[b] ? votes[b]!.compareTo(votes[a]!) : a.compareTo(b));
      return names.take(3).toList();
    }

    Iterable<Object?> list(Object? x) => x is List ? x : const [];
    final levels = <(String, Iterable<Object?>)>[
      ('track', recordings),
      // Один альбом бывает в десятке изданий — считаем его один раз
      ('album', {
        for (final r in recordings)
          for (final rel in list(r['releases']))
            if (rel is Map && rel['release-group'] is Map) (rel['release-group'] as Map)['id']: rel['release-group']
      }.values),
      ('artist', {
        for (final r in recordings)
          for (final c in list(r['artist-credit']))
            if (c is Map && c['artist'] is Map) (c['artist'] as Map)['id']: c['artist']
      }.values),
    ];
    for (final (level, holders) in levels) {
      final names = top(holders);
      if (names.isNotEmpty) return (names, level);
    }
    return (const <String>[], '');
  }

  Future<Map?> _mb(String path, Map<String, String> query) async {
    await Future<void>.delayed(gap);
    final res = await _http.get(Uri.https('musicbrainz.org', '/ws/2/$path', {...query, 'fmt': 'json'}), headers: {
      // База просит представляться: без этого запросы отклоняют
      'User-Agent': 'CaveyPlayer/${kAppVersion.isEmpty ? 'dev' : kAppVersion} ( https://github.com/Creative-Cave-uefn/Cavey-Player )',
      'Accept': 'application/json',
    }).timeout(const Duration(seconds: 20));
    if (res.statusCode == 404 || res.statusCode == 400) return null;
    if (res.statusCode != 200) throw http.ClientException('MusicBrainz ответил ${res.statusCode}');
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    return j is Map ? j : null;
  }
}
