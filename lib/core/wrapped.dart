import 'dart:math';

import 'models.dart';

/// Cavey Wrapped: итоги года по своим прослушиваниям. Считается целиком на этом компьютере
/// из того же файла статуса, что и статистика в профиле (прослушивания и реальное время по дням).
/// Чистая логика без Flutter — проверяется тестами.

/// Прослушивания одного человека: день (ГГГГ-ММ-ДД) → трек → сколько раз / сколько мс
class ListenLog {
  final Map<String, Map<String, int>> plays;
  final Map<String, Map<String, int>> time;
  const ListenLog(this.plays, this.time);
}

class WrappedTrack {
  final Track track;
  final int plays;
  final int ms;
  const WrappedTrack(this.track, this.plays, this.ms);
}

class WrappedArtist {
  final String name;
  final int ms;
  final int plays;

  /// Самый слушаемый трек этого исполнителя
  final Track top;

  /// Доля от всего наслушанного за год, 0..1
  final double share;
  const WrappedArtist(this.name, this.ms, this.plays, this.top, this.share);
}

class WrappedAlbum {
  final String title;
  final String artist;
  final Track sample;
  final int ms;
  final int tracksHeard;
  const WrappedAlbum(this.title, this.artist, this.sample, this.ms, this.tracksHeard);
}

/// «Статус в музыке» — как статус отношений
class SoundStatus {
  final String id;
  final String title;
  final String text;
  const SoundStatus(this.id, this.title, this.text);
}

/// Человек из компании, чей вкус ближе всего
class AudioTwin {
  final String email;

  /// Похожесть вкуса, 0..1
  final double match;

  /// Общие исполнители, самые важные первыми
  final List<String> shared;

  /// Подарок: трек, который двойник слушал больше всего, а ты — ещё нет (или его любимый)
  final Track? gift;
  const AudioTwin(this.email, this.match, this.shared, this.gift);
}

class WrappedStats {
  final int year;
  final int totalMs;
  final int totalPlays;
  final int daysListened;
  final String? bestDay;
  final int bestDayMs;

  /// По месяцам (январь — первый), мс
  final List<int> byMonth;
  final WrappedTrack? intro;
  final String? introDay;
  final List<WrappedTrack> topTracks;
  final List<WrappedArtist> topArtists;
  final WrappedAlbum? topAlbum;
  final int uniqueTracks;
  final int uniqueArtists;
  final SoundStatus status;

  /// «Возраст слушателя» и год, из которого больше всего музыки; null — мало треков с годом
  final int? listeningAge;
  final int? eraYear;
  final AudioTwin? twin;

  /// Место в компании по минутам (1 — больше всех) и сколько всего человек слушало в этом году
  final int? rank;
  final int people;

  /// Ты слушал своего главного исполнителя больше всех в компании
  final bool topFan;

  const WrappedStats({
    required this.year,
    required this.totalMs,
    required this.totalPlays,
    required this.daysListened,
    required this.bestDay,
    required this.bestDayMs,
    required this.byMonth,
    required this.intro,
    required this.introDay,
    required this.topTracks,
    required this.topArtists,
    required this.topAlbum,
    required this.uniqueTracks,
    required this.uniqueArtists,
    required this.status,
    required this.listeningAge,
    required this.eraYear,
    required this.twin,
    required this.rank,
    required this.people,
    required this.topFan,
  });

  int get minutes => totalMs ~/ 60000;

  /// Хватает ли данных на полноценные итоги
  bool get enough => totalPlays >= 5 && topTracks.isNotEmpty;
}

const soundStatuses = <SoundStatus>[
  SoundStatus('taken', 'В отношениях', 'Один исполнитель занял твоё сердце и плейлисты. Остальные даже не пытались.'),
  SoundStatus('repeat', 'Всё серьёзно', 'Один трек на повторе так часто, что пора знакомить его с родителями.'),
  SoundStatus('searching', 'В активном поиске', 'Каждый день новые имена. Ты не изменяешь — ты исследуешь.'),
  SoundStatus('open', 'Свободные отношения', 'Любишь многих понемногу, и никто не ревнует.'),
  SoundStatus('complicated', 'Всё сложно', 'То пропадаешь, то слушаешь сутками. Ваша с музыкой история — сериал.'),
  SoundStatus('steady', 'Стабильно вместе', 'Музыка рядом почти каждый день. Тихая, надёжная любовь.'),
];

