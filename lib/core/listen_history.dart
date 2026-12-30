/// Подробная история прослушиваний для итогов года: одна строка JSON на каждое включение трека.
///
/// Лежит только на этом устройстве (`history/ГГГГ-ММ.jsonl`), на Диск не уходит: по времени прослушиваний виден
/// распорядок дня человека. Счётчики для друзей и чартов — отдельно, в [ListenLedger].
///
/// Пока трек играет, запись держим в `current.json`: приложение могут закрыть без предупреждения, тогда она
/// допишется в историю при следующем запуске. Сбой между двумя записями может дать строку дважды —
/// [ListenHistory.read] оставляет одну.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'log.dart';

/// Одно включение трека
class Listen {
  /// Начало, мс UTC, и сдвиг местного времени в минутах: «3 часа ночи» должно остаться ночью и после поездки
  final int at;
  final int zone;
  final String track;

  /// Сколько реально звучало
  int ms;

  /// Где остановились: последняя услышанная позиция
  int pos;

  /// Сколько раз отматывали назад внутри трека
  int rewinds;

  /// Сколько из [ms] был открыт текст песни
  int lyricsMs;

  /// Чем кончилось: end — доиграл, skip — дальше, back — назад, jump — выбрали другой в очереди,
  /// new — включили другое, jam — переключил джем; пусто — неизвестно (приложение закрыли)
  String end;

  /// Обстоятельства на момент начала (см. SocialController._listenContext)
  final Map<String, dynamic> about;

  Listen(this.at, this.zone, this.track, this.about,
      {this.ms = 0, this.pos = 0, this.rewinds = 0, this.lyricsMs = 0, this.end = ''});

  /// Местное время начала
  DateTime get local => DateTime.fromMillisecondsSinceEpoch(at, isUtc: true).add(Duration(minutes: zone));

  Map<String, dynamic> toJson() => {
        't': at,
        'z': zone,
        'id': track,
        'ms': ms,
        'p': pos,
        if (rewinds > 0) 'r': rewinds,
        if (lyricsMs > 0) 'ly': lyricsMs,
        if (end.isNotEmpty) 'e': end,
        ...about,
      };

  static const _own = {'t', 'z', 'id', 'ms', 'p', 'r', 'ly', 'e'};

  static Listen? fromJson(Object? j) {
    if (j is! Map || j['t'] is! int || j['id'] is! String) return null;
    int n(String k) => (j[k] as num?)?.toInt() ?? 0;
    return Listen(n('t'), n('z'), j['id'] as String,
        {for (final e in j.entries) if (!_own.contains(e.key)) '${e.key}': e.value},
        ms: n('ms'), pos: n('p'), rewinds: n('r'), lyricsMs: n('ly'), end: '${j['e'] ?? ''}');
  }
}

class ListenHistory {
  final Directory dir;
  final DateTime Function() now;
  ListenHistory(this.dir, {this.now = DateTime.now});

  /// Короче этого — перелистывание, а не прослушивание
  static const minMs = 1000;

  Listen? _cur;
  String? _id;
  DateTime? _opened;
  bool _back = false;
  bool _changed = false;
  Future<void> _tail = Future.value();

  /// Отметка позиции. [step] — сколько прозвучало с прошлой отметки (перемотка и пауза дают ноль), [opened] — когда
  /// трек открыли: по нему видно повтор того же трека. [takeEnd] отдаёт причину смены трека, [about] — обстоятельства
  void tick({
    required String id,
    required DateTime? opened,
    required Duration pos,
    required Duration step,
    required bool lyrics,
    required String Function() takeEnd,
    required Map<String, dynamic> Function() about,
  }) {
    final at = pos.inMilliseconds;
    if (id != _id || opened != _opened) {
      final end = takeEnd(), c = _cur;
      // Плеер открыл тот же трек заново на том же месте (обрыв связи, долгая пауза) — это то же прослушивание
      final same = c != null && id == _id && end.isEmpty && at > 1000 && (at - c.pos).abs() < 5000;
      if (!same) _finish(end);
      _id = id;
      _opened = opened;
    }
    var c = _cur;
    if (step <= Duration.zero) {
      if (c != null && at < c.pos - 10000) _back = true;
      return;
    }
    if (c == null) {
      final t = now().subtract(step);
      c = _cur = Listen(t.toUtc().millisecondsSinceEpoch, t.timeZoneOffset.inMinutes, id, about());
      _back = false;
    }
    if (_back) {
      _back = false;
      c.rewinds++;
    }
    c.ms += step.inMilliseconds;
    if (lyrics) c.lyricsMs += step.inMilliseconds;
    c.pos = at;
    _changed = true;
  }

