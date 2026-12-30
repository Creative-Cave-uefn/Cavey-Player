/// Учёт прослушиваний одного человека на нескольких устройствах (ПК, телефон).
///
/// Все устройства аккаунта пишут один файл статуса. Раньше при слиянии бралось большее из двух чисел,
/// и прослушивания одного трека в один день на разных устройствах терялись (3 на ПК + 2 на телефоне = 3).
/// Теперь каждое устройство копит свои счётчики отдельно (раздел `dv` файла), а общий итог — сумма:
/// «база» (всё, что накоплено до разделения или записано старой версией) плюс счётчики всех устройств.
/// Свои счётчики меняет только само устройство, поэтому при слиянии копий для каждого устройства
/// берётся большее — так повторное чтение файла ничего не удваивает.
///
/// Общий итог по-прежнему пишется в старые поля (`plays`, `tc`, `lt`, `ltc`): их читают друзья
/// и старые версии приложения. Чистая логика без Flutter — проверяется тестами.
library;

typedef DayCounts = Map<String, Map<String, int>>;

/// Счётчики: день → трек → раз / мс и итоги за всё время
class ListenCounts {
  final DayCounts plays;
  final DayCounts time;
  final Map<String, int> playTotals;
  final Map<String, int> timeTotals;

  ListenCounts([DayCounts? plays, DayCounts? time, Map<String, int>? playTotals, Map<String, int>? timeTotals])
      : plays = plays ?? {},
        time = time ?? {},
        playTotals = playTotals ?? {},
        timeTotals = timeTotals ?? {};

  bool get isEmpty => plays.isEmpty && time.isEmpty && playTotals.isEmpty && timeTotals.isEmpty;

  static DayCounts _days(Object? j) {
    final out = <String, Map<String, int>>{};
    if (j is Map) {
      j.forEach((day, m) {
        if (m is Map) out['$day'] = {for (final e in m.entries) '${e.key}': (e.value as num?)?.toInt() ?? 0};
      });
    }
    return out;
  }

  static Map<String, int> _flat(Object? j) =>
      j is Map ? {for (final e in j.entries) '${e.key}': (e.value as num?)?.toInt() ?? 0} : {};

  static ListenCounts fromJson(Object? j) {
    if (j is! Map) return ListenCounts();
    return ListenCounts(_days(j['p']), _days(j['t']), _flat(j['pc']), _flat(j['tc']));
  }

  Map<String, dynamic> toJson() => {'p': plays, 't': time, 'pc': playTotals, 'tc': timeTotals};

  ListenCounts copy() => ListenCounts()..add(this);

  static void _dayOp(DayCounts into, DayCounts from, int Function(int a, int b) op) {
    from.forEach((day, tracks) {
      final m = into.putIfAbsent(day, () => {});
      tracks.forEach((id, n) => m[id] = op(m[id] ?? 0, n));
    });
  }

  static void _flatOp(Map<String, int> into, Map<String, int> from, int Function(int a, int b) op) {
    from.forEach((id, n) => into[id] = op(into[id] ?? 0, n));
  }

  void _op(ListenCounts o, int Function(int a, int b) op) {
    _dayOp(plays, o.plays, op);
    _dayOp(time, o.time, op);
    _flatOp(playTotals, o.playTotals, op);
    _flatOp(timeTotals, o.timeTotals, op);
  }

  void add(ListenCounts o) => _op(o, (a, b) => a + b);
  void maxWith(ListenCounts o) => _op(o, (a, b) => a > b ? a : b);

  /// this − o, без отрицательных и нулевых значений
  ListenCounts minus(ListenCounts o) {
    final r = copy();
    r._op(o, (a, b) => a - b);
    r._clean();
    return r;
  }

  void _clean() {
    for (final d in [plays, time]) {
      for (final m in d.values) {
        m.removeWhere((_, n) => n <= 0);
      }
      d.removeWhere((_, m) => m.isEmpty);
    }
    playTotals.removeWhere((_, n) => n <= 0);
    timeTotals.removeWhere((_, n) => n <= 0);
  }