SoundStatus _status(String id) => soundStatuses.firstWhere((s) => s.id == id);

/// Ключ дня «ГГГГ-ММ-ДД»
String wrappedDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Только дни нужного года, id треков — через объединения дубликатов
Map<String, Map<String, int>> _yearOnly(Map<String, Map<String, int>> src, int year, String Function(String) resolve) {
  final prefix = '$year-';
  final out = <String, Map<String, int>>{};
  src.forEach((day, tracks) {
    if (!day.startsWith(prefix)) return;
    final m = <String, int>{};
    tracks.forEach((id, n) {
      if (n <= 0) return;
      final r = resolve(id);
      m[r] = (m[r] ?? 0) + n;
    });
    if (m.isNotEmpty) out[day] = m;
  });
  return out;
}

Map<String, int> _sum(Map<String, Map<String, int>> days) {
  final out = <String, int>{};
  for (final d in days.values) {
    d.forEach((id, n) => out[id] = (out[id] ?? 0) + n);
  }
  return out;
}

String _artistKey(String name) => name.trim().toLowerCase();

/// Время по исполнителям (ключ — имя в нижнем регистре). Без учёта времени — по прослушиваниям
Map<String, double> _artistWeights(Map<String, int> time, Map<String, int> plays, Track? Function(String) track) {
  final out = <String, double>{};
  final src = time.isNotEmpty ? time : plays;
  src.forEach((id, v) {
    final t = track(id);
    if (t == null) return;
    for (final a in t.artists) {
      final k = _artistKey(a);
      out[k] = (out[k] ?? 0) + v / t.artists.length;
    }
  });
  return out;
}

double _cosine(Map<String, double> a, Map<String, double> b) {
  var dot = 0.0, na = 0.0, nb = 0.0;
  a.forEach((k, v) {
    na += v * v;
    final w = b[k];
    if (w != null) dot += v * w;
  });
  for (final v in b.values) {
    nb += v * v;
  }
  if (na == 0 || nb == 0) return 0;
  return dot / (sqrt(na) * sqrt(nb));
}

