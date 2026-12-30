// Сведения об исполнителях из интернета: фото, альбомы и новинки, 30-секундные
// отрывки — из открытого API Deezer (без ключа), короткое описание — из Википедии.
// Всё кэшируется на диске: повторно спрашиваем не чаще раза в день (альбомы)
// или в неделю (фото и описание), чтобы не упираться в ограничения сервисов.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'library.dart';
import 'log.dart';
import 'search_rank.dart';
import 'atomic_file.dart';

class WebArtist {
  final int id;
  final String name;
  final String picture;
  final int fans;
  final String link;
  const WebArtist(this.id, this.name, this.picture, this.fans, this.link);

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'pic': picture, 'fans': fans, 'link': link};
  static WebArtist fromDeezer(Map a) => WebArtist((a['id'] as num).toInt(), '${a['name']}',
      '${a['picture_xl'] ?? a['picture_big'] ?? a['picture_medium'] ?? ''}', (a['nb_fan'] as num?)?.toInt() ?? 0, '${a['link'] ?? ''}');

  static WebArtist fromJson(Map j) =>
      WebArtist((j['id'] as num).toInt(), '${j['name']}', '${j['pic'] ?? ''}', (j['fans'] as num?)?.toInt() ?? 0, '${j['link'] ?? ''}');
}

class WebAlbum {
  final int id;
  final String title;
  final String cover;
  final String date; // ГГГГ-ММ-ДД
  final String type; // album, single, ep, compile
  final String artist;
  final String link;
  final int artistId;
  final int tracks; // число треков, если известно
  const WebAlbum(this.id, this.title, this.cover, this.date, this.type, this.artist, this.link, {this.artistId = 0, this.tracks = 0});

  /// Deezer помечает релизы без настоящей даты заглушкой 2999-12-31: такую дату не показываем
  bool get hasRealDate {
    final d = released;
    return d != null && d.year <= DateTime.now().year + 2;
  }

  String get year => date.length >= 4 && hasRealDate ? date.substring(0, 4) : '';

  /// Дата для сортировки: заглушки уходят в самый низ, а не в начало списка «новые сверху»
  String get sortDate => hasRealDate ? date : '';

  /// У релиза есть настоящая обложка (у заглушек каталога Deezer адрес обложки без хэша)
  bool get hasCover => cover.isNotEmpty && !RegExp(r'/images/cover/(?:\d+x\d+[^/]*)?$').hasMatch(cover);

  /// Годится ли релиз для «Новинок»: дата в окне [since, сегодня + 60 дней] и есть обложка
  bool isFreshRelease(DateTime since, DateTime now) {
    final d = released;
    if (d == null || d.isBefore(since) || d.isAfter(now.add(const Duration(days: 60)))) return false;
    return hasCover;
  }
  String get typeLabel => switch (type) { 'single' => 'Сингл', 'ep' => 'EP', 'compile' => 'Сборник', _ => 'Альбом' };
  DateTime? get released => DateTime.tryParse(date);

  Map<String, dynamic> toJson() =>
      {'id': id, 't': title, 'c': cover, 'd': date, 'k': type, 'a': artist, 'l': link, 'ai': artistId, 'n': tracks};
  static WebAlbum fromJson(Map j) => WebAlbum((j['id'] as num).toInt(), '${j['t']}', '${j['c'] ?? ''}', '${j['d'] ?? ''}',
      '${j['k'] ?? 'album'}', '${j['a'] ?? ''}', '${j['l'] ?? ''}',
      artistId: (j['ai'] as num?)?.toInt() ?? 0, tracks: (j['n'] as num?)?.toInt() ?? 0);

  /// Из ответа Deezer (альбом в списке, в поиске или отдельно)
  static WebAlbum fromDeezer(Map x, {String artist = '', int artistId = 0}) {
    final a = x['artist'] as Map?;
    return WebAlbum(
      (x['id'] as num).toInt(),
      '${x['title'] ?? ''}',
      '${x['cover_xl'] ?? x['cover_big'] ?? x['cover_medium'] ?? ''}',
      '${x['release_date'] ?? ''}',
      '${x['record_type'] ?? 'album'}',
      a?['name'] != null ? '${a!['name']}' : artist,
      '${x['link'] ?? ''}',
      artistId: (a?['id'] as num?)?.toInt() ?? artistId,
      tracks: (x['nb_tracks'] as num?)?.toInt() ?? 0,
    );
  }
}

class WebTrack {
  final int id;
  final String title;
  final String artist;
  final String preview; // 30 секунд mp3, может быть пустым
  final int seconds;
  final String link;
  final int artistId;
  final int albumId;
  final String album;
  final String cover;

  /// Номер диска в альбоме (у многодисковых изданий), 1 — если не знаем
  final int disc;