  /// Убирает дни раньше [cutoff] (ГГГГ-ММ-ДД); итоги за всё время остаются
  void prune(String cutoff) {
    plays.removeWhere((day, _) => day.compareTo(cutoff) < 0);
    time.removeWhere((day, _) => day.compareTo(cutoff) < 0);
  }
}

class ListenLedger {
  /// Ключ этого устройства в разделе `dv`
  final String device;

  /// Накопленное без разбивки по устройствам: история до разделения и записи старых версий
  ListenCounts base = ListenCounts();

  /// Счётчики устройств, включая своё
  final Map<String, ListenCounts> devices = {};

  /// Общий итог: base + все устройства. Его показываем и пишем в старые поля
  ListenCounts total = ListenCounts();

  ListenLedger(this.device);

  ListenCounts get _mine => devices.putIfAbsent(device, ListenCounts.new);

  void addPlay(String day, String id) {
    for (final c in [_mine, total]) {
      final m = c.plays.putIfAbsent(day, () => {});
      m[id] = (m[id] ?? 0) + 1;
      c.playTotals[id] = (c.playTotals[id] ?? 0) + 1;
    }
  }

  void addTime(String day, String id, int ms) {
    for (final c in [_mine, total]) {
      final m = c.time.putIfAbsent(day, () => {});
      m[id] = (m[id] ?? 0) + ms;
      c.timeTotals[id] = (c.timeTotals[id] ?? 0) + ms;
    }
  }

  ListenCounts _sumDevices(Map<String, ListenCounts> devs) {
    final s = ListenCounts();
    for (final c in devs.values) {
      s.add(c);
    }
    return s;
  }

  /// Своя копия файла с Диска (её мог записать любой из своих устройств, в том числе старая версия):
  /// [fileTotal] — общий итог из старых полей, [dv] — раздел `dv` (нет у старых версий)
  void merge(ListenCounts fileTotal, Object? dv) {
    final fileDevices = <String, ListenCounts>{};
    if (dv is Map) {
      dv.forEach((k, v) => fileDevices['$k'] = ListenCounts.fromJson(v));
    }
    // База файла — его итог за вычетом его же счётчиков устройств. У старой версии раздела нет:
    // вычитаем известные нам счётчики, остаток — то, что она насчитала сама
    final ListenCounts fileBase;
    if (fileDevices.isNotEmpty) {
      fileBase = fileTotal.minus(_sumDevices(fileDevices));
      fileDevices.forEach((k, c) => devices.putIfAbsent(k, ListenCounts.new).maxWith(c));
    } else {
      fileBase = fileTotal.minus(_sumDevices(devices));
    }
    base.maxWith(fileBase);
    _recount();
  }

  void prune(String cutoff) {
    base.prune(cutoff);
    for (final c in devices.values) {
      c.prune(cutoff);
    }
    _recount();
  }

  void _recount() {
    total = base.copy()..add(_sumDevices(devices));
  }

  void clear() {
    base = ListenCounts();
    devices.clear();
    total = ListenCounts();
  }

  /// Вынимает свои счётчики: их накопили до того, как прочиталась сохранённая копия. При слиянии копий берётся
  /// большее, и эти первые секунды пропали бы; после слияния их возвращает [addMine]
  ListenCounts takeMine() {
    final early = devices.remove(device) ?? ListenCounts();
    _recount();
    return early;
  }

  void addMine(ListenCounts early) {
    _mine.add(early);
    _recount();
  }

  /// Сколько всего насчитало это устройство (мс и прослушивания за всё время). Только растёт, поэтому
  /// по нему видно, есть ли в чужой копии файла всё, что мы уже отправляли
  int get mineSize => _size(devices[device]);

  /// То же по разделу `dv` файла с Диска
  int sizeInFile(Object? dv) => dv is Map ? _size(ListenCounts.fromJson(dv[device])) : 0;

  static int _size(ListenCounts? c) =>
      c == null ? 0 : [...c.playTotals.values, ...c.timeTotals.values].fold(0, (a, b) => a + b);

  Map<String, dynamic> devicesJson() => {
        for (final e in devices.entries)
          if (!e.value.isEmpty) e.key: e.value.toJson(),
      };
}