  /// Дальше не считаем (открыт Wrapped): записываем то, что уже прозвучало
  void stop(String end) {
    _finish(end);
    _id = null;
    _opened = null;
  }

  void _finish(String end) {
    final c = _cur;
    _cur = null;
    _back = false;
    _changed = false;
    if (c == null || c.ms < minMs) return;
    c.end = end;
    _append(c.at, c.toJson(), clearCurrent: true);
  }

  /// Своё событие: лайк, «поделился», плейлист. В ленте живут последние 80, а для года нужны все
  void event(Map<String, dynamic> e) => _append(now().toUtc().millisecondsSinceEpoch, {'t': now().toUtc().millisecondsSinceEpoch, ...e});

  /// Сохраняет трек, который сейчас играет: пауза, уход в фон, выход и раз в полминуты
  Future<void> flush() {
    final c = _cur;
    if (_changed && c != null && c.ms >= minMs) {
      _changed = false;
      final text = jsonEncode(c.toJson());
      _run(() => _file('current.json').writeAsString(text, flush: true));
    }
    return _tail;
  }

  File _file(String name) => File('${dir.path}${Platform.pathSeparator}$name');

  static String _month(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String().substring(0, 7);

  void _append(int at, Map<String, dynamic> j, {bool clearCurrent = false}) {
    final line = jsonEncode(j);
    _run(() async {
      // Перевод строки и в начале: если прошлую запись оборвало на середине, она не испортит эту
      await _file('${_month(at)}.jsonl').writeAsString('\n$line', mode: FileMode.append, flush: true);
      if (clearCurrent) {
        final f = _file('current.json');
        if (await f.exists()) await f.delete();
      }
    });
  }

  /// Записи идут строго по очереди; ошибка одной не останавливает следующие
  void _run(Future<void> Function() work) {
    _tail = _tail.then((_) => work()).catchError((Object e) => AppLog.warn('История прослушиваний не записалась', e));
  }

  /// При запуске: трек, который играл, когда приложение закрыли, переносим в историю
  void recover() => _run(() async {
        final f = _file('current.json');
        if (!await f.exists()) return;
        try {
          final c = Listen.fromJson(jsonDecode(await f.readAsString()));
          if (c != null) {
            await _file('${_month(c.at)}.jsonl').writeAsString('\n${jsonEncode(c.toJson())}', mode: FileMode.append, flush: true);
          }
        } on FormatException {
          // запись оборвалась на середине — восстанавливать нечего
        }
        await f.delete();
      });

  /// Прослушивания года по местному времени, старые первыми
  Future<List<Listen>> read(int year) async {
    await flush();
    final byStart = <String, Listen>{};
    for (final f in dir.listSync().whereType<File>()) {
      if (!f.path.endsWith('.jsonl') && !f.path.endsWith('current.json')) continue;
      for (final line in const LineSplitter().convert(utf8.decode(await f.readAsBytes(), allowMalformed: true))) {
        if (line.isEmpty) continue;
        Listen? c;
        try {
          c = Listen.fromJson(jsonDecode(line));
        } on FormatException {
          continue; // оборванная строка
        }
        if (c == null || c.local.year != year) continue;
        final key = '${c.at}|${c.track}', old = byStart[key];
        if (old == null || c.ms > old.ms || (c.ms == old.ms && c.end.isNotEmpty)) byStart[key] = c;
      }
    }
    return byStart.values.toList()..sort((a, b) => a.at.compareTo(b.at));
  }
}
