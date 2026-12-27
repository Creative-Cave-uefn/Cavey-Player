// Журнал правок общей библиотеки (хранилище на Google Диске).
//
// library.json — снимок на несколько мегабайт. Раньше каждый лайк переписывал его целиком, и двое правящих
// мешали друг другу. Теперь правка — маленький неизменяемый файл в папке cave-journal, а состояние у всех
// одинаковое: снимок + записи журнала по порядку. Накопившиеся записи иногда вливаются в снимок; их ID
// остаются в нём (absorbed), поэтому дважды запись не применится, даже если её файл ещё не удалён.

part of 'library.dart';

const _journalFolderName = 'cave-journal';
const _beforeJournalName = 'library-before-journal.json';

/// Сколько записей копим, прежде чем влить их в снимок
int journalCompactAt = 60;

/// Снимок и записи поверх него; работает в фоновом потоке
LibraryData replayJournal((Uint8List, List<(String, List)>) input) {
  final (bytes, entries) = input;
  final d = bytes.isEmpty ? LibraryData() : LibraryController._decodeLibrary(bytes);
  for (final (id, ops) in entries) {
    if (d.absorbed.contains(id)) continue;
    for (final op in ops) {
      if (op is Map) d.apply(op.cast<String, dynamic>());
    }
  }
  return d;
}

/// Подряд идущие «обновить треки» — в одну правку: сканирование без связи копило тысячи треков в каждой
List<Map<String, dynamic>> joinUpserts(List<Map<String, dynamic>> ops) {
  final out = <Map<String, dynamic>>[];
  for (final op in ops) {
    if (op['op'] == 'upsertTracks' && out.isNotEmpty && out.last['op'] == 'upsertTracks') {
      out.last = {...op, 'tracks': {...out.last['tracks'] as Map, ...op['tracks'] as Map}};
    } else {
      out.add(op);
    }
  }
  return out;
}

class _Journal {
  final String lib;
  String? folder;
  String? baseVersion;
  Uint8List? base;
  final ops = <String, List>{}; // записи не меняются: скачанное один раз верно всегда
  Set<String>? included; // что уже есть в data; null — неизвестно (программу только запустили)
  bool compacting = false;
  _Journal(this.lib);
}

extension LibraryJournal on LibraryController {
  Future<bool> _journalMode() async => await drive.storeId() != null;

  Future<_Journal> _openJournal() async {
    final lib = settings.libFileId!;
    final now = _journal;
    if (now != null && now.lib == lib) return now;
    final j = _Journal(lib);
    final saved = await store.readJson('journal_cache.json');
    if (saved is Map && saved['lib'] == lib) {
      try {
        j.base = await store.file('library_base.json').readAsBytes();
        j.baseVersion = '${saved['version']}';
      } catch (_) {}
      (saved['ops'] as Map? ?? const {}).forEach((k, v) => j.ops['$k'] = v as List);
    }
    return _journal = j;
  }

  Future<void> _saveJournal(_Journal j) =>
      store.writeJson('journal_cache.json', {'lib': j.lib, 'version': j.baseVersion, 'ops': j.ops});

  /// Записи журнала по порядку. Порядок задают часы Google, одинаковые для всех
  Future<List<DriveFile>> _journalFiles(String email, _Journal j) async {
    j.folder ??= (await drive.listChildren(email, settings.hubId!, nameEquals: _journalFolderName)).firstOrNull?.id;
    if (j.folder == null) return const [];
    final files = [for (final f in await drive.listChildren(email, j.folder!)) if (!f.isFolder) f];
    files.sort((a, b) => a.createdTime != b.createdTime ? a.createdTime.compareTo(b.createdTime) : a.id.compareTo(b.id));
    return files;
  }