  /// Популярность трека в Deezer (0, если неизвестна)
  final int rank;
  final int trackNumber;
  final String releaseDate;
  final String albumArtist;
  const WebTrack(this.id, this.title, this.artist, this.preview, this.seconds, this.link,
      {this.artistId = 0, this.albumId = 0, this.album = '', this.cover = '', this.disc = 1, this.rank = 0,
      this.trackNumber = 0, this.releaseDate = '', this.albumArtist = ''});

  /// Из ответа Deezer; [album] — если трек пришёл в составе альбома
  static WebTrack fromDeezer(Map x, {Map? album}) {
    final a = x['artist'] as Map?;
    final al = (x['album'] as Map?) ?? album;
    return WebTrack(
      (x['id'] as num).toInt(),
      '${x['title'] ?? ''}',
      '${a?['name'] ?? ''}',
      '${x['preview'] ?? ''}',
      (x['duration'] as num?)?.toInt() ?? 0,
      '${x['link'] ?? ''}',
      artistId: (a?['id'] as num?)?.toInt() ?? 0,
      albumId: (al?['id'] as num?)?.toInt() ?? 0,
      album: '${al?['title'] ?? ''}',
      cover: '${al?['cover_medium'] ?? al?['cover_big'] ?? ''}',
      disc: (x['disk_number'] as num?)?.toInt() ?? 1,
      rank: (x['rank'] as num?)?.toInt() ?? 0,
      trackNumber: (x['track_position'] as num?)?.toInt() ?? 0,
      releaseDate: '${al?['release_date'] ?? x['release_date'] ?? ''}',
      albumArtist: al?['artist'] is Map ? '${(al!['artist'] as Map)['name'] ?? ''}' : '',
    );
  }
}

class WebBio {
  final String text;
  final String url;
  const WebBio(this.text, this.url);
}

/// Новинка: альбом исполнителя из библиотеки, которого в библиотеке ещё нет
class NewRelease {
  final String artistKey;
  final WebAlbum album;
  const NewRelease(this.artistKey, this.album);
}

/// Online search results can update before every Deezer endpoint finishes.
typedef WebSearchResults = ({
  List<WebTrack> tracks,
  List<WebAlbum> albums,
  List<WebArtist> artists,
});

class WebInfoService extends ChangeNotifier {
  final Directory dir;
  final LibraryController lib;
  final http.Client _http = http.Client();

  WebInfoService(this.dir, this.lib) {
    unawaited(_load().then((_) => notifyListeners()));
  }

  static const _artistTtl = Duration(days: 7);
  static const _albumsTtl = Duration(hours: 20);

  // ---------- кэш на диске ----------

  Map<String, dynamic> _cache = {};
  bool _loaded = false;
  Timer? _saveTimer;

