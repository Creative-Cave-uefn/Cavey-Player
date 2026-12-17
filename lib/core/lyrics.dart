// Тексты песен из открытой базы LRCLIB (lrclib.net). Синхронные тексты
// (с временем каждой строки) подсвечиваются по ходу песни. Ответы кэшируются
// на диске; если текста нет, повторно спрашиваем не раньше чем через неделю.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'lyric_sources.dart';
import 'musixmatch.dart';
import 'better_lyrics.dart';
import 'amll_lyrics.dart';
import 'extra_lyrics.dart';

import '../config.dart';
import 'log.dart';
import 'models.dart';
import 'atomic_file.dart';

/// Кусок строки со своим временем: слово или слог. [from]–[to] — символы в тексте строки
class KWord {
  final int from, to;
  final Duration start, end;
  const KWord(this.from, this.to, this.start, this.end);

  List<int> toJson() => [from, to, start.inMilliseconds, end.inMilliseconds];
  static KWord? fromJson(dynamic j) {
    if (j is! List || j.length < 4) return null;
    return KWord((j[0] as num).toInt(), (j[1] as num).toInt(), Duration(milliseconds: (j[2] as num).toInt()),
        Duration(milliseconds: (j[3] as num).toInt()));
  }
}

class LyricLine {
  final Duration? at;
  final String text;

  /// Время каждого слова, если оно известно (расширенный LRC с отметками внутри строки)
  final List<KWord>? words;
  /// Native line end, independent of the next line, plus explicit vocal role.
  final Duration? end;
  final bool background;
  final String? speaker;
  const LyricLine(this.at, this.text, [this.words, this.end, this.background = false, this.speaker]);

  Duration? get vocalEnd {
    var value = end;
    for (final word in words ?? const <KWord>[]) {
      if (value == null || word.end > value) value = word.end;
    }
    return value;
  }

}

/// Слоги строки для караоке, когда точного времени слов нет: строка делится на слоги
/// (по гласным; японская азбука и иероглифы — по знаку), и они загораются по очереди.
/// Певцы обычно тянут последнюю ноту, поэтому слоги укладываются не во всю строку, а в её начало
List<KWord> syllables(String text, Duration start, Duration end) {
  final ranges = syllableRanges(text);
  if (ranges.isEmpty) return const [];
  final total = (end - start).inMilliseconds;
  if (total <= 0) return [for (final r in ranges) KWord(r.$1, r.$2, start, start)];
  // Обычно поют 3–6 слогов в секунду: строку с долгой паузой в конце не растягиваем на всю длину
  final weight = ranges.fold<double>(0, (a, r) => a + r.$3);
  // Длинный проигрыш до следующей строки не растягивает слоги: заливка идёт в темпе пения
  final active = math.min(total * 0.9, weight * 420).toDouble();
  final out = <KWord>[];
  var acc = 0.0;
  for (final r in ranges) {
    final a = start + Duration(milliseconds: (active * acc / weight).round());
    acc += r.$3;
    final b = start + Duration(milliseconds: (active * acc / weight).round());
    out.add(KWord(r.$1, r.$2, a, b));
  }
  return out;
}

