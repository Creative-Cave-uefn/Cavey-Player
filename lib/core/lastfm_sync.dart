/// Синхронизация статистики с Last.fm — автономный источник прослушиваний Spotify.
///
/// Spotify своего «push» не даёт, читать можно только опросом. Но Last.fm, если один раз подключить в нём Spotify
/// (last.fm/settings/applications → Spotify Scrobbling), сам пишет всё, что человек слушает в Spotify, со своих
/// серверов и с любого устройства. Нам остаётся читать его скроббли через открытый метод `user.getRecentTracks`
/// (ключ уже есть, вход не нужен — скроббли публичны). Так история копится, даже когда Cavey закрыт.
///
/// Берём только новое: храним время последнего скроббла и запрашиваем `from = последнее + 1`. Скроббли лежат
/// локально (`lastfm_scrobbles.jsonl`), по ним считаются итоги года. Полная старая история добирается разовым
/// импортом выгрузки Spotify — это отдельно.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../config.dart';
import 'log.dart';

/// Есть ли в сборке ключ Last.fm (без него перенос недоступен)
bool get kLastFmKeyPresent => kLastFmKey.isNotEmpty;

/// Одно прослушивание из Last.fm
class Scrobble {
  /// Когда, секунды Unix (UTC)
  final int uts;
  final String artist;
  final String track;
  final String album;
  const Scrobble(this.uts, this.artist, this.track, this.album);

  /// Устойчивый ключ против дублей: время + трек
  String get key => '$uts|${track.toLowerCase()}';

  Map<String, dynamic> toJson() => {'t': uts, 'a': artist, 'n': track, if (album.isNotEmpty) 'al': album};

  static Scrobble? fromJson(Object? j) {
    if (j is! Map) return null;
    final uts = (j['t'] as num?)?.toInt() ?? 0;
    final artist = '${j['a'] ?? ''}'.trim(), track = '${j['n'] ?? ''}'.trim();
    if (uts <= 0 || artist.isEmpty || track.isEmpty) return null;
    return Scrobble(uts, artist, track, '${j['al'] ?? ''}'.trim());
  }

  /// Элемент ответа Last.fm → скроббл; null для «сейчас играет» (нет даты) и мусора
  static Scrobble? fromApi(Object? j) {
    if (j is! Map) return null;
    if ((j['@attr'] as Map?)?['nowplaying'] == 'true') return null; // ещё играет, не засчитываем
    final date = j['date'];
    final uts = date is Map ? int.tryParse('${date['uts'] ?? ''}') : null;
    if (uts == null || uts <= 0) return null;
    String text(Object? v) => v is Map ? '${v['name'] ?? v['#text'] ?? ''}'.trim() : '$v'.trim();
    final artist = text(j['artist']), track = '${j['name'] ?? ''}'.trim();
    if (artist.isEmpty || track.isEmpty) return null;
    return Scrobble(uts, artist, track, text(j['album']));
  }
}

class LastfmSync {
  /// Папка для файла скробблов (например, store.sub('lastfm'))
  final Directory dir;

  /// Имя пользователя Last.fm; пусто — синхронизация выключена
  final String Function() user;

  /// Сохранить сдвинувшийся курсор (время последнего скроббла)
  final Future<void> Function(int lastUts) saveCursor;

  /// Последнее сохранённое время, с которого продолжаем
  final int Function() cursor;

  final http.Client _http;
  final Duration gap;

  /// Сколько страниц по 200 за один проход: у активного слушателя первая синхронизация большая, добираем в следующие
  final int maxPagesPerRun;

  LastfmSync({
    required this.dir,
    required this.user,
    required this.cursor,
    required this.saveCursor,
    http.Client? client,
    this.gap = const Duration(milliseconds: 400),
    this.maxPagesPerRun = 40,
  }) : _http = client ?? http.Client();

  File get _file => File('${dir.path}${Platform.pathSeparator}scrobbles.jsonl');
  bool _running = false;
  Timer? _timer;
  Timer? _retry;

  /// Доступна ли синхронизация
  bool get enabled => kLastFmKey.isNotEmpty && user().trim().isNotEmpty;