/// Итоги [year] для [me]. [others] — остальные люди из компании (для двойника и места в компании)
WrappedStats computeWrapped({
  required int year,
  required ListenLog me,
  Map<String, ListenLog> others = const {},
  required Track? Function(String id) track,
  String Function(String id)? resolve,
  DateTime? now,
}) {
  final res = resolve ?? (String id) => id;
  final plays = _yearOnly(me.plays, year, res);
  final time = _yearOnly(me.time, year, res);
  final playTotals = _sum(plays);
  final timeTotals = _sum(time);

  // Треки, которых больше нет в библиотеке, не показываем, но время за них засчитываем
  var totalMs = 0;
  for (final v in timeTotals.values) {
    totalMs += v;
  }
  var totalPlays = 0;
  for (final v in playTotals.values) {
    totalPlays += v;
  }
  // Старые записи без учёта времени: считаем по длительности трека
  if (totalMs == 0 && totalPlays > 0) {
    playTotals.forEach((id, n) {
      final d = track(id)?.durationMs ?? 180000;
      timeTotals[id] = d * n;
      totalMs += d * n;
    });
  }

  // Дни
  final dayMs = <String, int>{};
  final allDays = {...plays.keys, ...time.keys};
  for (final d in allDays) {
    var ms = 0;
    for (final v in (time[d] ?? const <String, int>{}).values) {
      ms += v;
    }
    if (ms == 0) {
      (plays[d] ?? const <String, int>{}).forEach((id, n) => ms += (track(id)?.durationMs ?? 180000) * n);
    }
    dayMs[d] = ms;
  }
  String? bestDay;
  var bestDayMs = 0;
  dayMs.forEach((d, ms) {
    if (ms > bestDayMs) {
      bestDay = d;
      bestDayMs = ms;
    }
  });
  final byMonth = List<int>.filled(12, 0);
  dayMs.forEach((d, ms) {
    final m = int.tryParse(d.substring(5, 7));
    if (m != null && m >= 1 && m <= 12) byMonth[m - 1] += ms;
  });

  // Первый трек года: самый первый день, на нём — то, что слушали больше всего
  WrappedTrack? intro;
  String? introDay;
  final sortedDays = allDays.toList()..sort();
  for (final d in sortedDays) {
    final cand = <String, int>{...?time[d]};
    (plays[d] ?? const <String, int>{}).forEach((id, n) => cand.putIfAbsent(id, () => n));
    final known = cand.entries.where((e) => track(e.key) != null).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (known.isEmpty) continue;
    final id = known.first.key;
    intro = WrappedTrack(track(id)!, playTotals[id] ?? 0, timeTotals[id] ?? 0);
    introDay = d;
    break;
  }

  // Треки года: по прослушиваниям, при равенстве — по времени
  final ids = {...playTotals.keys, ...timeTotals.keys}.where((id) => track(id) != null).toList()
    ..sort((a, b) {
      final p = (playTotals[b] ?? 0).compareTo(playTotals[a] ?? 0);
      return p != 0 ? p : (timeTotals[b] ?? 0).compareTo(timeTotals[a] ?? 0);
    });
  final topTracks = [for (final id in ids.take(5)) WrappedTrack(track(id)!, playTotals[id] ?? 0, timeTotals[id] ?? 0)];

  // Исполнители
  final artistMs = <String, double>{};
  final artistPlays = <String, int>{};
  final artistName = <String, String>{};
  final artistTop = <String, String>{};
  for (final id in ids) {
    final t = track(id)!;
    for (final a in t.artists) {
      final k = _artistKey(a);
      artistName.putIfAbsent(k, () => a);
      artistMs[k] = (artistMs[k] ?? 0) + (timeTotals[id] ?? 0) / t.artists.length;
      artistPlays[k] = (artistPlays[k] ?? 0) + (playTotals[id] ?? 0);
      artistTop.putIfAbsent(k, () => id); // ids уже отсортированы: первый — самый слушаемый
    }
  }
  final artistKeys = artistMs.keys.toList()
    ..sort((a, b) {
      final c = artistMs[b]!.compareTo(artistMs[a]!);
      return c != 0 ? c : (artistPlays[b] ?? 0).compareTo(artistPlays[a] ?? 0);
    });
  final topArtists = [
    for (final k in artistKeys.take(5))
      WrappedArtist(artistName[k]!, artistMs[k]!.round(), artistPlays[k] ?? 0, track(artistTop[k]!)!,
          totalMs == 0 ? 0 : artistMs[k]! / totalMs),
  ];

  // Альбом года
  final albumMs = <String, int>{};
  final albumTracks = <String, Set<String>>{};
  final albumSample = <String, String>{};
  for (final id in ids) {
    final t = track(id)!;
    if (t.album.isEmpty) continue;
    final k = t.albumKey;
    albumMs[k] = (albumMs[k] ?? 0) + (timeTotals[id] ?? 0);
    albumTracks.putIfAbsent(k, () => {}).add(id);
    albumSample.putIfAbsent(k, () => id);
  }
  WrappedAlbum? topAlbum;
  if (albumMs.isNotEmpty) {
    final k = albumMs.entries.reduce((a, b) => b.value > a.value ? b : a).key;
    final s = track(albumSample[k]!)!;
    topAlbum = WrappedAlbum(s.displayAlbum, s.albumArtist.isNotEmpty ? s.albumArtist : s.displayArtist, s, albumMs[k]!,
        albumTracks[k]!.length);
  }

  // Статус
  final today = now ?? DateTime.now();
  final daysInYear = today.year == year
      ? today.difference(DateTime(year, 1, 1)).inDays + 1
      : DateTime(year + 1, 1, 1).difference(DateTime(year, 1, 1)).inDays;
  // Учёт мог начаться посреди года: постоянство считаем от первого дня с музыкой
  final firstDay = sortedDays.isEmpty ? null : DateTime.tryParse(sortedDays.first);
  final span = firstDay == null
      ? daysInYear
      : max(1, (today.year == year ? today : DateTime(year, 12, 31)).difference(firstDay).inDays + 1);
  final topShare = topArtists.isEmpty ? 0.0 : topArtists.first.share;
  final topTrackShare = totalPlays == 0 || topTracks.isEmpty ? 0.0 : topTracks.first.plays / totalPlays;
  final variety = totalPlays == 0 ? 0.0 : artistKeys.length / totalPlays;
  final active = byMonth.where((m) => m > 0).toList()..sort();
  final uneven = active.length >= 3 && active.last >= active[active.length ~/ 2] * 3;
  final SoundStatus status;
  if (topShare >= 0.3) {
    status = _status('taken');
  } else if (topTrackShare >= 0.12 && (topTracks.isNotEmpty && topTracks.first.plays >= 5)) {
    status = _status('repeat');
  } else if (variety >= 0.45) {
    status = _status('searching');
  } else if (uneven) {
    status = _status('complicated');
  } else if (dayMs.length / span >= 0.5) {
    status = _status('steady');
  } else {
    status = _status('open');
  }

  // Возраст слушателя: из какого года больше всего музыки (по времени)
  int? listeningAge;
  int? eraYear;
  final years = <int, int>{};
  var withYear = 0;
  timeTotals.forEach((id, ms) {
    final y = int.tryParse((track(id)?.year ?? '').trim().split(RegExp(r'[^0-9]')).first);
    if (y == null || y < 1900 || y > year) return;
    years[y] = (years[y] ?? 0) + ms;
    withYear += ms;
  });
  if (totalMs > 0 && withYear >= totalMs * 0.3 && years.isNotEmpty) {
    // Медиана года выпуска, взвешенная по времени
    final ys = years.keys.toList()..sort();
    var acc = 0;
    var median = ys.first;
    for (final y in ys) {
      acc += years[y]!;
      if (acc * 2 >= withYear) {
        median = y;
        break;
      }
    }
    eraYear = median;
    // Как у Spotify: музыка, которую слушаешь, — из лет, когда тебе было около 18
    listeningAge = (year - median + 18).clamp(12, 80).toInt();
  }

  // Компания
  final myArtists = _artistWeights(timeTotals, playTotals, track);
  AudioTwin? twin;
  final myMinutes = totalMs;
  final scores = <int>[myMinutes];
  final topKey = artistKeys.isEmpty ? null : artistKeys.first;
  var topFan = topKey != null && others.isNotEmpty;
  others.forEach((email, log) {
    final p = _sum(_yearOnly(log.plays, year, res));
    final t = _sum(_yearOnly(log.time, year, res));
    var ms = 0;
    for (final v in t.values) {
      ms += v;
    }
    if (ms == 0 && p.isEmpty) return;
    scores.add(ms);
    final theirs = _artistWeights(t, p, track);
    if (topKey != null && (theirs[topKey] ?? 0) > (myArtists[topKey] ?? 0)) topFan = false;
    final match = _cosine(myArtists, theirs);
    if (match <= 0 || (twin != null && match <= twin!.match)) return;
    final shared = theirs.keys.where(myArtists.containsKey).toList()
      ..sort((a, b) => (myArtists[b]! * theirs[b]!).compareTo(myArtists[a]! * theirs[a]!));
    final theirIds = {...p.keys, ...t.keys}.where((id) => track(id) != null).toList()
      ..sort((a, b) {
        final c = (p[b] ?? 0).compareTo(p[a] ?? 0);
        return c != 0 ? c : (t[b] ?? 0).compareTo(t[a] ?? 0);
      });
    final giftId = theirIds.where((id) => !playTotals.containsKey(id) && !timeTotals.containsKey(id)).firstOrNull ??
        theirIds.firstOrNull;
    twin = AudioTwin(email, match, [for (final k in shared.take(3)) artistName[k] ?? k], giftId == null ? null : track(giftId));
  });
  scores.sort((a, b) => b.compareTo(a));
  final people = scores.length;
  final rank = people > 1 ? scores.indexOf(myMinutes) + 1 : null;

  return WrappedStats(
    year: year,
    totalMs: totalMs,
    totalPlays: totalPlays,
    daysListened: dayMs.length,
    bestDay: bestDay,
    bestDayMs: bestDayMs,
    byMonth: byMonth,
    intro: intro,
    introDay: introDay,
    topTracks: topTracks,
    topArtists: topArtists,
    topAlbum: topAlbum,
    uniqueTracks: ids.length,
    uniqueArtists: artistKeys.length,
    status: status,
    listeningAge: listeningAge,
    eraYear: eraYear,
    twin: twin,
    rank: rank,
    people: people,
    topFan: topFan && people > 1,
  );
}