final _cjk = RegExp(r'[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uac00-\ud7af]');
final _vowel = RegExp(r'[aeiouyаеёиоуыэюяіїєæøåäöüéèêáàíóúAEIOUYАЕЁИОУЫЭЮЯІЇЄÆØÅÄÖÜÉÈÊÁÀÍÓÚ]');
final _letter = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Слоги строки: (начало, конец, вес). Вес больше у слога в конце слова — там обычно короткая пауза
List<(int, int, double)> syllableRanges(String text) {
  final out = <(int, int, double)>[];
  final words = RegExp(r'\S+').allMatches(text);
  for (final w in words) {
    final s = w.start, e = w.end;
    final word = text.substring(s, e);
    if (!_letter.hasMatch(word)) continue; // «—», «...»
    if (_cjk.hasMatch(word)) {
      // Азбука и иероглифы: каждый знак — отдельный слог
      for (var i = s; i < e; i++) {
        if (_letter.hasMatch(text[i])) out.add((i, i + 1, i == e - 1 ? 1.3 : 1.0));
      }
      continue;
    }
    // Ищем группы гласных: каждая — ядро слога. Согласная перед гласной уходит в её слог
    final nuclei = <(int, int)>[];
    var i = s;
    while (i < e) {
      if (_vowel.hasMatch(text[i])) {
        final a = i;
        while (i < e && _vowel.hasMatch(text[i])) {
          i++;
        }
        nuclei.add((a, i));
      } else {
        i++;
      }
    }
    if (nuclei.length <= 1) {
      out.add((s, e, 1.3));
      continue;
    }
    var from = s;
    for (var k = 0; k < nuclei.length; k++) {
      final last = k == nuclei.length - 1;
      int to;
      if (last) {
        to = e;
      } else {
        final gapStart = nuclei[k].$2, nextVowel = nuclei[k + 1].$1;
        // между гласными одна согласная — она уходит к следующему слогу; больше — делим пополам
        to = nextVowel - gapStart <= 1 ? gapStart : gapStart + (nextVowel - gapStart) ~/ 2;
      }
      out.add((from, to, last ? 1.3 : 1.0));
      from = to;
    }
  }
  return out;
}

class Lyrics {
  final List<LyricLine> lines;
  final bool synced;
  final bool instrumental;

  /// Л2: длительность версии текста в LRCLIB отличается от трека больше чем на 3 с — это может быть другая версия
  final bool approx;

  /// Л1, Л6: текст взят из файла рядом с треком или из самого файла, а не из LRCLIB
  final String? origin;
  const Lyrics(this.lines, {required this.synced, this.instrumental = false, this.approx = false, this.origin});

  Lyrics copyWith({bool? approx, String? origin}) =>
      Lyrics(lines, synced: synced, instrumental: instrumental, approx: approx ?? this.approx, origin: origin ?? this.origin);