  /// Запускает периодический опрос. Last.fm пишет Spotify и так, поэтому часа хватает; при старте — сразу
  void start() {
    if (!enabled) return;
    unawaited(syncNow());
    _timer ??= Timer.periodic(const Duration(minutes: 30), (_) => unawaited(syncNow()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _retry?.cancel();
  }

  /// Подключили новый аккаунт: начинаем с начала текущего года (для итогов), полную историю добирает импорт выгрузки
  Future<void> connect(String username) async {
    stop();
    final from = DateTime(DateTime.now().toUtc().year).millisecondsSinceEpoch ~/ 1000 - 1;
    await saveCursor(from);
    start();
  }

  Future<void> syncNow() async {
    if (_running || !enabled) return;
    _running = true;
    _retry?.cancel();
    try {
      final from = cursor();
      final fetched = await _fetch(from);
      if (fetched.isEmpty) return;
      final added = await _append(fetched);
      final newest = fetched.map((s) => s.uts).reduce((a, b) => a > b ? a : b);
      if (newest > from) await saveCursor(newest);
      if (added > 0) AppLog.info('Last.fm: получено новых прослушиваний — $added');
    } catch (e) {
      // Нет сети или Last.fm не ответил — попробуем позже, курсор не трогаем
      AppLog.info('Last.fm: синхронизация отложена ($e)');
      _retry = Timer(const Duration(minutes: 10), () => unawaited(syncNow()));
    } finally {
      _running = false;
    }
  }

  /// Скроббли с [from] (не включая), новое поверх старого. Идём по страницам, пока они есть или не упёрлись в предел
  Future<List<Scrobble>> _fetch(int from) async {
    final out = <Scrobble>[];
    final name = user().trim();
    var page = 1, pages = 1;
    while (page <= pages && page <= maxPagesPerRun) {
      final j = await _call({
        'method': 'user.getRecentTracks',
        'user': name,
        'from': '${from + 1}',
        'limit': '200',
        'page': '$page',
        'extended': '1',
      });
      final rt = j['recenttracks'];
      if (rt is! Map) break;
      final list = rt['track'];
      for (final t in (list is List ? list : (list == null ? const [] : [list]))) {
        final s = Scrobble.fromApi(t);
        if (s != null && s.uts > from) out.add(s);
      }
      pages = int.tryParse('${(rt['@attr'] as Map?)?['totalPages'] ?? '1'}') ?? 1;
      page++;
    }
    return out;
  }

  Future<Map> _call(Map<String, String> params) async {
    await Future<void>.delayed(gap); // не чаще разумного: у Last.fm есть предел частоты
    final res = await _http.get(
      Uri.https('ws.audioscrobbler.com', '/2.0/', {...params, 'api_key': kLastFmKey, 'format': 'json'}),
    ).timeout(const Duration(seconds: 20));
    if (res.statusCode == 429) throw http.ClientException('Last.fm: слишком часто');
    if (res.statusCode != 200) throw http.ClientException('Last.fm ответил ${res.statusCode}');
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    if (j is! Map) throw const FormatException('Last.fm: не JSON');
    final err = (j['error'] as num?)?.toInt();
    if (err != null) throw http.ClientException('Last.fm: ${j['message'] ?? 'ошибка $err'}');
    return j;
  }

  /// Дописывает новые скроббли, пропуская уже известные. Перевод строки и в начале: оборванная запись не испортит эту
  Future<int> _append(List<Scrobble> scrobbles) async {
    final seen = {for (final s in await read()) s.key};
    final fresh = <Scrobble>[];
    for (final s in scrobbles) {
      if (seen.add(s.key)) fresh.add(s);
    }
    if (fresh.isEmpty) return 0;
    fresh.sort((a, b) => a.uts.compareTo(b.uts));
    final text = fresh.map((s) => jsonEncode(s.toJson())).join('\n');
    await dir.create(recursive: true);
    await _file.writeAsString('\n$text', mode: FileMode.append, flush: true);
    return fresh.length;
  }

  /// Все скроббли, по времени
  Future<List<Scrobble>> read() async {
    if (!await _file.exists()) return [];
    final raw = utf8.decode(await _file.readAsBytes(), allowMalformed: true);
    final byKey = <String, Scrobble>{};
    for (final line in const LineSplitter().convert(raw)) {
      if (line.isEmpty) continue;
      try {
        final s = Scrobble.fromJson(jsonDecode(line));
        if (s != null) byKey[s.key] = s;
      } on FormatException {
        continue; // оборванная строка
      }
    }
    return byKey.values.toList()..sort((a, b) => a.uts.compareTo(b.uts));
  }

  /// Прослушивания нужного года (местное время устройства) — для итогов
  Future<List<Scrobble>> yearScrobbles(int year) async => [
        for (final s in await read())
          if (DateTime.fromMillisecondsSinceEpoch(s.uts * 1000).year == year) s
      ];

  /// Забыли аккаунт: чистим курсор и накопленное
  Future<void> forget() async {
    stop();
    await saveCursor(0);
    try {
      if (await _file.exists()) await _file.delete();
    } catch (_) {}
  }
}
