// Локальный каталог хранилища на Google Диске.
//
// Раньше программа спрашивала Диск о каждой папке отдельно. Теперь список всех файлов лежит на устройстве,
// а с Диска приходит только то, что изменилось после прошлой сверки. Имена и теги здесь зашифрованы так же,
// как на Диске: без ключа библиотеки каталог бесполезен.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

class GEntry {
  final String id; // ID Cavey: к нему привязано шифрование
  final String gid; // ID файла на Диске
  final String parent;
  final String tag;
  final String meta;
  final String owner;
  final bool folder;
  final String state; // '' — есть, 't' — в корзине, 'd' — удалён
  final int size;
  final int created;
  final int modified; // она же версия: любое изменение сдвигает время, и двух правок в одну мс у файла не бывает
  final String sha256;
  int seq = 0;
  String prevParent = '';

  GEntry(this.id, this.gid, this.parent, this.tag, this.meta, this.owner, this.folder, this.state, this.size, this.created,
      this.modified, this.sha256);

  /// null — посторонний файл в папке хранилища
  static GEntry? fromDrive(Map f) {
    final p = f['properties'];
    if (p is! Map || '${p['c'] ?? ''}'.isEmpty || f['id'] is! String) return null;
    int ms(Object? v) => DateTime.tryParse('$v')?.millisecondsSinceEpoch ?? 0;
    return GEntry('${p['c']}', f['id'] as String, '${p['p'] ?? ''}', '${p['g'] ?? ''}', '${f['description'] ?? ''}',
        '${p['o'] ?? ''}', p['f'] == '1', '${p['s'] ?? ''}', int.tryParse('${f['size'] ?? 0}') ?? 0, ms(f['createdTime']),
        ms(f['modifiedTime']), '${f['sha256Checksum'] ?? ''}');
  }

  List<Object> toJson() => [id, gid, parent, tag, meta, owner, folder ? 1 : 0, state, size, created, modified, seq, prevParent];

  static GEntry fromJson(List j) => GEntry('${j[0]}', '${j[1]}', '${j[2]}', '${j[3]}', '${j[4]}', '${j[5]}', j[6] == 1,
      '${j[7]}', j[8] as int, j[9] as int, j[10] as int, '')
    ..seq = j[11] as int
    ..prevParent = '${j[12]}';
}

class GdriveCatalog {
  final File? file;
  final byId = <String, GEntry>{};
  final _children = <String, Set<String>>{};
  String store = '';
  String epoch = _newEpoch();
  int seq = 0;

  /// Самое позднее время изменения, которое мы видели (по часам Google)
  int seen = 0;
  DateTime? lastFull;

  GdriveCatalog(this.file);

  static String _newEpoch() => Random.secure().nextInt(1 << 32).toRadixString(36);

  void reset(String newStore) {
    byId.clear();
    _children.clear();
    store = newStore;
    epoch = _newEpoch();
    seq = 0;
    seen = 0;
    lastFull = null;
  }

  Future<void> load() async {
    final f = file;
    if (f == null || !await f.exists()) return;
    try {
      final j = jsonDecode(await f.readAsString()) as Map;
      if (j['v'] != 1) return;
      reset('${j['store']}');
      epoch = '${j['epoch']}';
      seq = j['seq'] as int;
      seen = j['seen'] as int;
      lastFull = DateTime.tryParse('${j['full']}');
      for (final e in j['files'] as List) {
        _index(GEntry.fromJson(e as List));
      }
    } catch (_) {
      reset(''); // испорченный каталог не беда: скачаем заново
    }
  }

  Future<void> save() async {
    final f = file;
    if (f == null) return;
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'v': 1,
      'store': store,
      'epoch': epoch,
      'seq': seq,
      'seen': seen,
      'full': lastFull?.toIso8601String(),
      'files': [for (final e in byId.values) e.toJson()],
    }));
    await tmp.rename(f.path);
  }

  void _index(GEntry e) {
    final old = byId[e.id];
    if (old != null) _children[old.parent]?.remove(e.id);
    byId[e.id] = e;
    (_children[e.parent] ??= {}).add(e.id);
  }

  /// Принимает запись с Диска. Поиск Google отстаёт на секунды, поэтому старая запись свежую не заменяет
  bool put(GEntry e) {
    if (e.modified > seen) seen = e.modified;
    final old = byId[e.id];
    if (old != null) {
      if (e.modified < old.modified) return false;
      if (e.modified == old.modified && e.gid == old.gid && e.meta == old.meta && e.state == old.state && e.parent == old.parent) return false;
      e.prevParent = old.parent;
    }
    e.seq = ++seq;
    _index(e);
    return true;
  }

  /// Полная сверка: чего на Диске нет совсем, того нет и здесь. [before] — что появилось во время сверки, не трогаем
  void retain(Set<String> ids, int before) {
    for (final e in [...byId.values]) {
      if (ids.contains(e.id) || e.modified >= before || e.state == 'd') continue;
      final gone = GEntry(e.id, e.gid, e.parent, e.tag, e.meta, e.owner, e.folder, 'd', 0, e.created, e.modified, '')..seq = ++seq;
      _index(gone);
    }
  }

  GEntry? live(String id) {
    final e = byId[id];
    return e == null || e.state == 'd' ? null : e;
  }

  Iterable<GEntry> children(String parent) => (_children[parent] ?? const <String>{}).map((id) => byId[id]!);
}