  // Provider credits, artist headings and inline artist prefixes are metadata.
  // Match inline names against the recording's known artists (or explicit agents)
  // rather than stripping arbitrary sung phrases that contain a colon.
  Lyrics withoutCredits(Iterable<String> artists, {String? title}) {
    String key(String s) => s.replaceAll(RegExp(r'[\u200b-\u200f\u202a-\u202e\u2060\ufeff]'), '').replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
    final known = {for (final a in artists) if (key(a).isNotEmpty) key(a): a.trim()};
    final credit = RegExp(
      r'^\s*[\[\(]?\s*(?:lyrics?(?:\s+by)?|composed\s+by|written\s+by|music(?:\s+by)?|words\s+by|lyricists?|composers?|arrangers?|arranged\s+by|produced\s+by|producers?|performers?|vocals?|artists?|album(?:\s+artist)?|track\s+title|song\s+title|title|credits?|copyright|lyrics?\s+source|source|translated\s+by|translation|romanization|作[词詞曲]|作[词詞]者|作曲者|[编編]曲|制作人|製作人|演唱|歌手|专辑|專輯|歌曲名|[词詞]\s*[/／&＆]\s*曲)\s*[:：]',
      caseSensitive: false);
    final lrcMetadata = RegExp(r'^\s*\[(?:ar|al|ti|au|by|re|ve|offset|length|id|tool|encoding)\s*:[^\]]*\]\s*$',caseSensitive:false);
    final creditPhrase = RegExp(r'^\s*[\[\(]?\s*(?:lyrics?\s+by|composed\s+by|written\s+by|music\s+by|words\s+by|arranged\s+by|produced\s+by|translated\s+by)\s+\S+',caseSensitive:false);
    final section = RegExp(r'^\s*\[(?:intro|outro|verse(?:\s+\d+)?|chorus(?:\s+\d+)?|pre[- ]chorus|post[- ]chorus|bridge|interlude|instrumental|refrain|hook|breakdown)(?:\s*[:：]\s*[^\]]+)?\]\s*$',caseSensitive:false);
    final prefix = RegExp(r'^\s*[\[\(]?\s*([^:\r\n：]{1,60}?)\s*[:：]\s*[\]\)]?\s*');
    final heading = RegExp(r'^\s*[\[\(]([^\]\)\r\n]{1,60})[\]\)]\s*$');
    String headerKey(String s) => key(s).replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');
    final headers = <String>{};
    if (title != null && title.trim().isNotEmpty) {
      for (final a in known.values) {
        headers.add(headerKey('$title $a'));
        headers.add(headerKey('$a $title'));
      }
    }
    final result = <LyricLine>[];
    String? speaker;
    var changed = false;
    for (final line in lines) {
      final clean = line.text.replaceAll(RegExp(r'[\u200b-\u200f\u202a-\u202e\u2060\ufeff]'), '');
      final normalized = clean.replaceAll('\u00a0', ' ');
      final untimed = line.words?.isEmpty ?? true;
      final early = line.at == null || line.at! <= const Duration(seconds: 15);
      if (result.isEmpty && early && headers.contains(headerKey(normalized))) { changed = true; continue; }
      if (credit.hasMatch(normalized) || lrcMetadata.hasMatch(normalized) ||
          section.hasMatch(normalized) || (untimed && early && creditPhrase.hasMatch(normalized))) {
        changed = true; continue;
      }
      final m = prefix.firstMatch(line.text);
      final bracket = heading.firstMatch(normalized);
      final name = m == null ? (bracket == null ? null : key(bracket[1]!)) : key(m[1]!.replaceFirst(RegExp(r'[\]\)]\s*$'), ''));
      final agent = line.speaker;
      final isName = name != null && (known.containsKey(name) || (agent != null && key(agent) == name));
      // Also remove exact known vocalist names even without punctuation.
      if (known.containsKey(key(normalized)) && (line.at == null || line.at! <= const Duration(seconds: 12)) && (line.words?.isEmpty ?? true)) {
        speaker = known[key(normalized)]; changed = true; continue;
      }
      if (isName) {
        speaker = known[name] ?? agent;
        if (m == null || line.text.substring(m.end).trim().isEmpty) {
          changed = true; continue;
        }
        final remainder = line.text.substring(m.end);
        final trimmed = remainder.trim();
        final start = m.end + remainder.length - remainder.trimLeft().length;
        final stop = start + trimmed.length;
        final adjusted = <KWord>[
          for (final w in line.words ?? const <KWord>[])
            if (w.to > start && w.from < stop)
              KWord((w.from - start).clamp(0, trimmed.length),
                (w.to - start).clamp(0, trimmed.length), w.start, w.end),
        ];
        result.add(LyricLine(adjusted.isEmpty ? line.at : adjusted.first.start,
            trimmed, adjusted.isEmpty ? null : adjusted, line.end, line.background, speaker));
        changed = true;
        continue;
      }
      if (speaker != null && line.speaker == null) {
        result.add(LyricLine(line.at, line.text, line.words, line.end, line.background, speaker));
        changed = true;
      } else {
        result.add(line);
      }
    }
    if (!changed) return this;
    if (synced) result.sort((a, b) => a.at!.compareTo(b.at!));
    return Lyrics(result, synced: synced, instrumental: instrumental, approx: approx, origin: origin);
  }

  static final _tag = RegExp(r'\[(\d+):(\d+(?:[.:]\d+)?)\]');
  static final _offset = RegExp(r'^\s*\[offset:\s*([+-]?\d+)\s*\]', multiLine: true, caseSensitive: false);

  static Lyrics? fromLrclib(Map j) {
    if (j['instrumental'] == true) return const Lyrics([], synced: false, instrumental: true);
    final synced = j['syncedLyrics'] as String?;
    if (synced != null && synced.trim().isNotEmpty) {
      // [offset:+500] — строки надо показывать на полсекунды раньше
      final shift = int.tryParse(_offset.firstMatch(synced)?.group(1)?.replaceAll('+', '') ?? '') ?? 0;
      final lines = <LyricLine>[];
      for (final raw in const LineSplitter().convert(synced)) {
        final tags = _tag.allMatches(raw).toList();
        if (tags.isEmpty) continue;
        final body = raw.substring(tags.last.end);
        // Расширенный LRC: <мм:сс.xx> перед каждым словом — точное время слов
        final (text, words) = _words(body, shift);
        for (final m in tags) {
          final min = int.parse(m.group(1)!);
          final sec = double.parse(m.group(2)!.replaceAll(':', '.'));
          final ms = ((min * 60 + sec) * 1000).round() - shift;
          lines.add(LyricLine(Duration(milliseconds: ms < 0 ? 0 : ms), text, words));
        }
      }
      lines.sort((a, b) => a.at!.compareTo(b.at!));
      if (lines.isNotEmpty) return Lyrics(lines, synced: true);
    }
    final plain = j['plainLyrics'] as String?;
    if (plain != null && plain.trim().isNotEmpty) {
      return Lyrics([for (final l in const LineSplitter().convert(plain)) LyricLine(null, l.trim())], synced: false);
    }
    return null;
  }