  File get _file => File('${dir.path}${Platform.pathSeparator}web_cache.json');

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (await _file.exists()) _cache = (jsonDecode(await _file.readAsString()) as Map).cast<String, dynamic>();
    } catch (_) {
      _cache = {};
    }
  }

  void _save() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), () async {
      try {
        // Кэш не растёт бесконечно: держим 4000 самых свежих записей
        if (_cache.length > 4000) {
          final keys = _cache.keys.toList()
            ..sort((a, b) => '${(_cache[a] as Map?)?['at'] ?? ''}'.compareTo('${(_cache[b] as Map?)?['at'] ?? ''}'));
          for (final k in keys.take(_cache.length - 4000)) {
            _cache.remove(k);
          }
        }
        await writeAtomic(_file, jsonEncode(_cache));
      } catch (e) {
        AppLog.warn('Не получилось сохранить кэш веб-сведений', e);
      }
    });
  }

  /// Запись есть и не устарела (значение может быть null — «не нашлось»)
  bool _isFresh(String key, Duration ttl) {
    final e = _cache[key];
    if (e is! Map) return false;
    final at = DateTime.tryParse('${e['at']}');
    return at != null && DateTime.now().difference(at) <= ttl;
  }

  Object? _value(String key) => (_cache[key] as Map?)?['v'];

  T? _fresh<T>(String key, Duration ttl, T Function(Object?) read) => _isFresh(key, ttl) ? read(_value(key)) : null;

  void _put(String key, Object? value) {
    _cache[key] = {'at': DateTime.now().toIso8601String(), 'v': value};
    _save();
  }

  // ---------- Deezer ----------

  // Deezer разрешает около 50 запросов за 5 секунд: не больше 4 одновременно и с паузой между ними.
  // Две очереди: важные запросы (новинки, страница исполнителя) идут первыми, фото для списка —
  // фоном. Фоновых ждёт не больше 24: фото строк, которые уже пролистали, просто отбрасываются.
  static const _parallel = 4;
  int _active = 0;
  final List<Completer<void>> _high = [];
  final List<Completer<void>> _low = [];
  DateTime _last = DateTime(0);

  Future<void> _slot(bool low) async {
    final busy = _active >= _parallel || (low && _high.isNotEmpty);
    if (!busy) {
      _active++;
    } else {
      final c = Completer<void>();
      if (low) {
        _low.add(c);
        // Свежие запросы — строки, которые сейчас на экране; отбрасываем самые старые (пролистанные)
        if (_low.length > 40) _low.removeAt(0).completeError(const _Dropped());
      } else {
        _high.add(c);
      }
      await c.future; // место передаётся из _free, счётчик уже учтён
    }
    final gap = const Duration(milliseconds: 120) - DateTime.now().difference(_last);
    if (gap > Duration.zero) await Future<void>.delayed(gap);
    _last = DateTime.now();
  }

  /// Состояние очереди к Deezer — для журнала
  String queueState() => 'запросов идёт: $_active, ждут: ${_high.length} важных и ${_low.length} фоновых, '
      'поисков в ожидании: ${_artistInflight.length}';

  void _free() {
    if (_high.isNotEmpty) {
      _high.removeAt(0).complete();
    } else if (_low.isNotEmpty) {
      _low.removeLast().complete(); // сначала то, что попросили последним — оно сейчас на экране
    } else {
      _active--;
    }
  }

  Future<Map> _deezer(String path, [Map<String, String>? q, bool low = false]) async {
    await _slot(low);
    try {
      try {
        return await _deezerRaw(path, q);
      } on _Quota {
        // Превысили частоту — Deezer просит подождать несколько секунд
        await Future<void>.delayed(const Duration(seconds: 5));
        return await _deezerRaw(path, q);
      }
    } finally {
      _free();
    }
  }

  Future<Map> _deezerRaw(String path, [Map<String, String>? q]) async {
    final res = await _http
        .get(Uri.https('api.deezer.com', path, q), headers: {'Accept-Language': 'ru,en'})
        .timeout(const Duration(seconds: 10));
    if (res.statusCode == 429) throw const _Quota();
    if (res.statusCode != 200) throw HttpException('Deezer ответил ${res.statusCode}');
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    if (j is! Map) throw const FormatException('Deezer: неожиданный ответ');
    final err = j['error'];
    if (err != null) {
      if (err is Map && (err['code'] == 4 || '${err['message']}'.toLowerCase().contains('quota'))) throw const _Quota();
      throw HttpException('Deezer: ${err is Map ? err['message'] : err}');
    }
    return j;
  }

  static String _key(String name) => name.trim().toLowerCase();
  static String _normTitle(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[\(\[][^\)\]]*[\)\]]'), ' ')
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  final Map<String, Future<WebArtist?>> _artistInflight = {};

  /// Уже известное (из кэша) — для мгновенного показа
  WebArtist? artistCached(String name) {
    if (!_loaded) return null;
    return _fresh<WebArtist?>('artist:${_key(name)}', _artistTtl, (v) => v is Map ? WebArtist.fromJson(v) : null);
  }

  /// Исполнитель на Deezer по точному совпадению имени (самый популярный из одноимённых).
  /// [low] — фоновый запрос (фото в списке). Ошибки сети не запоминаются и дают null
  Future<WebArtist?> artist(String name, {bool low = false}) async {
    try {
      return await _lookup(name, low);
    } on _Dropped {
      return null;
    } catch (e) {
      AppLog.warn('Deezer: не нашёл «$name»', e);
      return null;
    }
  }

  /// Одинаковые поиски объединяются, но важный не ждёт фоновый (тот может долго стоять
  /// в очереди или быть отброшен): тогда важный ищет сам и подменяет фоновый
  Future<WebArtist?> _lookup(String name, bool low) {
    final k = _key(name);
    final running = _artistInflight[k];
    if (running != null && (low || !_inflightLow.contains(k))) return running;
    late final Future<WebArtist?> f;
    f = _search(name, low).whenComplete(() {
      if (identical(_artistInflight[k], f)) {
        _artistInflight.remove(k);
        _inflightLow.remove(k);
      }
    });
    _artistInflight[k] = f;
    if (low) {
      _inflightLow.add(k);
    } else {
      _inflightLow.remove(k);
    }
    return f;
  }

  final Set<String> _inflightLow = {};

  /// Сведения об исполнителе уже есть (в том числе «не нашёлся») или их сейчас ищут
  bool artistKnownOrLoading(String name) => _isFresh('artist:${_key(name)}', _artistTtl) || _artistInflight.containsKey(_key(name));

  /// Сам поиск (без объединения одинаковых запросов): новинки зовут его напрямую,
  /// чтобы не ждать фоновый запрос фото того же исполнителя
  Future<WebArtist?> _search(String name, bool low) async {
        await _load();
        final key = 'artist:${_key(name)}';
        if (_isFresh(key, _artistTtl)) {
          final v = _value(key);
          return v is Map ? WebArtist.fromJson(v) : null;
        }
        final j = await _deezer('/search/artist', {'q': name, 'limit': '8'}, low);
        final list = [for (final a in (j['data'] as List? ?? const [])) if (a is Map) a];
        Map? best;
        for (final a in list) {
          if (_key('${a['name']}') == _key(name)) {
            if (best == null || ((a['nb_fan'] as num?) ?? 0) > ((best['nb_fan'] as num?) ?? 0)) best = a;
          }
        }
        final w = best == null
            ? null
            : WebArtist((best['id'] as num).toInt(), '${best['name']}', '${best['picture_xl'] ?? best['picture_big'] ?? ''}',
                (best['nb_fan'] as num?)?.toInt() ?? 0, '${best['link'] ?? ''}');
        _put(key, w?.toJson());
        notifyListeners();
        return w;
  }

  /// Альбомы и синглы исполнителя, новые сверху
  Future<List<WebAlbum>> albums(WebArtist a) => albumsOf(a.id, a.name);

  Future<List<WebAlbum>> albumsOf(int artistId, String artistName) async {
    await _load();
    final a = (id: artistId, name: artistName);
    final key = 'albums:${a.id}';
    final hit = _fresh(key, _albumsTtl, (v) => [for (final x in (v as List)) WebAlbum.fromJson(x as Map)]);
    if (hit != null) return hit;
    final j = await _deezer('/artist/${a.id}/albums', {'limit': '100'});
    final list = [
      for (final x in (j['data'] as List? ?? const []))
        if (x is Map)
          WebAlbum.fromDeezer(x, artist: a.name, artistId: a.id)
    ]..sort((p, q) => q.sortDate.compareTo(p.sortDate));
    _put(key, [for (final x in list) x.toJson()]);
    return list;
  }

  final Map<int, List<WebTrack>> _tracks = {};

  /// Треки альбома с отрывками
  /// Темп трека (удары в минуту) по Deezer, чтобы фон двигался в такт: быстрые треки — быстрее.
  /// null — Deezer не знает трек или темп. Ответ хранится, повторно не спрашиваем
  Future<double?> bpm(String artist, String title) async {
    try {
      return (await recording(artist, title))?.bpm;
    } catch (_) {
      return null; // нет сети — спросим в другой раз
    }
  }

  /// Та самая запись на Deezer: темп и ISRC (международный код записи, по нему её точно находят открытые базы).
  /// Берём только совпавшую по названию, исполнителю и длительности: первый попавшийся результат поиска бывает
  /// ремиксом или чужим кавером. null — такой записи нет. Ошибка сети пробрасывается
  Future<({double? bpm, String isrc})?> recording(String artist, String title, {int? durationMs}) async {
    await _load();
    final key = 'rec:${_key(artist)}|${_key(title)}|${durationMs == null ? '' : (durationMs / 1000).round()}';
    if (_isFresh(key, const Duration(days: 180))) {
      final v = _value(key);
      if (v is! Map) return null;
      return (bpm: (v['b'] as num?)?.toDouble(), isrc: '${v['i'] ?? ''}');
    }
    final q = 'artist:"${artist.replaceAll('"', '')}" track:"${title.replaceAll('"', '')}"';
    final j = await _deezer('/search/track', {'q': q, 'limit': '15'}, true);
    final id = pickRecording([for (final x in (j['data'] as List? ?? const [])) if (x is Map) x], artist, title, durationMs);
    if (id == null) {
      _put(key, 0);
      return null;
    }
    final t = await _deezer('/track/$id', null, true);
    final b = (t['bpm'] as num?)?.toDouble() ?? 0;
    final isrc = '${t['isrc'] ?? ''}';
    _put(key, {if (b > 0) 'b': b, 'i': isrc});
    return (bpm: b > 0 ? b : null, isrc: isrc);
  }

  /// Какой результат поиска — та же запись; null — ни один
  static int? pickRecording(List<Map> found, String artist, String title, int? durationMs) {
    final a = _normTitle(artist), t = _normTitle(title), full = _key(title);
    int? best;
    var bestScore = double.infinity;
    for (final x in found) {
      final id = (x['id'] as num?)?.toInt();
      final who = x['artist'] is Map ? _normTitle('${(x['artist'] as Map)['name'] ?? ''}') : '';
      if (id == null || who != a || _normTitle('${x['title'] ?? ''}') != t) continue;
      final sec = (x['duration'] as num?)?.toDouble() ?? 0;
      final off = durationMs == null || sec <= 0 ? 0.0 : (sec - durationMs / 1000).abs();
      if (off > 5) continue;
      final score = off + (_key('${x['title']}') == full ? 0 : 3); // «(Live)» и «(Remix)» — только если точнее нет
      if (score < bestScore) {
        bestScore = score;
        best = id;
      }
    }
    return best;
  }

  Future<List<WebTrack>> albumTracks(int albumId) async {
    final hit = _tracks[albumId];
    if (hit != null) return hit;
    final list = [for (final x in await _allAlbumTracks(albumId)) WebTrack.fromDeezer(x)];
    return _tracks[albumId] = list;
  }

  /// Все треки альбома: страница за страницей, пока не наберётся «total» (многодисковые издания — сотни треков)
  Future<List<Map>> _allAlbumTracks(int albumId, {Map? first, int? total}) async {
    final out = <Map>[];
    final seen = <Object?>{};
    void addAll(Map? page) {
      for (final x in (page?['data'] as List? ?? const [])) {
        if (x is Map && seen.add(x['id'])) out.add(x);
      }
    }

    final want = (first?['total'] as num?)?.toInt() ?? total;
    if (first != null && want != null && (first['data'] as List? ?? const []).length >= want) {
      addAll(first);
      return out;
    }
    var index = 0;
    for (var guard = 0; guard < 40; guard++) {
      final page = await _deezer('/album/$albumId/tracks', {'limit': '100', 'index': '$index'});
      final data = page['data'] as List? ?? const [];
      addAll(page);
      index += data.length;
      final all = (page['total'] as num?)?.toInt() ?? 0;
      if (data.isEmpty || index >= all) break;
    }
    if (out.isEmpty) addAll(first);
    return out;
  }

  // ---------- страницы исполнителя и альбома, поиск ----------

  final Map<int, WebArtist> _artistsById = {};
  final Map<int, List<WebTrack>> _top = {};
  final Map<int, List<WebArtist>> _related = {};
  final Map<int, (DateTime, List<WebTrack>)> _radio = {};

  /// «Радио» исполнителя: микс похожих песен разных артистов, который Deezer собирает по тому,
  /// что слушают вместе. Точнее, чем список похожих исполнителей. Каждый раз немного новый — держим 30 минут
  Future<List<WebTrack>> radio(int id, {bool low = true}) async {
    final hit = _radio[id];
    if (hit != null && DateTime.now().difference(hit.$1) < const Duration(minutes: 30)) return hit.$2;
    final j = await _deezer('/artist/$id/radio', {'limit': '50'}, low);
    final list = [for (final x in (j['data'] as List? ?? const [])) if (x is Map) WebTrack.fromDeezer(x)];
    _radio[id] = (DateTime.now(), list);
    return list;
  }
  final Map<int, WebAlbum> _albumsById = {};

  /// Исполнитель по id Deezer (для страниц из поиска и «Похожих»)
  Future<WebArtist> artistById(int id) async {
    final hit = _artistsById[id];
    if (hit != null) return hit;
    return _artistsById[id] = WebArtist.fromDeezer(await _deezer('/artist/$id'));
  }

  /// Популярные треки исполнителя (до 50)
  Future<List<WebTrack>> top(int id) async {
    final hit = _top[id];
    if (hit != null) return hit;
    final j = await _deezer('/artist/$id/top', {'limit': '50'});
    return _top[id] = [for (final x in (j['data'] as List? ?? const [])) if (x is Map) WebTrack.fromDeezer(x)];
  }

  /// Похожие исполнители
  Future<List<WebArtist>> related(int id) async {
    final hit = _related[id];
    if (hit != null) return hit;
    final j = await _deezer('/artist/$id/related', {'limit': '30'});
    return _related[id] = [for (final x in (j['data'] as List? ?? const [])) if (x is Map) WebArtist.fromDeezer(x)];
  }

  /// Альбом целиком: сведения и треки
  Future<(WebAlbum, List<WebTrack>)> albumById(int id) async {
    final known = _albumsById[id];
    final cached = _tracks[id];
    if (known != null && cached != null) return (known, cached);
    final j = await _deezer('/album/$id');
    final album = WebAlbum.fromDeezer(j);
    // В сведениях об альбоме только первые 25 треков; остальные диски догружаем страницами
    final tracks = [for (final x in await _allAlbumTracks(id, first: j['tracks'] as Map?, total: (j['nb_tracks'] as num?)?.toInt())) WebTrack.fromDeezer(x, album: j)];
    _albumsById[id] = album;
    _tracks[id] = tracks;
    return (album, tracks);
  }

  Future<WebTrack> catalogTrackById(int id) async =>
      WebTrack.fromDeezer(await _deezer('/track/$id'));

  /// Public playlists only; each page uses the existing API rate limiter.
  Future<({String title, List<WebTrack> tracks, bool truncated})> catalogPlaylistById(int id) async {
    final info = await _deezer('/playlist/$id');
    final tracks = <WebTrack>[];
    final seen = <int>{};
    var offset = 0;
    var truncated = false;
    final total = (info['nb_tracks'] as num?)?.toInt();
    for (var page = 0; page < 20; page++) {
      final result = await _deezer('/playlist/$id/tracks', {'limit': '100', 'index': '$offset'});
      final rows = result['data'] as List? ?? const [];
      if (rows.isEmpty) break;
      for (final row in rows) {
        if (row is! Map || row['id'] is! num) continue;
        final item = WebTrack.fromDeezer(row);
        if (seen.add(item.id)) tracks.add(item);
      }
      offset += rows.length;
      final count = (result['total'] as num?)?.toInt() ?? total;
      if ((count != null && offset >= count) || (count == null && rows.length < 100)) break;
      if (page == 19) truncated = true;
    }
    return (title: '${info['title'] ?? 'Deezer'}', tracks: tracks, truncated: truncated);
  }

  // Short-lived cache: returning to search does not fetch the same preview
  // links, album covers and artist records again.
  final Map<String, (DateTime, WebSearchResults)> _searchCache = {};
  static const searchTimeout = Duration(seconds: 7);

  /// Deliver tracks as soon as Deezer returns them. Album and artist requests
  /// continue independently, but never block a track preview from appearing.
  Future<WebSearchResults> search(String query, {void Function(WebSearchResults)? onUpdate}) async {
    final q = query.trim();
    if (q.isEmpty) {
      return (tracks: <WebTrack>[], albums: <WebAlbum>[], artists: <WebArtist>[]);
    }
    final key = q.toLowerCase();
    final cached = _searchCache[key];
    if (cached != null && DateTime.now().isBefore(cached.$1)) {
      onUpdate?.call(cached.$2);
      return cached.$2;
    }

    var tracks = <WebTrack>[];
    var albums = <WebAlbum>[];
    var artists = <WebArtist>[];
    WebSearchResults current() => (tracks: tracks, albums: albums, artists: artists);
    List<Map> data(Map j) => [
      for (final x in (j['data'] as List? ?? const []))
        if (x is Map) x,
    ];
    void publish() => onUpdate?.call(current());

    Future<void> loadTracks() async {
      try {
        final j = await _deezer('/search/track', {'q': q, 'limit': '30'})
            .timeout(searchTimeout);
        tracks = [for (final x in data(j)) WebTrack.fromDeezer(x)];
      } catch (e) {
        AppLog.warn('Deezer: поиск аудиопревью', e);
      }
      publish();
    }

    // Альбомы в двух порядках: по релевантности и по популярности; итоговый порядок считаем сами
    var albumsRelevance = <WebAlbum>[];
    var albumsRanking = <WebAlbum>[];
    Future<void> loadAlbums() async {
      Future<List<WebAlbum>> one(Map<String, String> params) async {
        try {
          final j = await _deezer('/search/album', {'q': q, ...params}).timeout(searchTimeout);
          return [for (final x in data(j)) WebAlbum.fromDeezer(x)];
        } catch (e) {
          AppLog.warn('Deezer: поиск альбомов', e);
          return <WebAlbum>[];
        }
      }

      final got = await Future.wait([one({'limit': '25'}), one({'limit': '25', 'order': 'RANKING'})]);
      albumsRelevance = got[0];
      albumsRanking = got[1];
      // Пока не пришли остальные списки, показываем как есть; точный порядок — когда всё готово
      albums = [...albumsRelevance, for (final a in albumsRanking) if (!albumsRelevance.any((x) => x.id == a.id)) a];
      publish();
    }

    Future<void> loadArtists() async {
      try {
        final j = await _deezer('/search/artist', {'q': q, 'limit': '12'})
            .timeout(searchTimeout);
        artists = [for (final x in data(j)) WebArtist.fromDeezer(x)];
      } catch (e) {
        AppLog.warn('Deezer: поиск исполнителей', e);
      }
      publish();
    }

    await Future.wait([loadTracks(), loadAlbums(), loadArtists()]);
    // Все три списка пришли: сначала популярные официальные релизы, каверы и фанатские версии ниже
    try {
      albums = rankAlbums(q, albumsRelevance, albumsRanking, tracks: tracks, artists: artists);
      tracks = rankTracks(q, tracks);
      artists = rankArtists(q, artists);
      publish();
    } catch (e) {
      AppLog.warn('Поиск: не получилось упорядочить результаты', e);
    }
    final result = current();
    if (_searchCache.length >= 30) _searchCache.remove(_searchCache.keys.first);
    _searchCache[key] = (
      DateTime.now().add(Duration(seconds:
          tracks.isEmpty && albums.isEmpty && artists.isEmpty ? 20 : 300)),
      result,
    );
    return result;
  }

  final Map<String, Future<WebAlbum?>> _findAlbum = {};

  /// Ищет в Deezer тот же альбом, что в библиотеке: название должно совпасть (без скобок, регистра и знаков),
  /// исполнитель — совпасть или входить в название исполнителя Deezer. Не нашёлся уверенно — null
  ///
  /// [haveTitles] — названия треков, которые уже есть в библиотеке в этом альбоме. Если исполнитель у альбома в
  /// Deezer другой (сборники, саундтреки: в библиотеке исполнители отдельных треков, в Deezer — составитель),
  /// ищем только по названию и берём альбом, в котором нашлись эти треки
  Future<WebAlbum?> findAlbum(String title, List<String> artists, {List<String> haveTitles = const []}) {
    final key = '${_normTitle(title)}|${artists.take(3).map(_key).join(',')}|${haveTitles.length}';
    return _findAlbum[key] ??= () async {
      final want = _normTitle(title);
      if (want.isEmpty) return null;
      final names = [for (final a in artists.take(3)) _normTitle(a)]..removeWhere((n) => n.isEmpty);
      bool artistOk(WebAlbum a) {
        final have = _normTitle(a.artist);
        if (names.isEmpty) return true;
        return names.any((n) => have == n || have.contains(n) || n.contains(have));
      }

      final queries = [
        if (names.isNotEmpty) 'artist:"${artists.first}" album:"$title"',
        '${artists.isEmpty ? '' : artists.first} $title'.trim(),
      ];
      for (final q in queries) {
        try {
          final j = await _deezer('/search/album', {'q': q, 'limit': '15'}, true);
          final list = [for (final x in (j['data'] as List? ?? const [])) if (x is Map) WebAlbum.fromDeezer(x)];
          // Самый полный вариант: у переизданий бывает больше треков
          final hits = list.where((a) => _normTitle(a.title) == want && artistOk(a)).toList()
            ..sort((a, b) => b.tracks.compareTo(a.tracks));
          if (hits.isNotEmpty) return hits.first;
        } catch (_) {
          return null;
        }
      }
      if (haveTitles.isNotEmpty) {
        try {
          final have = {for (final t in haveTitles) trackTitleKey(t)}..remove('');
          final j = await _deezer('/search/album', {'q': title, 'limit': '15'}, true);
          final list = [for (final x in (j['data'] as List? ?? const [])) if (x is Map) WebAlbum.fromDeezer(x)];
          final same = list.where((a) => _normTitle(a.title) == want).toList()..sort((a, b) => b.tracks.compareTo(a.tracks));
          for (final a in same.take(4)) {
            final tracks = await albumTracks(a.id);
            if (tracks.any((t) => have.contains(trackTitleKey(t.title)))) return a;
          }
        } catch (_) {
          return null;
        }
      }
      return null;
    }();
  }

  /// Нормализованное название трека для сравнения: без скобок («(Remastered)», «(feat. …)»), feat. и знаков
  static String trackTitleKey(String s) =>
      _normTitle(s.replaceAll(RegExp(r'\s+(feat\.?|ft\.?|featuring)\s+.*$', caseSensitive: false), ''));

  // ---------- что уже есть в библиотеке ----------

  /// Альбом уже есть у вас: совпадает название альбома у этого исполнителя
  /// или (для синглов) есть такая песня
  bool inLibrary(String artistKey, WebAlbum a) {
    final mine = lib.artist(artistKey);
    if (mine == null) return false;
    final want = _normTitle(a.title);
    if (want.isEmpty) return false;
    for (final t in mine.tracks) {
      if (_normTitle(t.displayAlbum) == want) return true;
    }
    if (a.type == 'single' || a.type == 'ep') {
      for (final t in mine.tracks) {
        if (_normTitle(t.title) == want) return true;
      }
    }
    return false;
  }

  /// Песня уже есть в библиотеке
  bool trackInLibrary(WebTrack t) => lib.existing(t.artist, t.title) != null;

  // ---------- Википедия ----------

  static final _musicWords = RegExp(
    r'музык|певе[цч]|певиц|рэп|рок|групп|исполнител|композитор|диджей|продюсер|гитарист|'
    r'singer|band|musician|rapper|composer|record producer|\bdj\b|songwriter|duo|group',
    caseSensitive: false,
  );

  WebBio? bioCached(String name) {
    if (!_loaded) return null;
    return _fresh<WebBio?>('bio:${_key(name)}', _artistTtl, (v) => v is Map ? WebBio('${v['t']}', '${v['u']}') : null);
  }

  /// Короткое описание из Википедии (сначала русской). Берём, только если статья про музыканта
  Future<WebBio?> bio(String name) async {
    await _load();
    final key = 'bio:${_key(name)}';
    if (_isFresh(key, _artistTtl)) {
      final v = _value(key);
      return v is Map ? WebBio('${v['t']}', '${v['u']}') : null;
    }
    WebBio? found;
    for (final lang in const ['ru', 'en']) {
      try {
        final res = await _http
            .get(Uri.https('$lang.wikipedia.org', '/api/rest_v1/page/summary/${Uri.encodeComponent(name.replaceAll(' ', '_'))}'))
            .timeout(const Duration(seconds: 10));
        if (res.statusCode != 200) continue;
        final j = jsonDecode(utf8.decode(res.bodyBytes));
        if (j is! Map || j['type'] != 'standard') continue;
        final desc = '${j['description'] ?? ''}';
        final text = '${j['extract'] ?? ''}'.trim();
        if (text.isEmpty || !_musicWords.hasMatch('$desc ${text.length > 300 ? text.substring(0, 300) : text}')) continue;
        final url = '${((j['content_urls'] as Map?)?['desktop'] as Map?)?['page'] ?? ''}';
        found = WebBio(text, url);
        break;
      } catch (_) {}
    }
    _put(key, found == null ? null : {'t': found.text, 'u': found.url});
    notifyListeners();
    return found;
  }

  // ---------- новинки ----------

  List<NewRelease> releases = const [];
  bool loadingReleases = false;
  int releasesDone = 0;
  int releasesTotal = 0;
  int releasesFailed = 0;
  String? releasesError;
  DateTime? releasesAt;
  bool _stop = false;

  /// Остановить проверку новинок (что успели найти — останется)
  void stopReleases() => _stop = true;

  /// Свежие (за [days] дней) альбомы и синглы исполнителей из библиотеки, которых у вас нет.
  /// Смотрим самых слушаемых в библиотеке исполнителей, не больше [maxArtists].
  Future<void> loadReleases({bool force = false, int days = 120, int maxArtists = 60}) async {
    if (loadingReleases) return;
    final at = releasesAt;
    if (!force && at != null && DateTime.now().difference(at) < const Duration(hours: 6)) return;
    loadingReleases = true;
    _stop = false;
    releasesError = null;
    releasesFailed = 0;
    releasesDone = 0;
    notifyListeners();
    try {
      await _load();
      final artists = List.of(lib.artists)
        ..removeWhere((a) => a.name == 'Неизвестный исполнитель')
        ..sort((a, b) => b.tracks.length.compareTo(a.tracks.length));
      final pick = artists.take(maxArtists).toList();
      releasesTotal = pick.length;
      notifyListeners();
      AppLog.info('Новинки: проверяю ${pick.length} исполнителей, ${queueState()}');
      // Сторож: если за 20 секунд никто не проверен — пишем в журнал, что творится с очередью
      Timer(const Duration(seconds: 20), () {
        if (loadingReleases && releasesDone == 0) AppLog.warn('Новинки: за 20 с ни одного исполнителя, ${queueState()}');
      });
      final since = DateTime.now().subtract(Duration(days: days));
      final out = <NewRelease>[];
      var i = 0;
      var failedInRow = 0;
      Future<void> worker() async {
        while (i < pick.length && !_stop && releasesError == null) {
          final a = pick[i++];
          try {
            // Один исполнитель — не дольше 30 секунд, что бы ни случилось
            await () async {
              final w = await _search(a.name, false);
              if (w == null) return;
              for (final al in await albums(w)) {
                if (!al.isFreshRelease(since, DateTime.now())) continue;
                if (!inLibrary(a.key, al)) out.add(NewRelease(a.key, al));
              }
            }()
                .timeout(const Duration(seconds: 30), onTimeout: () => throw TimeoutException('исполнитель ${a.name}: ${queueState()}'));
            failedInRow = 0;
          } catch (e) {
            releasesFailed++;
            failedInRow++;
            AppLog.warn('Новинки: ${a.name}', e);
            // Несколько ошибок подряд — Deezer недоступен, не ждём остальные таймауты
            if (failedInRow >= 4) releasesError = 'Deezer не отвечает: $e';
          }
          releasesDone++;
          // Показываем найденное по ходу, а не только в конце
          releases = _sorted(out);
          notifyListeners();
        }
      }

      await Future.wait([worker(), worker(), worker()]);
      releases = _sorted(out);
      // Проверили почти всех — помним результат 6 часов; иначе в следующий раз проверим снова
      if (releasesError == null && !_stop && releasesFailed <= releasesTotal ~/ 5) releasesAt = DateTime.now();
      AppLog.info('Новинки: проверено $releasesDone из $releasesTotal, ошибок $releasesFailed, найдено ${releases.length}'
          '${_stop ? ' (остановлено)' : ''}${releasesError != null ? ' — $releasesError' : ''}');
    } catch (e) {
      releasesError = '$e';
      AppLog.warn('Новинки', e);
    } finally {
      loadingReleases = false;
      notifyListeners();
    }
  }

  static List<NewRelease> _sorted(List<NewRelease> out) {
    final list = List.of(out)..sort((a, b) => b.album.sortDate.compareTo(a.album.sortDate));
    // Один релиз мог найтись у нескольких соавторов
    final seen = <int>{};
    return [for (final r in list) if (seen.add(r.album.id)) r];
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _http.close();
    super.dispose();
  }
}

/// Фоновый запрос отброшен из очереди (строку уже пролистали)
class _Dropped implements Exception {
  const _Dropped();
}

/// Deezer просит снизить частоту запросов
class _Quota implements Exception {
  const _Quota();
  @override
  String toString() => 'Deezer: слишком много запросов';
}