typedef ScrobbleInput = ({String artist, String title, String album, int uts});
typedef LibMatch = String? Function(String artist, String title);

String _mkey(String s) => s.toLowerCase().trim();

/// Индекс библиотеки «исполнитель|название» → id: по нему скроббл Last.fm привязывается к своему треку
LibMatch buildLibMatch(Map<String, Track> tracks, Iterable<String> hidden, String Function(String) resolve) {
  final skip = hidden.toSet();
  final index = <String, String>{};
  for (final e in tracks.entries) {
    if (skip.contains(e.key)) continue;
    final t = e.value;
    index.putIfAbsent('${_mkey(t.artist)}|${_mkey(t.title)}', () => resolve(e.key));
  }
  return (artist, title) => index['${_mkey(artist)}|${_mkey(title)}'];
}

/// Вливает скроббли Last.fm (Spotify) в журнал прослушиваний. Совпавшие с библиотекой идут на её id
/// (складываются с локальными прослушиваниями), остальные — на синтетический id и показываются по названию,
/// без обложки. У скроббла нет длительности: берём длительность трека, для неизвестных — [defaultMs].
({ListenLog log, Map<String, Track> synthetic}) mergeScrobbles({
  required ListenLog base,
  required List<ScrobbleInput> scrobbles,
  required LibMatch match,
  required Track? Function(String id) libTrack,
  int defaultMs = 210000,
}) {
  final plays = {for (final e in base.plays.entries) e.key: {...e.value}};
  final time = {for (final e in base.time.entries) e.key: {...e.value}};
  final synthetic = <String, Track>{};
  for (final sc in scrobbles) {
    if (sc.artist.isEmpty || sc.title.isEmpty) continue;
    final day = wrappedDay(DateTime.fromMillisecondsSinceEpoch(sc.uts * 1000));
    final libId = match(sc.artist, sc.title);
    final String id;
    final int ms;
    if (libId != null) {
      id = libId;
      ms = libTrack(libId)?.durationMs ?? defaultMs;
    } else {
      id = 'lastfm:${_mkey(sc.artist)}|${_mkey(sc.title)}';
      synthetic.putIfAbsent(id,
          () => Track.fromJson(id, {'t': sc.title, 'a': sc.artist, if (sc.album.isNotEmpty) 'al': sc.album})..durationMs = defaultMs);
      ms = defaultMs;
    }
    (plays[day] ??= {})[id] = (plays[day]![id] ?? 0) + 1;
    (time[day] ??= {})[id] = (time[day]![id] ?? 0) + ms;
  }
  return (log: ListenLog(plays, time), synthetic: synthetic);
}