  static final _wordTag = RegExp(r'<(\d+):(\d+(?:[.:]\d+)?)>');

  /// Текст строки без отметок и время слов из отметок <мм:сс.xx>. Отметок нет — слов нет
  static (String, List<KWord>?) _words(String body, int shift) {
    final marks = _wordTag.allMatches(body).toList();
    if (marks.isEmpty) return (body.trim(), null);
    Duration at(RegExpMatch m) {
      final ms = ((int.parse(m.group(1)!) * 60 + double.parse(m.group(2)!.replaceAll(':', '.'))) * 1000).round() - shift;
      return Duration(milliseconds: ms < 0 ? 0 : ms);
    }

    final buf = StringBuffer();
    final pieces = <(int, int, Duration)>[];
    var cursor = 0;
    Duration? pending;
    for (final m in marks) {
      final chunk = body.substring(cursor, m.start);
      if (chunk.isNotEmpty) {
        final from = buf.length;
        buf.write(chunk);
        if (pending != null && chunk.trim().isNotEmpty) pieces.add((from, buf.length, pending));
      }
      pending = at(m);
      cursor = m.end;
    }
    final tail = body.substring(cursor);
    if (tail.isNotEmpty) {
      final from = buf.length;
      buf.write(tail);
      if (pending != null && tail.trim().isNotEmpty) pieces.add((from, buf.length, pending));
    }
    // Пробелы по краям убираем, сдвигая отметки
    final raw = buf.toString();
    final lead = raw.length - raw.trimLeft().length;
    final text = raw.trim();
    final words = <KWord>[];
    for (var i = 0; i < pieces.length; i++) {
      final p = pieces[i];
      final end = i + 1 < pieces.length ? pieces[i + 1].$3 : (marks.last.end == body.length ? at(marks.last) : p.$3 + const Duration(milliseconds: 600));
      words.add(KWord((p.$1 - lead).clamp(0, text.length), (p.$2 - lead).clamp(0, text.length), p.$3, end));
    }
    return (text, words.isEmpty ? null : words);
  }

  /// All concurrently singing lines. For untimed words/line endings, only
  /// use the next distinct start as a fallback; never truncate native timing.
  Set<int> activeIndicesAt(Duration pos) {
    if (!synced) return const <int>{};
    final last = indexAt(pos);
    if (last < 0) return const <int>{};
    final active = <int>{};
    for (var i = 0; i <= last; i++) {
      final line = lines[i];
      final start = line.at!;
      var end = line.vocalEnd;
      if (end == null || end <= start) {
        var next = i + 1;
        while (next < lines.length && lines[next].at == start) { next++; }
        end = next < lines.length ? lines[next].at : null;
      }
      if (end == null || pos < end) active.add(i);
    }
    return active;
  }

  /// Индекс строки, которая звучит сейчас
  int indexAt(Duration pos) {
    var lo = 0, hi = lines.length - 1, idx = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (lines[mid].at! <= pos) {
        idx = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return idx;
  }
}

/// LRCLIB не отвечает (нет сети или сервис перегружен) — это не то же самое, что «текста нет»
class LyricsUnavailable implements Exception {}

/// Ищет и хранит тексты. Сообщает слушателям, когда любой поиск закончился:
/// панель показывает текст, как только он появился, кто бы его ни загрузил.
class LyricsService extends ChangeNotifier {
  final Directory dir;
  final Map<String, Lyrics?> _mem = {};
  final Map<String, Future<Lyrics?>> _inflight = {};
  final Map<String, Duration> _inflightDuration = {};
  final Map<String, DateTime> _upgradeAfter = {};

  /// Последний поиск не удался (LRCLIB не ответил) — до повторной попытки
  final Set<String> _failed = {};