  /// Приводит [data] к тому, что лежит на Диске, плюс ещё не отправленные правки
  Future<void> _reloadJournal() async {
    final gen = _flushGen;
    await _withHub((email) async {
      final j = await _openJournal();
      // Сначала журнал, потом снимок: пропавшая из списка запись точно есть в более свежем снимке
      final files = await _journalFiles(email, j);
      var meta = await drive.getFile(email, j.lib, fields: 'id,modifiedTime,version');
      final ids = {for (final f in files) f.id};
      if ('${meta['version']}' == j.baseVersion && j.base != null && j.included != null && j.included!.containsAll(ids)) {
        _maybeCompact(files);
        return;
      }
      if ('${meta['version']}' == _libVersion && ids.isEmpty && j.included == null && j.base != null && '${meta['version']}' == j.baseVersion) {
        j.included = {};
        return;
      }
      for (var attempt = 0; '${meta['version']}' != j.baseVersion || j.base == null; attempt++) {
        final bytes = await drive.download(email, j.lib);
        final after = await drive.getFile(email, j.lib, fields: 'id,modifiedTime,version');
        if (after['version'] == meta['version']) {
          await store.writeJsonParts('library_base.json', [bytes]);
          j
            ..base = bytes
            ..baseVersion = '${after['version']}';
        } else if (attempt >= 2) {
          throw LibraryException('Библиотека менялась при чтении, повторю позже');
        }
        meta = after;
      }
      await LibraryController._pool([for (final f in files) if (!j.ops.containsKey(f.id)) f], 6, (f) async {
        final raw = await drive.download(email, f.id);
        try {
          j.ops[f.id] = (jsonDecode(utf8.decode(raw)) as Map)['ops'] as List;
        } catch (e) {
          // Одна испорченная запись не должна закрывать библиотеку; файл остаётся на Диске
          AppLog.info('Журнал: запись ${f.id} не читается: $e');
          j.ops[f.id] = const [];
        }
      });
      j.ops.removeWhere((id, _) => !ids.contains(id));
      final latest = await compute(replayJournal, (j.base!, [for (final f in files) (f.id, j.ops[f.id]!)]));
      if (_flushing || gen != _flushGen || settings.libFileId != j.lib) return; // пока читали, сохранили своё
      // Правки, не дошедшие до прежнего сервера, хотя он ответил «сохранено»
      _pruneRecentOps();
      final restored = [
        for (final (op, _) in _recentOps)
          if (op['oid'] is String && !latest.appliedOps.containsKey(op['oid']) && !_pending.any((p) => p['oid'] == op['oid'])) op
      ];
      if (restored.isNotEmpty) {
        _pending.insertAll(0, restored);
        _scheduleFlush();
      }
      _clearRecentOps();
      for (final op in _pending) {
        latest.apply(op);
      }
      data = latest;
      j.included = ids;
      _libModified = meta['modifiedTime'] as String?;
      _libVersion = j.baseVersion;
      await _saveJournal(j);
      await _saveLocal();
      _reassertRecentMeta();
      _changed();
      _maybeCompact(files);
      unawaited(processDeletions());
    });
    syncError = null;
  }

  /// Отправляет правки одной записью. Чужие правки при этом не читаются и не затрагиваются
  Future<void> _writeJournal(String email, List<Map<String, dynamic>> batch) async {
    final j = await _openJournal();
    await _journalFiles(email, j);
    j.folder ??= await drive.createFolder(email, _journalFolderName, parent: settings.hubId);
    final ops = joinUpserts(batch);
    final f = await drive.createFile(email, j.folder!, 'j-${DateTime.now().millisecondsSinceEpoch}.json', jsonEncode({'ops': ops}));
    if (settings.libFileId != j.lib) throw _Abandoned();
    j.ops['${f['id']}'] = ops;
    j.included?.add('${f['id']}');
    await _saveJournal(j);
  }

  void _maybeCompact(List<DriveFile> files) {
    if (files.where((f) => !data.absorbed.contains(f.id)).length >= journalCompactAt) unawaited(_compactJournal());
  }

  /// Вливает записи в снимок. Если снимок тем временем сменил кто-то другой, просто уступаем ему
  Future<void> _compactJournal() async {
    final j = await _openJournal();
    if (j.compacting || j.base == null) return;
    j.compacting = true;
    try {
      await _withHub((email) async {
        final files = await _journalFiles(email, j);
        if (files.any((f) => !j.ops.containsKey(f.id))) return; // есть непрочитанные — в следующий раз
        final base = j.base!, version = j.baseVersion!;
        final snapshot = await compute(replayJournal, (base, [for (final f in files) (f.id, j.ops[f.id]!)]));
        final first = snapshot.absorbed.isEmpty;
        final fresh = [for (final f in files) if (!snapshot.absorbed.contains(f.id)) f.id];
        final ids = {for (final f in files) f.id};
        // Нечитаемую запись не удаляем: её файл пригодится для разбора
        snapshot.absorbed
          ..retainAll(ids)
          ..addAll(fresh.where((id) => j.ops[id]!.isNotEmpty));
        if (first && (await drive.listChildren(email, settings.hubId!, nameEquals: _beforeJournalName)).isEmpty) {
          await drive.createFile(email, settings.hubId!, _beforeJournalName, utf8.decode(base));
        }
        final text = await compute(LibraryController._encodeLibrary, snapshot);
        try {
          await drive.updateFileWithVersion(email, j.lib, text, expectVersion: version);
        } on DriveException catch (e) {
          if (e.status == 409) return;
          rethrow;
        }
        for (final id in snapshot.absorbed.toList()) {
          try {
            await drive.deleteFile(email, id);
          } on DriveException catch (e) {
            if (!e.forbidden && !e.notFound) rethrow; // чужую запись удалит её автор или модератор
          }
        }
        AppLog.info('Журнал: в снимок влито записей: ${fresh.length}');
      });
    } catch (e) {
      AppLog.info('Журнал: снимок обновим позже: $e');
    } finally {
      j.compacting = false;
    }
  }
}