/// Итоги года с учётом скробблов Last.fm. [libTrack]/[resolve] — по библиотеке; синтетические треки
/// (которых в библиотеке нет) подставляются поверх
WrappedStats computeWrappedWith({
  required int year,
  required ListenLog me,
  Map<String, ListenLog> others = const {},
  required Track? Function(String id) libTrack,
  required String Function(String id) resolve,
  List<ScrobbleInput> scrobbles = const [],
  LibMatch? match,
  DateTime? now,
}) {
  final merged = mergeScrobbles(base: me, scrobbles: scrobbles, match: match ?? (_, __) => null, libTrack: libTrack);
  return computeWrapped(
    year: year,
    me: merged.log,
    others: others,
    track: (id) => merged.synthetic[id] ?? libTrack(id),
    resolve: (id) => merged.synthetic.containsKey(id) ? id : resolve(id),
    now: now,
  );
}

const monthsShort = ['ЯНВ', 'ФЕВ', 'МАР', 'АПР', 'МАЙ', 'ИЮН', 'ИЮЛ', 'АВГ', 'СЕН', 'ОКТ', 'НОЯ', 'ДЕК'];
const _monthsGen = [
  'января', 'февраля', 'марта', 'апреля', 'мая', 'июня',
  'июля', 'августа', 'сентября', 'октября', 'ноября', 'декабря'
];

/// «14 марта» из «2026-03-14»
String wrappedDate(String? day) {
  final d = day == null ? null : DateTime.tryParse(day);
  if (d == null) return '';
  return '${d.day} ${_monthsGen[d.month - 1]}';
}

/// Склонение: 1 минута, 2 минуты, 5 минут
String plural(int n, String one, String few, String many) {
  final a = n.abs() % 100;
  final b = a % 10;
  if (a >= 11 && a <= 14) return many;
  if (b == 1) return one;
  if (b >= 2 && b <= 4) return few;
  return many;
}

/// 12345 → «12 345»
String groupDigits(int n) {
  final s = n.abs().toString();
  final out = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) out.write(' ');
    out.write(s[i]);
  }
  return out.toString();
}