  /// Не нашли, когда длительность трека была неизвестна: с длительностью стоит поискать ещё раз
  final Set<String> _noDuration = {};
  final http.Client _http;

  static const _timeout = Duration(seconds: 8);

  LyricsService(this.dir, {http.Client? client}) : _http = client ?? http.Client();

  late final BetterLyrics betterLyrics = BetterLyrics(_http);
  late final AmllLyrics amllLyrics = AmllLyrics(_http);
  late final ExtraLyrics extraLyrics = ExtraLyrics(_http, dir);

  /// Л1, Л6: текст из файла рядом с треком или из самого файла (задаёт приложение, у него есть доступ к Диску).
  /// Возвращает сырой текст нужного вида или null, если своих текстов у трека нет
  Future<SourceText?> Function(Track t)? ownSource;

  /// Ключ кэша по тому, что ищем, а не по id файла: если поправить название
  /// или исполнителя, текст поищется заново.
  static String keyFor(Track t) {
    final s = 'v2|${t.artist.trim().toLowerCase()}|${t.title.trim().toLowerCase()}|${t.album.trim().toLowerCase()}';
    return sha1.convert(utf8.encode(s)).toString().substring(0, 24);
  }

  /// Текст уже известен (в том числе «не нашёлся» — тогда [cached] вернёт null)
  bool known(Track t) => _mem.containsKey(keyFor(t));
  Lyrics? cached(Track t) => _touch(keyFor(t));
  Lyrics? _touch(String key) {
    if (!_mem.containsKey(key)) return null;
    final value = _mem.remove(key);
    _mem[key] = value;
    return value;
  }
  void _trim() {
    while (_mem.length > 160) {
      final key = _mem.keys.first;
      _mem.remove(key);
      _noDuration.remove(key);
      _upgradeAfter.remove(key);
    }
    while (_failed.length > 160) { _failed.remove(_failed.first); }
  }
  bool loading(Track t) => _inflight.containsKey(keyFor(t));
  bool failed(Track t) => _failed.contains(keyFor(t));

  /// [refresh] — забыть сохранённый ответ и спросить LRCLIB заново
  Future<Lyrics?> forTrack(Track t, Duration duration, {bool refresh = false}) {
    final key = keyFor(t);
    if (duration <= Duration.zero && (t.durationMs ?? 0) > 0) {
      duration = Duration(milliseconds: t.durationMs!);
    }
    final running = _inflight[key];
    if (running != null) {
      if (duration > Duration.zero && _inflightDuration[key] == Duration.zero) {
        final knownDuration = duration;
        return running.then((_) => forTrack(t, knownDuration, refresh: refresh),
            onError: (Object _) => forTrack(t, knownDuration, refresh: refresh));
      }
      return running;
    }
    final previous = _mem[key];
    final needsDuration = duration > Duration.zero && _noDuration.contains(key);
    final retryAt = _upgradeAfter[key];
    final needsUpgrade = previous != null && !previous.instrumental &&
        ExtraLyrics.quality(previous) < 3 && retryAt != null && !DateTime.now().isBefore(retryAt);
    if (!refresh && !needsDuration && !needsUpgrade && _mem.containsKey(key)) {
      return Future.value(_touch(key));
    }
    // A provisional result stays visible while we look for better timing.
    if (refresh) _mem.remove(key);
    _failed.remove(key);
    final f = _load(key, t, duration, refresh).then((l) {
      l = l?.withoutCredits([...t.artists, t.displayArtist], title: t.title);
      _mem[key] = l;
      if (duration <= Duration.zero && (l == null || (!l.instrumental && ExtraLyrics.quality(l) < 3))) {
        _noDuration.add(key);
      } else {
        _noDuration.remove(key);
      }
      _trim();
      return l;
    }, onError: (Object e) {
      // Ошибку сети не запоминаем: в следующий раз попробуем снова
      if (previous != null) {
        _mem[key] = previous;
        _upgradeAfter[key] = DateTime.now().add(const Duration(minutes: 15));
        _trim();
        return previous;
      }
      _failed.add(key);
      _trim();
      throw e;
    }).whenComplete(() {
      _inflight.remove(key);
      _inflightDuration.remove(key);
      notifyListeners();
    });
    _inflight[key] = f;
    _inflightDuration[key] = duration;
    notifyListeners();
    return f;
  }

  /// Л4: сохраняем текст, полученный не из LRCLIB (например, с временем, посчитанным по звуку)
  Future<void> saveOwn(Track t, SourceText src) async {
    final key = keyFor(t);
    await writeAtomic(_file(key), jsonEncode(src.toJson()));
    _mem.remove(key);
    _failed.remove(key);
    notifyListeners();
    final d = Duration(milliseconds: t.durationMs ?? 0);
    unawaited(forTrack(t, d).then<void>((_) {}, onError: (Object _) {}));
  }

  File _file(String key) => File('${dir.path}${Platform.pathSeparator}$key.json');

  Future<Lyrics?> _load(String key, Track t, Duration duration, bool refresh) async {
    final f = _file(key);
    Lyrics? best;
    Map? bestRaw;
    void consider(Lyrics? candidate, Map raw, {bool publish = true}) {
      if (candidate == null) return;
      candidate = candidate.withoutCredits([...t.artists, t.displayArtist], title: t.title);
      if (candidate.lines.isEmpty && !candidate.instrumental) return;
      if (best != null && ExtraLyrics.quality(candidate) <= ExtraLyrics.quality(best!)) return;
      best = candidate;
      bestRaw = raw;
      if (publish && !candidate.instrumental && ExtraLyrics.quality(candidate) < 3) {
        _mem[key] = candidate;
        notifyListeners();
      }
    }

    if (!refresh) {
      try {
        if (await f.exists()) {
          final j = jsonDecode(await f.readAsString()) as Map;
          Lyrics? cached;
          if (j['none'] == true) {
            final at = DateTime.tryParse('${j['at']}');
            if (j['extraChecked'] == true && at != null &&
                DateTime.now().difference(at) < const Duration(days: 7) &&
                !(duration > Duration.zero && j['qualityDurationMs'] == 0)) return null;
          } else if (j['extraLyrics'] is Map) {
            cached = ExtraLyrics.fromCache(j['extraLyrics'] as Map, duration)?.lyrics;
          } else if (j['amllTtml'] is String) {
            cached = BetterLyrics.parse(j['amllTtml'] as String, origin: 'amll');
          } else if (j['betterLyrics'] is String) {
            cached = BetterLyrics.parse(j['betterLyrics'] as String);
          } else if (j['musixmatchLrc'] is String) {
            cached = Lyrics.fromLrclib({'syncedLyrics': j['musixmatchLrc']})?.copyWith(origin: 'musixmatch');
          } else if (j['musixmatch'] != null) {
            cached = Musixmatch.parse(j['musixmatch']);
          } else if (j['side'] != null) {
            final own = SourceText.fromJson(j)?.parse();
            if (own != null) return own.copyWith(origin: j['side'] as String);
          } else {
            cached = _mark(Lyrics.fromLrclib(j), j, duration);
          }
          cached = cached?.withoutCredits([...t.artists, t.displayArtist], title: t.title);
          if (cached != null && (cached.lines.isNotEmpty || cached.instrumental)) {
            if (cached.instrumental || ExtraLyrics.quality(cached) >= 3) return cached;
            final next = DateTime.tryParse('${j['qualityRetryAfter']}');
            final durationWasUnknown = duration > Duration.zero && j['qualityDurationMs'] == 0;
            if (next != null && DateTime.now().isBefore(next) && !durationWasUnknown) {
              _upgradeAfter[key] = next;
              return cached;
            }
            consider(cached, j);
          }
        }
      } catch (_) {}
    }

    // Свой текст (рядом с треком или внутри файла) важнее LRCLIB: он точно от этой версии трека
    final hook = ownSource;
    if (hook != null) {
      try {
        final src = await hook(t);
        final own = src?.parse();
        if (src != null && own != null) {
          try {
            await writeAtomic(f, jsonEncode(src.toJson()));
          } catch (_) {}
          return own.copyWith(origin: src.kind.name);
        }
      } catch (e) {
        AppLog.warn('Свой текст для «${t.title}» не прочитался', e);
      }
    }

    // Only native word/syllable timing can finish the search early.
    // A line-only result is provisional, even if it is from the preferred provider.
    var complete = true;
    Future<Lyrics?> finish() async {
      final result = best;
      final raw = bestRaw;
      final retry = DateTime.now().add(complete
          ? const Duration(hours: 6) : const Duration(minutes: 15));
      if (result != null && !result.instrumental && ExtraLyrics.quality(result) < 3) {
        _upgradeAfter[key] = retry;
      } else {
        _upgradeAfter.remove(key);
      }
      try {
        await writeAtomic(f, jsonEncode({
          ...?raw,
          if (raw == null) 'none': true,
          if (raw == null) 'extraChecked': true,
          if (raw == null) 'at': DateTime.now().toIso8601String(),
          'qualityRetryAfter': retry.toIso8601String(),
          'qualityDurationMs': duration.inMilliseconds,
        }));
      } catch (_) {}
      return result;
    }

    try {
      final result = await betterLyrics.fetch(t, duration);
      if (result != null) {
        consider(result.lyrics, {'betterLyrics': result.ttml});
        if (ExtraLyrics.quality(result.lyrics) >= 3) return finish();
      }
    } catch (e) {
      complete = false;
      AppLog.warn('Better Lyrics недоступен, пробую AMLL', e);
    }

    try {
      final result = await amllLyrics.fetch(t, duration);
      if (result != null) {
        consider(result.lyrics, {'amllTtml': result.ttml});
        if (ExtraLyrics.quality(result.lyrics) >= 3) return finish();
      }
    } catch (e) {
      complete = false;
      AppLog.warn('AMLL недоступен, использую дополнительные источники', e);
    }

    Future<void> check(Future<ExtraLyricsResult?> Function() get) async {
      try {
        final result = await get();
        if (result != null) consider(result.lyrics, {'extraLyrics': result.cache});
      } catch (e) {
        complete = false;
        AppLog.warn('Дополнительный источник текстов недоступен', e);
      }
    }
    Future<void> checkLrc() async {
      try {
        final found = await _fetch(t, duration);
        if (found != null) consider(_mark(Lyrics.fromLrclib(found), found, duration), found);
      } catch (e) {
        complete = false;
        AppLog.warn('LRCLIB недоступен', e);
      }
    }
    await Future.wait<void>([
      check(() => extraLyrics.better(t, duration, 'qq')),
      check(() => extraLyrics.liriqo(t, duration)),
      check(() => extraLyrics.better(t, duration, 'kugou')),
      checkLrc(),
    ]);
    if (best == null && !complete) throw LyricsUnavailable();
    return finish();
  }

  /// Л2: помечаем текст, длительность которого заметно отличается от трека
  static Lyrics? _mark(Lyrics? ly, Map j, Duration duration) {
    if (ly == null || duration <= Duration.zero) return ly;
    final d = (j['duration'] as num?)?.toDouble();
    if (d == null) return ly;
    final diff = (d - duration.inMilliseconds / 1000).abs();
    return diff > 3 ? ly.copyWith(approx: true) : ly;
  }

  Map<String, String> get _headers =>
      {'User-Agent': 'CavePlayer/${kAppVersion.isEmpty ? 'dev' : kAppVersion} (github.com/$kReleasesRepo)'};

  /// Ответ LRCLIB: тело при 200, null при «не нашлось» или неподходящем запросе (400/404).
  /// Перегрузка (429, 5xx) и таймаут — исключение: это «не отвечает», а не «текста нет».
  Future<Object?> _get(String path, Map<String, String> q, {Duration timeout = _timeout}) async {
    var res = await _http.get(Uri.https('lrclib.net', path, q), headers: _headers).timeout(timeout);
    // Перегрузка (503 и т. п.) обычно короткая — одна повторная попытка чуть позже
    if (res.statusCode >= 500 || res.statusCode == 429) {
      await Future<void>.delayed(const Duration(seconds: 2));
      res = await _http.get(Uri.https('lrclib.net', path, q), headers: _headers).timeout(timeout);
    }
    if (res.statusCode == 200) return jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode == 400 || res.statusCode == 404) return null;
    throw HttpException('LRCLIB ответил ${res.statusCode} на $path');
  }

  Future<Map?> _fetch(Track t, Duration duration) async {
    final title = t.title.trim();
    final artist = t.artist.trim();
    final album = t.album.trim();
    if (title.isEmpty) return null;

    // Точный запрос: LRCLIB ждёт все четыре поля, без альбома или длительности сразу ищем
    if (artist.isNotEmpty && album.isNotEmpty && duration > Duration.zero) {
      final q = {'track_name': title, 'artist_name': artist, 'album_name': album, 'duration': '${duration.inSeconds}'};
      // Сначала только своя база (быстро), потом с поиском во внешних источниках (бывает долго)
      for (final (path, timeout) in [('/api/get-cached', _timeout), ('/api/get', const Duration(seconds: 12))]) {
        try {
          final j = await _get(path, q, timeout: timeout);
          if (j is Map && pickBest([j], duration) != null) return j;
        } on TimeoutException {
          // не дождались — поиск ниже всё равно может найти
        } on HttpException {
          // перегрузка на точном запросе — попробуем поиск
        }
      }
    }

    // Поиск: как есть, потом с очищенным названием и первым исполнителем, потом свободный запрос
    final cleanT = cleanTitle(title);
    final firstA = firstArtist(artist);
    final attempts = <Map<String, String>>[
      if (artist.isNotEmpty) {'track_name': title, 'artist_name': artist},
      if (artist.isNotEmpty && (cleanT != title || firstA != artist)) {'track_name': cleanT, 'artist_name': firstA},
      {'q': artist.isEmpty ? cleanT : '$firstA $cleanT'},
    ];
    for (final q in attempts) {
      final j = await _get('/api/search', q);
      if (j is! List) continue;
      final best = pickBest(j.whereType<Map>().toList(), duration);
      if (best != null) return best;
    }
    return null;
  }

  /// Лучший вариант из ответа: есть текст, длительность не дальше 10 секунд,
  /// среди близких по длительности (до 3 секунд) — синхронный.
  static Map? pickBest(List<Map> list, Duration duration) {
    bool synced(Map m) => (m['syncedLyrics'] as String?)?.trim().isNotEmpty ?? false;
    bool hasText(Map m) => m['instrumental'] == true || synced(m) || ((m['plainLyrics'] as String?)?.trim().isNotEmpty ?? false);
    final candidates = list.where(hasText).toList();
    if (candidates.isEmpty) return null;
    if (duration <= Duration.zero) {
      return candidates.firstWhere(synced, orElse: () => candidates.first);
    }
    final secs = duration.inMilliseconds / 1000;
    double diff(Map m) => (((m['duration'] as num?) ?? -1000) - secs).abs().toDouble();
    final near = candidates.where((m) => diff(m) <= 10).toList();
    if (near.isEmpty) return null; // слишком разные — вероятно, другая версия песни
    int rank(Map m) => (diff(m) <= 3 ? 0 : 2) + (synced(m) ? 0 : 1);
    near.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : diff(a).compareTo(diff(b));
    });
    return near.first;
  }

  static final _junk = RegExp(
    r'\s*[\(\[][^\)\]]*(official|video|audio|lyric|clip|клип|remaster|visuali[sz]er|\bhq\b|\bhd\b|4k|feat\.?|ft\.)[^\)\]]*[\)\]]',
    caseSensitive: false,
    unicode: true,
  );
  static final _tailRemaster = RegExp(r'\s+-\s+(\d{4}\s+)?remaster(ed)?(\s+\d{4})?.*$', caseSensitive: false);
  static final _tailFeat = RegExp(r'\s+(feat\.?|ft\.)\s+.*$', caseSensitive: false);

  /// «Песня (Official Video) [feat. X] - 2011 Remaster» → «Песня»
  static String cleanTitle(String s) {
    final r = s.replaceAll(_junk, '').replaceAll(_tailRemaster, '').replaceAll(_tailFeat, '').trim();
    return r.isEmpty ? s.trim() : r;
  }

  static final _artistSep = RegExp(r'\s*(?:,|;|&|/|\s(?:feat\.?|ft\.|x|vs\.?)\s)\s*', caseSensitive: false);

  /// «A, B feat. C» → «A»
  static String firstArtist(String s) {
    final r = s.split(_artistSep).first.trim();
    return r.isEmpty ? s.trim() : r;
  }
}

