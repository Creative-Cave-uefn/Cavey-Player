import 'dart:async';
import 'package:characters/characters.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;

import '../config.dart';
import 'auth.dart';
import 'image_tools.dart' show coverUploadTimeout;
import 'save_tracker.dart';
import 'log.dart';
import 'notices.dart' show maxAddedTracksInEvent;
import 'drive.dart';
import 'models.dart';
import 'store.dart';
import 'tags.dart';
import 'text_fold.dart';
import 'broker.dart';
import 'cloud/vps_drive.dart';
import 'upload_queue.dart';

part 'library_journal.dart';

/// Внутренний сигнал: библиотеку отключили или сменили, пока шло сохранение
class _Abandoned implements Exception {}

/// Снимок «куда смотрит это приложение»: нужен, чтобы понять, в какой библиотеке и папке данных человек сидит
class LocationReport {
  String? hubId, hubName, libFileId, libModified, dataId, error;
  int libSize = 0, libraryFilesInHub = 0, dataFolderCount = 0, dataFiles = 0;
  bool dataOverride = false;
}

class LibraryException implements Exception {
  final String message;
  LibraryException(this.message);
  @override
  String toString() => message;
}

class Album {
  final String key;
  final String title;
  final String artist;
  final List<Track> tracks;

  /// Все причастные исполнители: самые частые первыми
  final List<String> artists;

  /// Ключи «исполнитель + название», из которых склеен альбом (старые ссылки и обложки ведут сюда)
  final Set<String> keys;
  Album(this.key, this.title, this.artist, this.tracks, {List<String>? artists, Set<String>? keys})
      : artists = artists ?? splitArtists(artist),
        keys = keys ?? {key};
  Track get coverTrack => tracks.firstWhere((t) => t.hasCover, orElse: () => tracks.first);
  String get year => tracks.map((t) => t.year).firstWhere((y) => y.isNotEmpty, orElse: () => '');
}

class Artist {
  final String key;
  final String name;
  final List<Track> tracks;
  final int? _albums;
  Artist(this.key, this.name, this.tracks, {int? albums}) : _albums = albums;
  int get albums => _albums ?? tracks.map((t) => t.albumKey).toSet().length;
  Track get coverTrack => tracks.firstWhere((t) => t.hasCover, orElse: () => tracks.first);
}

class UploadStatus {
  bool running = false;
  int total = 0;
  int done = 0;
  int failed = 0;
  int skipped = 0; // уже были в библиотеке
  int deferred = 0; // не загрузились сейчас, лежат в очереди «Ожидают загрузки»
  String current = '';
  double fileProgress = 0;
}

class ScanStatus {
  bool running = false;
  String text = '';
  int done = 0;
  int total = 0;
}

class LibraryController extends ChangeNotifier {
  final AppStore store;
  final Settings settings;
  final AccountManager accounts;
  final DriveApi drive;

  LibraryData data = LibraryData();
  final List<Map<String, dynamic>> _pending = [];

  /// Недавно сохранённые правки полей (setMeta). Если другой клиент в то же время переписал library.json
  /// со старой копией, наша правка (например, ник) пропадёт; здесь мы это замечаем и сохраняем её заново
  final List<(Map<String, dynamic>, DateTime)> _recentMeta = [];

  /// Locally durable reconciliation ledger: if a stale peer overwrites a
  /// recently saved operation, requeue it on the next reload. Shared snapshots
  /// carry bounded appliedOps IDs so normal reloads do not replay anything.
  final List<(Map<String, dynamic>, DateTime)> _recentOps = [];

  void _clearRecentOps() {
    _recentOps.clear();
    unawaited(store.writeJson('recent_ops.json', {'hub': settings.hubId, 'ops': []}));
  }

  Future<void> _saveRecentOps() => store.writeJson('recent_ops.json', {
    'hub': settings.hubId,
    'ops': [
      for (final (op, recordedAt) in _recentOps)
        {'op': op, 'at': recordedAt.toIso8601String()},
    ],
  });

  void _pruneRecentOps() {
    // Recover overlapping edits promptly, but do not replay an old edit over
    // a different user's deliberate change hours later.
    final cutoff = DateTime.now().subtract(const Duration(minutes: 10));
    _recentOps.removeWhere((item) => item.$2.isBefore(cutoff));
    if (_recentOps.length > 300) {
      _recentOps.removeRange(0, _recentOps.length - 300);
    }
  }
  int _flushGen = 0;

  /// Что человек сейчас сохраняет на Диск (для значка внизу справа)
  final SaveTracker saves = SaveTracker();
  final Map<String, int> _opToken = {};
  final Map<int, Set<String>> _tokenOps = {};
  final Map<String, Map<String, dynamic>> _undo = {};
  final Map<int, String> _tokenLabel = {};
  int _failStreak = 0;

  /// Картинки, которые уже показываются, но ещё грузятся на Диск: 'id|поле' → временный id картинки.
  /// Только для показа, в общую библиотеку никогда не попадают
  final Map<String, String> _shown = {};
  String? _libModified;
  String? _libVersion;
  _Journal? _journal;
  bool _flushing = false;
  Timer? _flushTimer;
  Timer? _pollTimer;
  Timer? _scanTimer;
  String? syncError;
  final ScanStatus scan = ScanStatus();

  /// Короткие сообщения для всплывающих уведомлений
  final StreamController<String> messages = StreamController<String>.broadcast();

  /// Телефон читает общий индекс и не запускает тяжёлые сканирования Drive: их делает компьютер
  final bool mobileReadOnlyIndex;

  LibraryController(this.store, this.settings, this.accounts, this.drive, {this.mobileReadOnlyIndex = false});

  /// Брокер загрузки (Apps Script): открывает сессии загрузки от имени владельца библиотеки
  late final UploadBroker broker = UploadBroker(accounts, drive);

  /// Файлы, которые не удалось загрузить сразу: ждут в очереди и уходят на Диск позже
  late final UploadQueue uploadQueue = UploadQueue(store);
  Timer? _queueTimer;

  bool get hasHub => settings.hubId != null && settings.libFileId != null;
  String? get me => accounts.primary?.email;

  /// Один из подключённых к приложению аккаунтов Google (а не только основной)
  bool isMyAccount(String email) =>
      email.isNotEmpty && accounts.accounts.any((a) => a.email.toLowerCase() == email.toLowerCase());

  /// Для файла, загруженного через брокера, записанный в треке загрузивший должен совпадать со свойством на Диске
  static bool _uploaderStale(Track old, DriveFile f) =>
      f.viaBroker && (old.by != f.uploaderEmail || old.uploadSource.isEmpty);
  bool get hasUnsavedChanges => _pending.isNotEmpty;

  Future<void> saveSettings() => store.writeJson('settings.json', settings.toJson());

  /// Личная настройка вида изменилась: сохраняем и перерисовываем экраны, которые слушают библиотеку
  void viewChanged() {
    unawaited(saveSettings());
    notifyListeners();
  }

  // ---------- запуск ----------

  Future<void> start() async {
    final cached = await store.readJson('library_cache.json');
    if (cached is Map && cached['hub'] == settings.hubId) {
      data = LibraryData.fromJson(cached['data']);
      _libModified = cached['modified'] as String?;
      _libVersion = cached['version'] as String?;
    }
    final recent = await store.readJson('recent_ops.json');
    if (recent is Map && recent['hub'] == settings.hubId) {
      for (final item in (recent['ops'] as List? ?? const [])) {
        if (item is! Map || item['op'] is! Map) continue;
        final raw = item['op'] as Map;
        final id = raw['oid'];
        final date = DateTime.tryParse('${item['at'] ?? ''}');
        if (id is String && id.isNotEmpty && date != null) {
          _recentOps.add((Map<String, dynamic>.from(raw), date));
        }
      }
      _pruneRecentOps();
    }
    await uploadQueue.load();
    if (settings.view.remove('storage.moved') != null) {
      await uploadQueue.unstick();
      await saveSettings();
    }
    final pend = await store.readJson('pending_ops.json');
    if (pend is List) {
      for (final op in pend) {
        if (op is Map<String, dynamic>) {
          _pending.add(op);
          data.apply(op);
        }
      }
    }
    _changed();
    if (hasHub) _goOnline();
  }

  void _goOnline() {
    _pollTimer?.cancel();
    _scanTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 30), (_) => _poll());
    if (!mobileReadOnlyIndex) {
      _scanTimer = Timer.periodic(const Duration(minutes: 10), (_) => scanAll(quiet: true).then((_) => fillDurations()));
    }
    _queueTimer?.cancel();
    _queueTimer = Timer.periodic(const Duration(minutes: 5), (_) => unawaited(retryPendingUploads()));
    () async {
      try {
        if (await _storeReplaced()) return;
        await reload(ifChanged: true);
        await _ensureHubSource();
        if (_pending.isNotEmpty) _scheduleFlush();
        if (!mobileReadOnlyIndex) {
          await scanAll(quiet: true);
          unawaited(fillDurations());
        }
        unawaited(retryPendingUploads());
      } catch (e) {
        _report(e);
      }
    }();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _scanTimer?.cancel();
    _queueTimer?.cancel();
    _flushTimer?.cancel();
    super.dispose();
  }

  // ---------- общая папка «Cave Player» ----------

  /// Музыку естественно класть прямо в общую папку, поэтому она тоже сканируется.
  /// Добавляем её в источники один раз на этом компьютере: если её потом
  /// уберут из списка, сами не возвращаем.
  Future<void> _ensureHubSource() async {
    final hub = settings.hubId;
    if (hub == null || settings.hubSourceChecked == hub) return;
    if (!data.sources.any((s) => s.id == hub)) {
      commit({
        'op': 'addSource',
        'source': Source(
          id: hub,
          name: 'Cave Player',
          addedBy: me ?? settings.hubEmail ?? '',
          addedAt: DateTime.now().millisecondsSinceEpoch,
        ).toJson(),
      });
    }
    settings.hubSourceChecked = hub;
    await saveSettings();
  }

  /// Выполняет действие от имени аккаунта, у которого есть доступ к общей папке.
  Future<T> _withHub<T>(Future<T> Function(String email) fn) async {
    final cached = settings.hubEmail;
    if (cached != null && accounts.byEmail(cached) != null) {
      try {
        return await fn(cached);
      } on DriveException catch (e) {
        if (!e.notFound && !e.forbidden) rethrow;
      }
    }
    for (final a in accounts.accounts) {
      if (a.email == cached) continue;
      try {
        await drive.getFile(a.email, settings.hubId!, fields: 'id');
      } on DriveException catch (e) {
        if (e.notFound || e.forbidden) continue;
        rethrow;
      }
      settings.hubEmail = a.email;
      await saveSettings();
      return fn(a.email);
    }
    throw LibraryException('Ни у одного подключённого аккаунта нет доступа к папке «Cave Player». '
        'Попросите друга поделиться ею с вами.');
  }

  /// Библиотеку снесли (или вернули) с другого устройства: прежняя папка и правки к ней больше не относятся.
  /// Старое обратно не заливаем, подключаемся к тому, что лежит в хранилище сейчас
  Future<bool> _storeReplaced() async {
    final id = await drive.storeId();
    final known = settings.view['storage.id'];
    if (id == null || known == id) return false;
    settings.view['storage.id'] = id;
    await saveSettings();
    if (known == null) return false;
    await _startOver();
    await autoJoin();
    return true;
  }

  Future<void> _startOver() async {
    await leaveHub();
    settings.autoJoinDisabled = false;
    await store.writeJson('pending_ops.json', _pending);
    await saveSettings();
  }

  /// Сносит общую библиотеку у всех и начинает пустую. [wipe] — запрос к шлюзу
  Future<void> wipeLibrary(Future<void> Function() wipe) async {
    await wipe();
    settings.view['storage.id'] = await drive.storeId() ?? '';
    await _startOver();
    await createHub(accounts.primary!.email);
  }

  void _forgetScanCursors() {
    settings.view.removeWhere((key, _) => key.startsWith('changes.'));
  }

  Future<void> createHub(String email) async {
    _forgetScanCursors();
    final folder = await drive.createFolder(email, 'Cave Player');
    final fresh = LibraryData();
    final acc = accounts.byEmail(email);
    if (acc != null) fresh.members[email] = acc.name;
    final f = await drive.createFile(email, folder, 'library.json', jsonEncode(fresh.toJson()));
    settings
      ..hubId = folder
      ..hubEmail = email
      ..libFileId = f['id'] as String
      ..autoJoinDisabled = false
      ..dataFolderOverride = null;
    _dataFolderId = null;
    dataFolders = const [];
    _libModified = f['modifiedTime'] as String?;
    _libVersion = null;
    data = fresh;
    _pending.clear();
    _clearRecentOps();
    await saveSettings();
    await _saveLocal();
    _changed();
    _goOnline();
  }

  Future<void> joinHub(String input) async {
    _forgetScanCursors();
    var id = parseDriveId(input);
    if (id == null) throw LibraryException('Это не похоже на ссылку на папку Google Диска');
    for (final a in accounts.accounts) {
      Map<String, dynamic> meta;
      try {
        meta = await drive.getFile(a.email, id!, fields: 'id,name,mimeType,parents');
      } on DriveException catch (e) {
        if (e.notFound || e.forbidden) continue;
        rethrow;
      }
      if (meta['mimeType'] != 'application/vnd.google-apps.folder') {
        // Ссылка прямо на library.json: берём папку, в которой он лежит
        final parents = meta['parents'];
        if (meta['name'] == 'library.json' && parents is List && parents.isNotEmpty) {
          id = '${parents.first}';
        } else {
          throw LibraryException('По ссылке файл, а нужна папка «Cave Player» или сам файл library.json');
        }
      }
      final found = await drive.listChildren(a.email, id!, nameEquals: 'library.json');
      if (found.isEmpty) {
        // Раньше здесь создавалась новая пустая библиотека: если вставить ссылку на папку с музыкой,
        // человек оказывался в отдельной пустой библиотеке без плейлистов и друзей
        throw LibraryException('В этой папке нет общей библиотеки Cavey (файла library.json). '
            'Нужна ссылка на папку «Cave Player», а не на папку с музыкой.');
      }
      // Если в папке несколько library.json, настоящий — самый большой
      found.sort((x, y) => y.size.compareTo(x.size));
      final libId = found.first.id;
      if (hasHub) await flushNow();
      settings
        ..hubId = id
        ..hubEmail = a.email
        ..libFileId = libId
        ..autoJoinDisabled = false
        ..dataFolderOverride = null;
      _dataFolderId = null;
      dataFolders = const [];
      data = LibraryData();
      _pending.clear();
      _clearRecentOps();
      _libModified = null;
      _libVersion = null;
      await saveSettings();
      await reload();
      final p = accounts.primary;
      if (p != null) commit({'op': 'members', 'm': {p.email: p.name}});
      _goOnline();
      return;
    }
    throw LibraryException('Ни у одного подключённого аккаунта нет доступа к этой папке. '
        'Проверьте, что друг поделился ею с вашей почтой.');
  }

  // ---------- где лежат данные ----------

  /// Переносит библиотеку в другую папку Диска: создаёт там library.json с текущим содержимым
  /// и дальше работает с ним. Старый файл не трогаем — друзья, которые на него смотрят, ничего не потеряют.
  Future<void> moveLibraryTo(String input) async {
    _forgetScanCursors();
    final id = parseDriveId(input);
    if (id == null) throw LibraryException('Это не похоже на ссылку на папку Google Диска');
    if (!hasHub) throw LibraryException('Сначала подключитесь к библиотеке');
    if (id == settings.hubId) throw LibraryException('Библиотека уже лежит в этой папке');
    await flushNow();
    final email = await accessFor(id, recheck: true);
    final meta = await drive.getFile(email, id, fields: 'id,name,mimeType');
    if (meta['mimeType'] != 'application/vnd.google-apps.folder') {
      throw LibraryException('По ссылке файл, а нужна папка');
    }
    final existing = await drive.listChildren(email, id, nameEquals: 'library.json');
    if (existing.isNotEmpty) {
      throw LibraryException('В этой папке уже есть library.json. Чтобы работать с ним, используйте «Подключить другую папку».');
    }
    final f = await drive.createFile(email, id, 'library.json', jsonEncode(data.toJson()));
    settings
      ..hubId = id
      ..hubEmail = email
      ..libFileId = f['id'] as String
      ..autoJoinDisabled = false;
    _libModified = f['modifiedTime'] as String?;
    _libVersion = null;
    _clearRecentOps();
    _dataFolderId = null;
    dataFolders = const [];
    await saveSettings();
    await _saveLocal();
    _changed();
    _goOnline();
  }

  /// Своя папка для статусов, ленты и чартов (cave-data). Можно дать ссылку на саму cave-data
  /// или на любую папку: тогда cave-data найдётся внутри неё или будет создана.
  Future<void> setDataFolder(String input) async {
    final id = parseDriveId(input);
    if (id == null) throw LibraryException('Это не похоже на ссылку на папку Google Диска');
    final email = await accessFor(id, recheck: true);
    final meta = await drive.getFile(email, id, fields: 'id,name,mimeType');
    if (meta['mimeType'] != 'application/vnd.google-apps.folder') {
      throw LibraryException('По ссылке файл, а нужна папка');
    }
    var target = id;
    if (meta['name'] != dataFolderName) {
      final inside = (await drive.listChildren(email, id, nameEquals: dataFolderName)).where((f) => f.isFolder).toList()
        ..sort((a, b) => a.createdTime.compareTo(b.createdTime));
      target = inside.isNotEmpty ? inside.first.id : await drive.createFolder(email, dataFolderName, parent: id);
    }
    settings.dataFolderOverride = target;
    _dataFolderId = null;
    dataFolders = const [];
    await saveSettings();
    _changed();
  }

  /// Вернуть cave-data на обычное место: внутри общей папки
  Future<void> resetDataFolder() async {
    settings.dataFolderOverride = null;
    _dataFolderId = null;
    dataFolders = const [];
    await saveSettings();
    _changed();
  }

  /// Что реально используется сейчас: для диагностики на странице «Папки с музыкой»
  Future<LocationReport> locationReport() async {
    final r = LocationReport();
    final hub = settings.hubId, lib = settings.libFileId;
    r.hubId = hub;
    r.libFileId = lib;
    r.dataOverride = settings.dataFolderOverride != null;
    if (hub == null || lib == null) return r;
    try {
      await _withHub((email) async {
        try {
          r.hubName = (await drive.getFile(email, hub, fields: 'id,name'))['name'] as String?;
        } catch (_) {}
        try {
          final m = await drive.getFile(email, lib, fields: 'id,name,size,modifiedTime');
          r.libSize = int.tryParse('${m['size'] ?? 0}') ?? 0;
          r.libModified = m['modifiedTime'] as String?;
        } catch (_) {}
        final strays = await drive.listChildren(email, hub, nameEquals: 'library.json');
        r.libraryFilesInHub = strays.length;
        final dataId = await dataFolder();
        r.dataId = dataId;
        r.dataFolderCount = dataFolders.length;
        final files = await drive.listChildren(email, dataId);
        r.dataFiles = files.where((f) => f.name.startsWith('user-')).length;
      });
    } catch (e) {
      r.error = '$e';
    }
    return r;
  }

  /// Ищет общую библиотеку сам: сначала папку из настроек сборки, потом любую
  /// library.json на Дисках подключённых аккаунтов. Так друзьям не нужна ссылка.
  Future<bool> autoJoin({bool manual = false}) async {
    if (hasHub || accounts.accounts.isEmpty) return hasHub;
    // После «Отключиться от библиотеки» ищем только по явной просьбе человека
    if (settings.autoJoinDisabled && !manual) return false;
    if (kDefaultLibraryId.isNotEmpty) {
      try {
        await joinHub(kDefaultLibraryId);
        return true;
      } catch (_) {
        // к папке по умолчанию нет доступа — поищем другие
      }
    }
    // Настоящая библиотека — самый большой library.json: случайный пустой файл, даже свежий, её не перебьёт
    final found = <(String, int)>[];
    for (final a in accounts.accounts) {
      try {
        for (final f in await drive.findLibraries(a.email)) {
          final parents = f['parents'];
          if (parents is List && parents.isNotEmpty && !found.any((x) => x.$1 == '${parents.first}')) {
            found.add(('${parents.first}', int.tryParse('${f['size'] ?? 0}') ?? 0));
          }
        }
      } catch (_) {
        // этот аккаунт не смог поискать — пробуем остальные
      }
    }
    found.sort((a, b) => b.$2.compareTo(a.$2));
    for (final id in [for (final x in found) x.$1]) {
      try {
        await joinHub(id);
        return true;
      } catch (_) {
        continue;
      }
    }
    return false;
  }

  /// Приглашает друга: доступ редактора к общей папке и ко всем папкам с музыкой,
  /// которыми этот аккаунт может делиться. Возвращает папки, которые не удалось расшарить.
  Future<List<String>> invite(String friendEmail) async {
    final email = friendEmail.trim().toLowerCase();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      throw LibraryException('Это не похоже на адрес почты');
    }
    const note = 'Приглашаю в нашу общую музыкальную библиотеку Cavey. '
        'Установи Cavey и войди через Google с этой почтой — библиотека подключится сама.';
    await _withHub((me) => drive.share(me, settings.hubId!, email, message: note));
    final failed = <String>[];
    for (final s in data.sources) {
      if (s.id == settings.hubId) continue;
      try {
        final who = await accessFor(s.id);
        await drive.share(who, s.id, email, role: 'reader');
      } catch (_) {
        failed.add(s.name);
      }
    }
    return failed;
  }

  /// Для соседних модулей: выполнить запрос от аккаунта с доступом к общей папке
  Future<T> withHub<T>(Future<T> Function(String email) fn) => _withHub(fn);

  /// События для ленты: загрузки, новые плейлисты, лайки
  void Function(Map<String, dynamic> event)? onEvent;

  // ---------- служебная папка cave-data внутри общей папки ----------

  String? _dataFolderId;
  Future<String>? _dataFolderFuture;

  /// Все папки cave-data: из-за одновременного создания в старых версиях их могло стать несколько
  List<String> dataFolders = const [];

  /// Папка для журналов, статусов «сейчас слушаю» и ленты событий.
  /// Ищется и создаётся один раз; если папок несколько, всегда берём самую старую,
  /// чтобы все компьютеры писали в одну и ту же.
  Future<String> dataFolder() {
    final cached = _dataFolderId;
    if (cached != null) return Future.value(cached);
    final own = settings.dataFolderOverride;
    if (own != null) {
      dataFolders = [own];
      return Future.value(_dataFolderId = own);
    }
    return _dataFolderFuture ??= _withHub((email) async {
      final found = (await drive.listChildren(email, settings.hubId!, nameEquals: dataFolderName))
          .where((f) => f.isFolder)
          .toList()
        ..sort((a, b) => a.createdTime.compareTo(b.createdTime));
      final id = found.isNotEmpty ? found.first.id : await drive.createFolder(email, dataFolderName, parent: settings.hubId);
      dataFolders = found.isNotEmpty ? [for (final f in found) f.id] : [id];
      if (found.length > 1) AppLog.warn('Найдено несколько папок cave-data: ${found.length}, используем самую старую');
      _dataFolderId = id;
      return id;
    }).whenComplete(() => _dataFolderFuture = null);
  }

  static const dataFolderName = 'cave-data';

  /// Кладёт журнал в общую папку, чтобы его мог посмотреть тот, кто чинит приложение
  Future<void> uploadLog(String text) async {
    final folder = await dataFolder();
    final who = (me ?? 'unknown').split('@').first;
    final ts = DateTime.now().toIso8601String().split('.').first.replaceAll(':', '-');
    await _withHub((e) => drive.createFile(e, folder, 'log-$who-$ts.txt', text, mime: 'text/plain'));
  }

  /// Отключает этот компьютер от библиотеки. Только локально: ни одной общей операции
  /// (удаление треков или папок) в library.json не пишется, у друзей всё остаётся как было.
  /// После этого библиотеку сами больше не ищем: подключиться можно только вручную.
  Future<void> leaveHub() async {
    _forgetScanCursors();
    _pollTimer?.cancel();
    _scanTimer?.cancel();
    _flushTimer?.cancel();
    settings
      ..hubId = null
      ..hubEmail = null
      ..libFileId = null
      ..dataFolderOverride = null
      ..autoJoinDisabled = true
      ..sourceAccess.clear();
    data = LibraryData();
    _pending.clear();
    _clearRecentOps();
    _libModified = null;
    _libVersion = null;
    _dataFolderId = null;
    dataFolders = const [];
    await saveSettings();
    await _saveLocal();
    _changed();
  }

  // ---------- синхронизация ----------

  Future<(LibraryData, Uint8List)> _downloadLatest(String email) async {
    final bytes = await drive.download(email, settings.libFileId!);
    if (bytes.isEmpty) return (LibraryData(), bytes);
    // И6: разбор большого JSON — в фоновом потоке, чтобы интерфейс не дёргался
    // Разбор и сборка библиотеки (7 тысяч треков) — целиком в фоновом потоке: готовые данные
    // возвращаются без копирования, а не разобранный JSON, который потом собирался в главном
    final data = bytes.length > 200000 ? await compute(_decodeLibrary, bytes) : _decodeLibrary(bytes);
    return (data, bytes);
  }

  static LibraryData _decodeLibrary(Uint8List bytes) => LibraryData.fromJson(_decodeJson(bytes));
  static String _encodeLibrary(LibraryData d) => jsonEncode(d.toJson());

  static dynamic _decodeJson(Uint8List bytes) => jsonDecode(utf8.decode(bytes));

  /// [known] — свойства файла библиотеки, только что прочитанные с Диска (их не спрашиваем ещё раз).
  /// [ifChanged] — скачивать, только если файл на Диске не тот, что уже лежит в кэше
  Future<void> reload({Map<String, dynamic>? known, bool ifChanged = false}) async {
    if (!hasHub) return;
    if (await _journalMode()) return _reloadJournal();
    final elapsed = Stopwatch()..start();
    final gen = _flushGen;
    Uint8List? raw;
    var skipped = false;
    await _withHub((email) async {
      // Ensure metadata and JSON describe the SAME remote revision.
      // Another client may write while the download is in flight.
      for (var attempt = 0; attempt < 3; attempt++) {
        final before = attempt == 0 && known != null
            ? known
            : await drive.getFile(email, settings.libFileId!, fields: 'id,modifiedTime,version');
        // Кэш уже совпадает с Диском (обычный запуск): 4 МБ заново не качаем
        if (ifChanged && attempt == 0 && _libModified != null && _libVersion != null &&
            before['modifiedTime'] == _libModified && before['version']?.toString() == _libVersion) {
          skipped = true;
          return;
        }
        final (latest, bytes) = await _downloadLatest(email);
        final after = await drive.getFile(email, settings.libFileId!,
            fields: 'id,modifiedTime,version');
        if (before['version'] != after['version'] ||
            before['modifiedTime'] != after['modifiedTime']) {
          if (attempt == 2) throw LibraryException('Библиотека менялась при чтении, повторю позже');
          continue;
        }
        // A local flush completed during the read: do not replace its result.
        if (_flushing || gen != _flushGen) return;
        // Replay lost committed edits BEFORE current unsaved edits. Newer
        // local changes must win when both modify the same field.
        _pruneRecentOps();
        final restored = <Map<String, dynamic>>[];
        for (final (op, _) in _recentOps) {
          final id = op['oid'];
          if (id is! String || latest.appliedOps.containsKey(id) ||
              _pending.any((p) => p['oid'] == id)) continue;
          latest.apply(op);
          restored.add(op);
        }
        for (final op in _pending) {
          latest.apply(op);
        }
        // Скачанный файл и есть новая библиотека, если поверх него ничего не легло: его и сохраним как кэш
        raw = restored.isEmpty && _pending.isEmpty ? bytes : null;
        if (restored.isNotEmpty) {
          _pending.insertAll(0, restored);
          AppLog.info('Синхронизация: восстановлено локальных операций: ${restored.length}');
          unawaited(store.writeJson('pending_ops.json', _pending));
          _scheduleFlush();
        }
        data = latest;
        _libModified = after['modifiedTime'] as String?;
        _libVersion = after['version']?.toString();
        break;
      }
    });
    syncError = null;
    if (skipped) {
      AppLog.info('Библиотека на Диске не менялась, беру кэш (${elapsed.elapsedMilliseconds} мс)');
      unawaited(processDeletions());
      return;
    }
    _reassertRecentMeta();
    final r = raw;
    if (r != null && _pending.isEmpty) {
      await _saveLocalRaw(r);
    } else {
      await _saveLocal();
    }
    _changed();
    AppLog.info('Perf: library.reload ${elapsed.elapsedMilliseconds}ms, '
        'tracks=${data.tracks.length}, pending=${_pending.length}');
    // Кто-то из друзей удалил мои файлы — удаляем их с Диска
    unawaited(processDeletions());
  }

  /// Правки полей за последние минуты, которых нет в скачанной копии, сохраняем ещё раз
  void _reassertRecentMeta() {
    final cutoff = DateTime.now().subtract(const Duration(minutes: 3));
    _recentMeta.removeWhere((r) => r.$2.isBefore(cutoff));
    if (_recentMeta.isEmpty) return;
    final want = <String, Map<String, String>>{};
    for (final r in _recentMeta) {
      (r.$1['meta'] as Map).forEach((id, fields) {
        want['$id'] = {...?want['$id'], ...(fields as Map).map((a, b) => MapEntry('$a', '$b'))};
      });
    }
    final lost = <String, Map<String, String>>{};
    want.forEach((id, fields) {
      fields.forEach((k, v) {
        if ((data.edits[id]?[k] ?? '') != v) lost.putIfAbsent(id, () => {})[k] = v;
      });
    });
    if (lost.isNotEmpty) {
      AppLog.info('Правки пропали из скачанной копии, сохраняю заново: ${lost.length}');
      // Повторное сохранение само в «недавние» не попадает, иначе при спорной правке двух людей мы бы бесконечно переписывали друг друга
      commit({'op': 'setMeta', 'meta': lost, 're': true});
    }
  }

  DateTime? _lastPollAt;
  Future<void> _poll() async {
    if (!hasHub || _flushing || _pending.isNotEmpty) return;
    // Окно скрыто — библиотеку сверяем раз в 3 минуты вместо 30 секунд
    AppLifecycleState? st;
    try {
      st = WidgetsBinding.instance.lifecycleState;
    } catch (_) {}
    final hidden = st == AppLifecycleState.hidden || st == AppLifecycleState.paused;
    if (hidden && DateTime.now().difference(_lastPollAt ?? DateTime(2000)) < const Duration(minutes: 3)) return;
    _lastPollAt = DateTime.now();
    try {
      if (await _storeReplaced()) return;
      if (await _journalMode()) return await _reloadJournal();
      final meta = await _withHub((e) => drive.getFile(e, settings.libFileId!, fields: 'id,modifiedTime,version'));
      if (meta['modifiedTime'] != _libModified ||
          (_libVersion != null && meta['version']?.toString() != _libVersion)) {
        await reload(known: meta);
      }
    } catch (_) {
      // нет сети — попробуем в следующий раз
    }
  }

  /// [label] — правка человека: пока она не дошла до Диска, внизу справа видно, что именно сохраняется;
  /// если Диск так и не принял правку, она откатывается ([undo] — как вернуть прежнее). [token] — уже начатое сохранение
  void commit(Map<String, dynamic> op, {String? label, int? token, Map<String, dynamic>? undo}) {
    // Отключились от библиотеки, а сканирование ещё дописывает: эти правки уже ничьи
    if (!hasHub) {
      if (token != null) saves.end(token);
      return;
    }
    op.putIfAbsent('oid', () => '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}');
    final oid = op['oid'] as String;
    if (label != null && token == null) token = beginSave(label);
    if (token != null) {
      _opToken[oid] = token;
      (_tokenOps[token] ??= <String>{}).add(oid);
      if (undo != null) _undo[oid] = undo;
    }
    data.apply(op);
    _pending.add(op);
    _changed();
    unawaited(store.writeJson('pending_ops.json', _pending));
    _scheduleFlush();
  }

  /// Before a process exits, make the journal durable independently of the
  /// cloud. Pending edits will be replayed on next launch if offline.
  Future<void> persistForExit() async {
    _flushTimer?.cancel();
    final pending = List<Map<String, dynamic>>.of(_pending);
    await store.writeJson('pending_ops.json', pending);
    if (_localTimer != null) {
      _localTimer!.cancel();
      _localTimer = null;
      await _saveLocalNow();
    }
  }

  /// Сохраняет накопленные правки на Диск сразу — перед выходом из приложения
  Future<void> flushNow() async {
    _flushTimer?.cancel();
    if (_pending.isEmpty || !hasHub) return;
    await _flush().timeout(const Duration(seconds: 6), onTimeout: () {});
    if (_localTimer != null) {
      _localTimer!.cancel();
      _localTimer = null;
      await _saveLocalNow();
    }
  }

  void _scheduleFlush([Duration? delay]) {
    _flushTimer?.cancel();
    // Во время сканирования правок много — копим их и сохраняем реже
    _flushTimer = Timer(delay ?? Duration(milliseconds: scan.running ? 6000 : 800), _flush);
  }

  Future<void> _flush() async {
    if (_flushing || _pending.isEmpty || !hasHub) return;
    final elapsed = Stopwatch()..start();
    _flushing = true;
    final batch = List<Map<String, dynamic>>.of(_pending);
    final libAtStart = settings.libFileId;
    var journaled = false;
    try {
      await _withHub((email) async {
        if (await _journalMode()) {
          await _writeJournal(email, batch);
          journaled = true;
          if (settings.libFileId != libAtStart || _pending.length < batch.length) throw _Abandoned();
          _pending.removeRange(0, batch.length);
          _flushGen++;
          return;
        }
        // File version (monotonic) detects concurrent writes even when two
        // modifiedTime values are equal. A local snapshot is mandatory:
        // commit() may mutate data while this network request is awaiting.
        late LibraryData latest;
        String? modified;
        String? writtenVersion;
        for (var attempt = 0;; attempt++) {
          final before = await drive.getFile(email, settings.libFileId!,
              fields: 'id,modifiedTime,version');
          if (settings.libFileId != libAtStart) throw _Abandoned();
          final beforeVersion = before['version']?.toString();
          if (_libVersion != null && beforeVersion == _libVersion &&
              before['modifiedTime'] == _libModified &&
              _pending.length == batch.length) {
            latest = LibraryData.fromJson(data.toJson());
          } else {
            latest = (await _downloadLatest(email)).$1;
            if (settings.libFileId != libAtStart) throw _Abandoned();
            for (final op in batch) {
              latest.apply(op);
            }
          }
          final after = await drive.getFile(email, settings.libFileId!,
              fields: 'id,modifiedTime,version');
          if (settings.libFileId != libAtStart) throw _Abandoned();
          if (beforeVersion != after['version']?.toString() ||
              before['modifiedTime'] != after['modifiedTime']) {
            if (attempt >= 2) throw LibraryException('Библиотеку одновременно правят другие, сохраню чуть позже');
            AppLog.info('Библиотека изменилась во время сохранения, повторяю (${attempt + 1})');
            continue;
          }
          final (String, String?) saved;
          try {
            saved = await drive.updateFileWithVersion(
                email, settings.libFileId!, await compute(_encodeLibrary, latest),
                expectVersion: beforeVersion);
          } on DriveException catch (e) {
            // Кто-то сохранил библиотеку, пока мы готовили свою копию: берём его версию и накладываем правки заново
            if (e.status != 409 || attempt >= 2) rethrow;
            await Future<void>.delayed(Duration(seconds: 2 + attempt * 4));
            continue;
          }
          modified = saved.$1;
          writtenVersion = saved.$2;
          // The user may have switched libraries while the PATCH was waiting.
          // Never drain the new library's pending operations into the old file.
          if (settings.libFileId != libAtStart) throw _Abandoned();
          break;
        }
        if (_pending.length < batch.length) throw _Abandoned();
        _pending.removeRange(0, batch.length);
        for (final op in _pending) {
          latest.apply(op);
        }
        data = latest;
        _libModified = modified;
        _libVersion = writtenVersion;
        _flushGen++;
        final now = DateTime.now();
        for (final op in batch) {
          if (op['op'] == 'setMeta' && op['re'] != true) _recentMeta.add((op, now));
        }
      });
      syncError = null;
      _failStreak = 0;
      for (final op in batch) {
        _opSaved(op['oid']);
      }
      final now = DateTime.now();
      for (final op in batch) {
        // Запись журнала никто не перепишет: страховка от чужой устаревшей копии не нужна
        if (!journaled && op['oid'] is String) _recentOps.add((op, now));
      }
      _pruneRecentOps();
      // Persist the reconciliation ledger BEFORE clearing pending_ops on disk.
      // If the app exits at this point, the same operation can be recovered.
      await _saveRecentOps();
      await store.writeJson('pending_ops.json', _pending);
      await _saveLocal();
      AppLog.info('Perf: library.flush ${elapsed.elapsedMilliseconds}ms, '
          'batch=${batch.length}, pending=${_pending.length}');
    } on _Abandoned {
      // библиотеку сменили: письмо в старый файл не нужно
    } catch (e) {
      syncError = 'Изменения пока не сохранены на Диске: $e';
      _scheduleFlush(const Duration(seconds: 15));
      // Третья неудача подряд: правки человека откатываем, чтобы не показывать то, чего у друзей нет
      if (++_failStreak >= 3) _rollbackUnsaved(e);
    } finally {
      _flushing = false;
      _changed();
      if (_pending.isNotEmpty && syncError == null) _scheduleFlush();
    }
  }

  /// Правка дошла до Диска: сохранение, к которому она относилась, заканчивается вместе с последней своей правкой
  void _opSaved(Object? oid) {
    final token = _opToken.remove(oid);
    _undo.remove(oid);
    if (token == null) return;
    final ops = _tokenOps[token];
    ops?.remove(oid);
    if (ops == null || ops.isEmpty) {
      _tokenOps.remove(token);
      _tokenLabel.remove(token);
      saves.end(token);
    }
  }

  /// Начинает сохранение с подписью (для значка и для сообщения об откате)
  int beginSave(String label) {
    final t = saves.begin(label);
    _tokenLabel[t] = label;
    return t;
  }

  /// Если к сохранению так и не привязали ни одной правки (менять было нечего), оно заканчивается сразу
  void finishIfIdle(int token) {
    if ((_tokenOps[token] ?? const <String>{}).isEmpty) {
      _tokenOps.remove(token);
      _tokenLabel.remove(token);
      saves.end(token);
    }
  }

  /// Диск не принимает правки: те, что сделал человек, отменяем и сообщаем, остальное (сканирование) копится дальше
  void _rollbackUnsaved(Object error) {
    final undone = <String>[];
    for (var i = _pending.length - 1; i >= 0; i--) {
      final op = _pending[i];
      final oid = op['oid'];
      final token = _opToken[oid];
      final undo = _undo[oid];
      if (token == null || undo == null) continue;
      _pending.removeAt(i);
      data.apply(undo);
      final label = _tokenLabel[token];
      if (label != null && !undone.contains(label)) undone.add(label);
      _opSaved(oid);
    }
    if (undone.isEmpty) return;
    _failStreak = 0;
    unawaited(store.writeJson('pending_ops.json', _pending));
    messages.add('Не удалось сохранить на Диск, изменения отменены: ${undone.join(', ')}. $error');
  }

  // ---------- картинки, которые ещё грузятся ----------

  /// Показывает [tempId] вместо обложки/аватарки/баннера: у [metaId] ('album:ключ', 'pl:id', 'u:почта', id трека) поля [field]
  void showTemporary(String metaId, String field, String tempId) {
    _shown['$metaId|$field'] = tempId;
    _changed();
  }

  void hideTemporary(String metaId, String field) {
    if (_shown.remove('$metaId|$field') != null) _changed();
  }

  // И6: локальную копию записываем не чаще раза в 5 секунд: при потоке правок (сканирование) это были лишние рывки
  DateTime _localAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _localTimer;

  Future<void> _saveLocal() async {
    final wait = const Duration(seconds: 5) - DateTime.now().difference(_localAt);
    if (wait > Duration.zero) {
      _localTimer ??= Timer(wait, () {
        _localTimer = null;
        unawaited(_saveLocalNow());
      });
      return;
    }
    await _saveLocalNow();
  }

  /// Кэш из скачанного файла как есть: перекодировать 4 МБ на основном потоке незачем
  Future<void> _saveLocalRaw(Uint8List raw) {
    _localTimer?.cancel();
    _localTimer = null;
    _localAt = DateTime.now();
    return store.writeJsonParts('library_cache.json', [
      '{"hub":${jsonEncode(settings.hubId)},"modified":${jsonEncode(_libModified)},'
          '"version":${jsonEncode(_libVersion)},"data":',
      raw,
      '}',
    ]);
  }

  Future<void> _saveLocalNow() {
    _localAt = DateTime.now();
    return store.writeJson('library_cache.json', {
      'hub': settings.hubId,
      'modified': _libModified,
      'version': _libVersion,
      'data': data.toJson(),
    });
  }

  // ---------- источники ----------

  /// Какой из подключённых аккаунтов видит эту папку.
  Future<String> accessFor(String folderId, {bool recheck = false}) async {
    final cached = settings.sourceAccess[folderId];
    if (!recheck && cached != null && accounts.byEmail(cached) != null) return cached;
    for (final a in accounts.accounts) {
      try {
        await drive.getFile(a.email, folderId, fields: 'id');
        settings.sourceAccess[folderId] = a.email;
        await saveSettings();
        return a.email;
      } on DriveException catch (e) {
        if (e.notFound || e.forbidden) continue;
        rethrow;
      }
    }
    settings.sourceAccess.remove(folderId);
    throw LibraryException('Нет доступа к папке. Подключите аккаунт, с которым ею поделились.');
  }

  Future<void> addSource(String input) async {
    final id = parseDriveId(input);
    if (id == null) throw LibraryException('Это не похоже на ссылку на папку Google Диска');
    if (data.sources.any((s) => s.id == id)) throw LibraryException('Эта папка уже в библиотеке');
    final email = await accessFor(id, recheck: true);
    final meta = await drive.getFile(email, id, fields: 'id,name,mimeType');
    if (meta['mimeType'] != 'application/vnd.google-apps.folder') {
      throw LibraryException('По ссылке файл, а нужна папка с музыкой');
    }
    commit({
      'op': 'addSource',
      'source': Source(
        id: id,
        name: (meta['name'] as String?) ?? 'Папка',
        addedBy: me ?? email,
        addedAt: DateTime.now().millisecondsSinceEpoch,
      ).toJson(),
    });
    final src = data.sources.firstWhere((s) => s.id == id);
    unawaited(_runScan([src]));
  }

  void removeSource(String id) => commit({'op': 'removeSource', 'id': id});

  Future<void> scanAll({bool quiet = false}) => _runScan(List.of(data.sources), quiet: quiet);

  /// Сколько треков можно убрать за одну проверку без вопросов: если папка вдруг «опустела»,
  /// это почти всегда потеря доступа, а не то, что все файлы удалили.
  static const _bulkRemoveLimit = 10;

  /// Источники, где проверка нашла подозрительно мало файлов: [id] → сколько треков не тронуто
  final Map<String, int> suspiciousSources = {};

  /// Подтверждённая очистка: убрать из библиотеки треки, которых больше нет в папке
  Future<void> rescanAndPrune(String id) async {
    final src = data.sources.firstWhere((s) => s.id == id);
    await _runScan([src], forcePrune: true);
  }

  Future<void> _runScan(List<Source> sources, {bool quiet = false, bool forcePrune = false}) async {
    if (scan.running || accounts.accounts.isEmpty) return;
    final elapsed = Stopwatch()..start();
    scan
      ..running = true
      ..done = 0
      ..total = 0
      ..text = 'Проверяю папки…';
    notifyListeners();
    var added = 0;
    try {
      for (final s in sources) {
        try {
          added += await _scanSource(s, forcePrune: forcePrune);
        } catch (e) {
          AppLog.warn('Сканирование «${s.name}»', e);
          messages.add('Не получилось обновить «${s.name}»: $e');
        }
      }
      settings.lastScan = DateTime.now().toIso8601String();
      await saveSettings();
      // Один и тот же файл в разных папках — объединяем сами, без потерь
      final merged = mergeExactCopies();
      unawaited(processDeletions());
      if (!quiet || added > 0) {
        messages.add(added > 0 ? 'Новых треков: $added' : 'Новых треков нет');
      }
      if (merged > 0) messages.add('Одинаковые файлы объединены, лишние копии удалены: $merged');
    } finally {
      AppLog.info('Perf: library.scan ${elapsed.elapsedMilliseconds}ms, '
          'sources=${sources.length}, scanned=${scan.done}/${scan.total}, '
          'new=$added');
      scan
        ..running = false
        ..text = '';
      notifyListeners();
    }
  }

  Future<int> _scanSource(Source s, {bool forcePrune = false}) async {
    var email = await accessFor(s.id);
    String cursorKey(String account) => 'changes.cursor:${s.id}:$account';
    String foldersKey(String account) => 'changes.folders:${s.id}:$account';
    String fullScanKey(String account) => 'changes.full:${s.id}:$account';
    final existing = {for (final t in data.tracks.values) if (t.source == s.id) t.id: t};

    // A first scan builds the subtree. Later scans ask Google Drive only for
    // changed file IDs; unrelated account activity must not walk every folder.
    // Force prune and the one-off legacy disc-number migration always scan.
    final cursor = settings.view[cursorKey(email)];
    final foldersJson = settings.view[foldersKey(email)];
    final lastFull = DateTime.tryParse(settings.view[fullScanKey(email)] ?? '');
    final stillFresh = lastFull != null &&
        DateTime.now().difference(lastFull) < const Duration(hours: 24);
    if (!forcePrune && stillFresh && cursor != null && foldersJson != null &&
        settings.viewOf('disc.scan:${s.id}', '') == '1') {
      try {
        final folderList = jsonDecode(foldersJson) as List;
        final folders = <String>{s.id, ...folderList.map((x) => '$x')};
        final changes = await drive.changesSince(email, cursor);
        if (!changes.affects(existing.keys.toSet(), folders)) {
          settings.view[cursorKey(email)] = changes.nextCursor;
          unawaited(saveSettings());
          return 0;
        }
      } catch (e) {
        // Access changes, invalid tokens or uncertain changes always fall
        // back to the full walk; skipping files is never the fallback.
        AppLog.info('Drive Changes: полная проверка «${s.name}»: $e');
      }
    }

    String? nextCursor;
    try {
      nextCursor = await drive.startPageToken(email);
    } catch (_) {} // unsupported change feed: keep full scanning
    final visitedFolders = <String>{s.id};
    List<_Found> found;
    Map<String, String> covers;
    try {
      (found, covers) = await _walk(email, s, folderIds: visitedFolders);
    } on DriveException catch (e) {
      if (!e.notFound && !e.forbidden) rethrow;
      email = await accessFor(s.id, recheck: true);
      visitedFolders.clear();
      visitedFolders.add(s.id);
      try {
        nextCursor = await drive.startPageToken(email);
      } catch (_) {
        nextCursor = null;
      }
      (found, covers) = await _walk(email, s, folderIds: visitedFolders);
    }

    // Номер диска появился в 0.2.250: один раз перечитываем теги у треков из альбомов, где номера повторяются
    // (там могло быть два диска), остальные не трогаем
    final discKey = 'disc.scan:${s.id}';
    final recheck = <String>{};
    if (settings.viewOf(discKey, '') != '1') {
      final counts = <String, int>{};
      for (final t in existing.values) {
        if (t.no != null) counts['${t.albumKey}#${t.no}'] = (counts['${t.albumKey}#${t.no}'] ?? 0) + 1;
      }
      for (final t in existing.values) {
        if (t.disc == null && t.no != null && (counts['${t.albumKey}#${t.no}'] ?? 0) > 1) recheck.add(t.id);
      }
    }
    final seen = <String>{};
    final toParse = <_Found>[];
    final upserts = <String, dynamic>{};
    final members = <String, String>{};
    for (final f in found) {
      if (data.deleted.containsKey(f.file.id)) continue; // удалён, файл ещё ждёт владельца
      seen.add(f.file.id);
      if (f.file.ownerEmail.isNotEmpty && f.file.ownerName.isNotEmpty && data.members[f.file.ownerEmail] == null) {
        members[f.file.ownerEmail] = f.file.ownerName;
      }
      final old = existing[f.file.id];
      final cover = covers[f.folder];
      if (old == null || old.modified != f.file.modifiedTime || recheck.contains(old.id)) {
        toParse.add(f);
      } else if (old.cover != cover || (old.md5.isEmpty && f.file.md5.isNotEmpty) || _uploaderStale(old, f.file)) {
        // обложка поменялась, у старой записи ещё нет md5 или кто загрузил — обновляем без чтения тегов
        final j = old.toJson();
        if (f.file.viaBroker) {
          j['by'] = f.file.uploaderEmail;
          j['ua'] = f.file.uploadedAt;
          if (f.file.uploadSource.isNotEmpty) j['us'] = f.file.uploadSource;
        }
        if (cover != null) {
          j['c'] = cover;
        } else {
          j.remove('c');
        }
        if (f.file.md5.isNotEmpty) j['md5'] = f.file.md5;
        upserts[old.id] = j;
      }
    }
    if (members.isNotEmpty) commit({'op': 'members', 'm': members});
    upserts.removeWhere((id, j) => !data.upsertChanges(id, j as Map)); // иначе одни и те же тысячи треков уходили бы каждые 10 минут
    if (upserts.isNotEmpty) commit({'op': 'upsertTracks', 'tracks': upserts});

    scan
      ..total = toParse.length
      ..done = 0
      ..text = toParse.isEmpty ? 'Проверяю «${s.name}»' : 'Читаю теги в «${s.name}»';
    notifyListeners();

    var batch = <String, dynamic>{};
    await _pool<_Found>(toParse, 4, (f) async {
      TrackTags tags;
      try {
        final len = f.file.size > 0 ? min(f.file.size, 131072) : 131072;
        final head = await drive.readRange(email, f.file.id, 0, len - 1);
        tags = parseTags(head, f.file.name);
      } catch (_) {
        tags = parseTags(Uint8List(0), f.file.name);
      }
      batch[f.file.id] = Track(
        id: f.file.id,
        source: s.id,
        title: tags.title,
        artist: tags.artist,
        album: tags.album,
        albumArtist: tags.albumArtist,
        no: tags.track,
        disc: tags.disc,
        year: tags.year,
        pic: tags.pic,
        cover: covers[f.folder],
        modified: f.file.modifiedTime,
        size: f.file.size,
        md5: f.file.md5,
        by: f.file.uploaderEmail,
        path: f.path,
        added: f.file.createdTime,
        uploadedAt: f.file.viaBroker ? f.file.uploadedAt : '',
        uploadSource: f.file.uploadSource,
      ).toJson();
      scan.done++;
      if (batch.length >= 100) {
        commit({'op': 'upsertTracks', 'tracks': batch});
        batch = <String, dynamic>{};
      } else if (scan.done % 10 == 0) {
        notifyListeners();
      }
    });
    if (batch.isNotEmpty) commit({'op': 'upsertTracks', 'tracks': batch});
    if (settings.viewOf(discKey, '') != '1') {
      settings.view[discKey] = '1';
      unawaited(saveSettings());
    }

    // Свои новые файлы, загруженные мимо приложения, тоже попадают в ленту
    final mine = toParse.where((f) => existing[f.file.id] == null && isMyAccount(f.file.uploaderEmail)).length;
    if (mine > 0) onEvent?.call({'k': 'upload', 'n': mine, 'folder': s.name});

    final removed = existing.keys.where((id) => !seen.contains(id)).toList();
    if (removed.isNotEmpty) {
      // Пустой ответ или «исчезла» большая часть папки — скорее всего пропал доступ, а не файлы:
      // у друзей треки не трогаем, пока человек сам не подтвердит очистку
      final looksLost = removed.length >= _bulkRemoveLimit && (seen.isEmpty || removed.length * 2 > existing.length);
      if (looksLost && !forcePrune) {
        suspiciousSources[s.id] = removed.length;
        AppLog.warn('«${s.name}»: не найдено ${removed.length} из ${existing.length} треков, из библиотеки не убираю');
        messages.add('«${s.name}»: не нашёл ${removed.length} треков. Из общей библиотеки они не убраны — '
            'проверьте доступ к папке или подтвердите очистку в настройках, в разделе «Папки с музыкой».');
      } else {
        suspiciousSources.remove(s.id);
        commit({'op': 'removeTracks', 'ids': removed});
      }
    } else {
      suspiciousSources.remove(s.id);
    }
    // Persist the cursor only after a successful walk and metadata scan.
    // Taking it before the walk ensures changes arriving during the walk are
    // picked up on the next run.
    if (nextCursor != null) {
      settings.view[cursorKey(email)] = nextCursor;
      settings.view[foldersKey(email)] = jsonEncode(visitedFolders.toList());
      settings.view[fullScanKey(email)] = DateTime.now().toIso8601String();
      unawaited(saveSettings());
    }
    // Сообщаем только о своих новых треках: чужие появляются в библиотеке и ленте без уведомления
    return mine;
  }

  Future<(List<_Found>, Map<String, String>)> _walk(String email, Source s, {Set<String>? folderIds}) async {
    final elapsed = Stopwatch()..start();
    var requests = 0;
    final found = <_Found>[];
    final covers = <String, String>{};
    final queue = <(String, String, int)>[(s.id, '', 0)];
    // Четыре папки одновременно вместо последовательных сетевых round-trip.
    // Результаты обрабатываем в порядке обхода, чтобы выбор cover.jpg был стабильным.
    while (queue.isNotEmpty) {
      final batch = queue.take(4).toList();
      queue.removeRange(0, batch.length);
      scan.text = 'Смотрю «${batch.first.$2.isEmpty ? s.name : batch.first.$2}»';
      notifyListeners();
      requests += batch.length;
      final childrenBatch = await Future.wait([
        for (final item in batch) drive.listChildren(email, item.$1),
      ]);
      for (var i = 0; i < batch.length; i++) {
        final (folder, path, depth) = batch[i];
        folderIds?.add(folder);
        for (final c in childrenBatch[i]) {
          if (c.isFolder) {
            if ((c.name == dataFolderName || c.name == coversFolderName || c.name == _journalFolderName) && folder == settings.hubId) continue;
            if (depth < 10) queue.add((c.id, path.isEmpty ? c.name : '$path/${c.name}', depth + 1));
          } else if (audioExt.hasMatch(c.name) || c.mimeType.startsWith('audio/')) {
            found.add(_Found(c, folder, path));
          } else if (coverName.hasMatch(c.name)) {
            covers[folder] ??= c.id;
          }
        }
      }
    }
    AppLog.info('Perf: library.walk ${elapsed.elapsedMilliseconds}ms, '
        'folders=$requests, audio=${found.length}, covers=${covers.length}');
    return (found, covers);
  }

  static Future<void> _pool<T>(List<T> items, int n, Future<void> Function(T) fn) async {
    var i = 0;
    Future<void> worker() async {
      while (i < items.length) {
        final item = items[i++];
        await fn(item);
      }
    }

    await Future.wait(List.generate(n, (_) => worker()));
  }

  // ---------- лайки и плейлисты ----------

  bool isLiked(String trackId) => me != null && (data.likes[trackId]?.contains(me) ?? false);

  void toggleLike(String trackId) {
    final m = me;
    if (m == null) return;
    final on = !isLiked(trackId);
    commit({'op': 'like', 'id': trackId, 'email': m, 'on': on, 'ts': DateTime.now().millisecondsSinceEpoch});
    if (on) onEvent?.call({'k': 'like', 'track': trackId});
  }

  /// Добавить в любимое сразу несколько треков (или убрать, если [on] false). Лента не засоряется.
  void setLikes(Iterable<String> trackIds, bool on) {
    final m = me;
    if (m == null) return;
    final ts = DateTime.now().millisecondsSinceEpoch;
    for (final id in trackIds) {
      if (isLiked(id) != on) commit({'op': 'like', 'id': id, 'email': m, 'on': on, 'ts': ts});
    }
  }

  String createPlaylist(String name, [List<String> items = const []]) {
    final id = 'pl${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${Random().nextInt(1 << 20).toRadixString(36)}';
    commit({
      'op': 'createPlaylist',
      'playlist': Playlist(
        id: id,
        name: name,
        by: me ?? '',
        createdAt: DateTime.now().millisecondsSinceEpoch,
        items: List.of(items),
      ).toJson(),
    });
    onEvent?.call({'k': 'playlist', 'id': id, 'name': name});
    _announceAdded(id, items);
    return id;
  }

  /// Сообщаем друзьям, что в плейлист добавлены их треки (они получат уведомление). Названием плейлиста делимся,
  /// только если он открытый: приватный остаётся приватным.
  void _announceAdded(String playlistId, List<String> items) {
    final m = me;
    final others = [
      for (final x in items)
        if (data.tracks[x] != null && data.tracks[x]!.by.isNotEmpty && data.tracks[x]!.by != m) x
    ];
    if (others.isEmpty) return;
    final p = playlist(playlistId);
    onEvent?.call({
      'k': 'addpl',
      'tracks': others.take(maxAddedTracksInEvent).toList(),
      if (p != null && isPlaylistPublic(playlistId)) 'name': p.name,
    });
  }

  /// Поделиться треком с друзьями внутри приложения
  void shareTrack(String trackId, List<String> to, {String note = ''}) {
    if (to.isEmpty) return;
    onEvent?.call({'k': 'share', 'to': to, 'track': trackId, if (note.trim().isNotEmpty) 'note': note.trim()});
  }

  /// Поделиться альбомом, исполнителем или плейлистом с друзьями внутри приложения.
  /// [title] кладём в событие: у друга может не быть такого плейлиста или альбома под рукой, а подпись нужна
  void shareThing(String kind, String key, String title, List<String> to, {String note = ''}) {
    if (to.isEmpty) return;
    onEvent?.call({
      'k': 'share',
      'to': to,
      'kind': kind,
      'key': key,
      'title': title,
      if (note.trim().isNotEmpty) 'note': note.trim(),
    });
  }

  void renamePlaylist(String id, String name) {
    final old = data.playlists.where((p) => p.id == id).firstOrNull?.name;
    commit({'op': 'renamePlaylist', 'id': id, 'name': name},
        label: 'Название плейлиста «$name»',
        undo: old == null ? null : {'op': 'renamePlaylist', 'id': id, 'name': old});
  }
  void deletePlaylist(String id) => commit({'op': 'deletePlaylist', 'id': id});
  void addToPlaylist(String id, List<String> items) {
    commit({'op': 'addToPlaylist', 'id': id, 'items': items, 'at': DateTime.now().millisecondsSinceEpoch});
    _announceAdded(id, items);
  }

  /// Когда трек добавлен в плейлист (мс). У старых записей даты нет, берём дату создания плейлиста
  int playlistAddedAt(Playlist p, String trackId) => int.tryParse(data.edits['pl:${p.id}']?['t:$trackId'] ?? '') ?? p.createdAt;
  /// Переставляет трек в плейлисте: [after] — трек, за которым он должен стоять (null — в начало)
  void movePlaylistItem(String id, String trackId, String? after) =>
      commit({'op': 'movePlaylistItem', 'id': id, 'track': trackId, 'after': after});

  void removeFromPlaylist(String id, String trackId) =>
      commit({'op': 'removeFromPlaylist', 'id': id, 'track': trackId});

  Playlist? playlist(String id) {
    for (final p in data.playlists) {
      if (p.id == id) return p;
    }
    return null;
  }

  // ---------- представления ----------

  int _version = 0;
  int get revision => _version;
  int _cachedVersion = -1;
  List<Track> _all = const [];
  List<Album> _albums = const [];
  List<Artist> _artists = const [];

  /// Install a verified projection from a non-Drive repository. This does not
  /// start scanners, timers or Google writes.
  void installExternalProjection(LibraryData verified) { data=verified; _changed(); }

  void _changed() {
    _version++;
    notifyListeners();
  }

  void _rebuild() {
    if (_cachedVersion == _version) return;
    _cachedVersion = _version;
    final all = _sorted(data.tracks.values.where((t) => !data.hidden.contains(t.id)));
    _all = all;
    final byAlbum = <String, List<Track>>{};
    for (final t in all) {
      byAlbum.putIfAbsent(t.albumKey, () => []).add(t);
    }
    final merged = mergeAlbumGroups(byAlbum);
    // Трек с соавторами («A, B», «A feat. B») попадает к каждому из них
    final byArtist = <String, List<Track>>{};
    final names = <String, String>{};
    for (final t in all) {
      for (final name in t.artists) {
        final key = name.toLowerCase();
        names.putIfAbsent(key, () => name);
        byArtist.putIfAbsent(key, () => []).add(t);
      }
    }
    _albums = [for (final keys in merged) _withOwnOrder(buildAlbum(keys, byAlbum))]
      ..sort((a, b) => a.artist.toLowerCase().compareTo(b.artist.toLowerCase()) != 0
          ? a.artist.toLowerCase().compareTo(b.artist.toLowerCase())
          : a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    _albumByKey = {
      for (final a in _albums)
        for (final k in a.keys) k: a,
    };
    for (final a in _albums) {
      _albumByKey[a.key] = a;
    }
    _artists = [
      for (final e in byArtist.entries)
        Artist(e.key, names[e.key]!, e.value, albums: {for (final t in e.value) _albumByKey[t.albumKey]?.key ?? t.albumKey}.length)
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _artistByKey = {for (final a in _artists) a.key: a};
  }

  Map<String, Album> _albumByKey = const {};

  /// Свой порядок треков альбома (перетаскиванием): список id в edits['ao:<ключ>']['o']. Новые треки встают в конец
  Album _withOwnOrder(Album a) {
    final raw = data.edits['ao:${a.key}']?['o'];
    if (raw == null || raw.isEmpty) return a;
    final order = {for (final (i, id) in raw.split(',').indexed) id: i};
    final base = {for (final (i, t) in a.tracks.indexed) t.id: i};
    a.tracks.sort((x, y) {
      final ox = order[x.id] ?? (1 << 20) + base[x.id]!;
      final oy = order[y.id] ?? (1 << 20) + base[y.id]!;
      return ox.compareTo(oy);
    });
    return a;
  }

  bool hasAlbumOrder(String albumKey) {
    final a = album(albumKey);
    return a != null && (data.edits['ao:${a.key}']?['o'] ?? '').isNotEmpty;
  }

  /// Перетащили трек альбома: он теперь стоит после [afterId] (null — в самом начале). Порядок общий для всех друзей
  void moveAlbumTrack(String albumKey, String trackId, String? afterId) {
    final a = album(albumKey);
    if (a == null) return;
    final ids = [for (final t in a.tracks) t.id]..remove(trackId);
    final at = afterId == null ? 0 : ids.indexOf(afterId) + 1;
    ids.insert(at < 0 ? ids.length : at, trackId);
    setMeta({'ao:${a.key}': {'o': ids.join(',')}});
  }

  /// Вернуть порядок по номерам
  void resetAlbumOrder(String albumKey) {
    final a = album(albumKey);
    if (a == null) return;
    setMeta({'ao:${a.key}': {'o': ''}});
  }

  /// Порядок «Все песни»: исполнитель альбома, альбом, диск, номер, название. Строки в нижнем регистре
  /// считаются один раз на трек, а не в каждом сравнении (на 7000 треков это ~100 тысяч сравнений)
  static List<Track> _sorted(Iterable<Track> tracks) {
    final keyed = [
      for (final t in tracks)
        (
          t: t,
          artist: (t.albumArtist.isNotEmpty ? t.albumArtist : t.artist).toLowerCase(),
          album: t.displayAlbum.toLowerCase(),
          disc: discOf(t),
          no: t.no ?? 9999,
          title: t.title.toLowerCase(),
        ),
    ];
    keyed.sort((a, b) {
      var r = a.artist.compareTo(b.artist);
      if (r != 0) return r;
      r = a.album.compareTo(b.album);
      if (r != 0) return r;
      r = a.disc.compareTo(b.disc);
      if (r != 0) return r;
      r = a.no.compareTo(b.no);
      if (r != 0) return r;
      r = a.title.compareTo(b.title);
      return r != 0 ? r : a.t.id.compareTo(b.t.id);
    });
    return [for (final k in keyed) k.t];
  }

  List<Track> get allTracks {
    _rebuild();
    return _all;
  }

  List<Album> get albums {
    _rebuild();
    return _albums;
  }

  /// Альбом по ключу: и по новому (склеенному), и по старому «исполнитель + название»
  Album? album(String key) {
    _rebuild();
    return _albumByKey[key];
  }

  Album? albumOf(Track t) => album(t.albumKey);

  List<Track> get liked => allTracks.where((t) => isLiked(t.id)).toList();

  /// Когда трек понравился мне: момент лайка, а у старых лайков без даты — дата появления файла на Диске
  int likedAtOf(Track t) {
    final m = me;
    final at = m == null ? null : data.likeTimes['${t.id}|$m'];
    if (at != null) return at;
    final s = t.added.isNotEmpty ? t.added : t.modified;
    return DateTime.tryParse(s)?.millisecondsSinceEpoch ?? 0;
  }

  /// Исполнители по алфавиту
  List<Artist> get artists {
    _rebuild();
    return _artists;
  }

  Map<String, Artist> _artistByKey = const {};

  Artist? artist(String key) {
    _rebuild();
    return _artistByKey[key.toLowerCase()];
  }

  /// Последние добавленные на Диск треки, новые сверху
  /// Считается один раз на версию библиотеки: раньше главная сортировала 7 тысяч треков
  /// при каждой перерисовке
  List<Track> get recent => recentAll.take(300).toList(growable: false);

  /// Full cached chronological index, used for album-level shelves on Android.
  List<Track> get recentAll {
    _rebuild();
    if (_recentVersion == _version && _recent != null) return _recent!;
    _recentVersion = _version;
    return _recent = List.unmodifiable(_computeRecent());
  }

  List<Track>? _recent;
  int _recentVersion = -1;

  List<Track> _computeRecent() {
    final list = List.of(allTracks);
    String when(Track t) => t.added.isNotEmpty ? t.added : t.modified;
    list.sort((a, b) {
      final r = when(b).compareTo(when(a));
      return r != 0 ? r : a.id.compareTo(b.id);
    });
    return list; // The mobile album shelf deduplicates across the full chronological index.
  }

  /// Ключ «одна и та же песня»: первый исполнитель и название без мусора вроде
  /// «(Official Video)», «(feat. …)», «Remastered». Ремиксы и live остаются разными
  static String dupKey(String artist, String title) {
    final first = splitArtists(artist).firstOrNull ?? '';
    final k = '${_norm(first)}|${_norm(title)}';
    return k == '|' ? '' : k;
  }

  /// Отличаем одинаковые названия на разных альбомах: это могут быть разные записи.
  static String recordingKey(Track track) {
    final name = dupKey(track.artist, track.title);
    return name.isEmpty ? '' : '$name|${_albumName(track.album)}';
  }

  static String _albumName(String album) =>
      album.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');

  /// Совпадения по названию недостаточно: альбом должен совпасть, если указан.
  /// Длительность дополнительно защищает от разных аранжировок одного альбома.
  static bool matchesRecording(Track candidate, {String album = '', double? duration}) {
    final requestedAlbum = _albumName(album);
    if (requestedAlbum.isNotEmpty && _albumName(candidate.album) != requestedAlbum) return false;
    if (duration != null && duration > 0) {
      final existingMs = candidate.durationMs;
      if (existingMs == null || existingMs <= 0) {
        // Без альбома и без длительности нельзя уверенно считать записи одинаковыми.
        if (requestedAlbum.isEmpty) return false;
      } else if ((existingMs - duration * 1000).abs() > 2500) {
        return false;
      }
    }
    return true;
  }

  /// Группы копий в пределах одного альбома, не объединяя разные саундтреки.
  List<List<Track>> get duplicates {
    final groups = <String, List<Track>>{};
    for (final t in allTracks) {
      final k = recordingKey(t);
      if (k.isEmpty) continue;
      groups.putIfAbsent(k, () => []).add(t);
    }
    return groups.values.where((g) => g.length > 1).toList()
      ..sort((a, b) => a.first.title.toLowerCase().compareTo(b.first.title.toLowerCase()));
  }

  /// Такая песня уже есть в библиотеке (видимая копия) — чтобы не качать и не загружать её снова
  /// Ищет не только точное совпадение: в названии может стоять исполнитель («Korn - Freak On a Leash»),
  /// исполнитель может быть записан иначе («KoЯn», «The Weeknd» и «Weeknd», «A feat. B»)
  Track? existing(String artist, String title, {String album = '', double? duration}) {
    final k = dupKey(artist, title);
    if (k.isEmpty) return null;
    if (_dupVersion != _version) {
      _dupVersion = _version;
      _dupIndex = {};
      _titleIndex = {};
      for (final t in allTracks) {
        final tk = dupKey(t.artist, t.title);
        if (tk.isNotEmpty) _dupIndex.putIfAbsent(tk, () => []).add(t);
        final tt = titleKey(t.artist, t.title);
        if (tt.isNotEmpty) _titleIndex.putIfAbsent(tt, () => []).add(t);
      }
    }
    // Не останавливаемся на первом совпавшем названии: оно может быть из другого альбома.
    for (final candidate in _dupIndex[k] ?? const <Track>[]) {
      if (matchesRecording(candidate, album: album, duration: duration)) return candidate;
    }
    for (final candidate in _titleIndex[titleKey(artist, title)] ?? const <Track>[]) {
      if (artistsMatch(artist, candidate.artist) &&
          matchesRecording(candidate, album: album, duration: duration)) return candidate;
    }
    return null;
  }

  /// Название без мусора и без исполнителя в начале («Korn - Blind» → «blind»)
  static String titleKey(String artist, String title) {
    var t = _norm(title);
    for (final a in [...splitArtists(artist), artist]) {
      final n = _norm(a);
      if (n.isNotEmpty && t.startsWith('$n ') && t.length > n.length + 1) {
        t = t.substring(n.length + 1).trim();
        break;
      }
    }
    // «… - Remastered 2011», «… 2011 Remaster» без скобок
    t = t.replaceAll(RegExp(r'\s+(\d{4}\s+)?remaster(ed)?(\s+\d{4})?(\s+version)?$'), '').trim();
    return t;
  }

  /// Один и тот же исполнитель, записанный по-разному: совпадает хоть один из соавторов,
  /// без «the», пробелов и знаков; короткие имена — только точно
  static bool artistsMatch(String a, String b) {
    Set<String> keys(String s) => {
          for (final x in [...splitArtists(s), s])
            if (_norm(x).replaceAll(RegExp(r'^the '), '').replaceAll(' ', '') case final k when k.isNotEmpty) k,
        };
    final ka = keys(a), kb = keys(b);
    for (final x in ka) {
      for (final y in kb) {
        if (x == y) return true;
        if (x.length >= 4 && y.length >= 4 && (x.startsWith(y) || y.startsWith(x))) return true;
      }
    }
    return false;
  }

  Map<String, List<Track>> _titleIndex = {};
  Map<String, List<Track>> _dupIndex = {};
  int _dupVersion = -1;

  /// Какую копию оставить: самый большой файл (обычно лучшее качество), при равенстве — более раннюю
  static Track bestOf(List<Track> copies) {
    final list = List.of(copies)
      ..sort((a, b) {
        final r = b.size.compareTo(a.size);
        if (r != 0) return r;
        final ra = a.added.isNotEmpty ? a.added : a.modified;
        final rb = b.added.isNotEmpty ? b.added : b.modified;
        final r2 = ra.compareTo(rb);
        return r2 != 0 ? r2 : a.id.compareTo(b.id);
      });
    return list.first;
  }

  /// Объединяет копии в [keep]: лайки и места в плейлистах переходят на неё, остальные скрываются
  void mergeTracks(String keep, Iterable<String> drop) {
    final ids = [for (final d in drop) if (d != keep) d];
    if (ids.isEmpty) return;
    commit({'op': 'mergeTracks', 'keep': keep, 'drop': ids});
  }

  /// Вернуть объединённую копию отдельным треком
  void unmergeTrack(String id) => commit({'op': 'unmergeTrack', 'id': id});

  // ---------- удаление с Диска ----------

  /// Снимок трека для окна «Друзья предлагают удалить»: после удаления трек из библиотеки пропадает,
  /// а обложку, название и длительность загрузивший всё равно должен увидеть
  static Map<String, dynamic> snapshotOf(Track t) => {
        ...t.toJson(),
        if (t.durationMs != null) 'd': t.durationMs,
        if (t.customCover != null) 'cv': t.customCover,
      };

  static Track trackFromSnapshot(String id, Map j) => Track.fromJson(id, j)
    ..durationMs = (j['d'] as num?)?.toInt()
    ..customCover = j['cv'] as String?;

  /// Удаляет треки: из библиотеки у всех сразу, а файлы — в корзину Диска (30 дней можно вернуть).
  /// Файл удаляет тот, кто его загрузил (или владелец библиотеки). Если удаляет не загрузивший,
  /// ему придёт предложение с причиной [reason] (dup, bad, tags, other) и комментарием [note];
  /// для дубликатов [keep] — копия, которая остаётся.
  void deleteTracks(Iterable<Track> list, {String reason = 'other', String note = '', Track? keep}) {
    // Загрузивший неизвестен (старые записи без «by»): файл числим за владельцем библиотеки, иначе его не удалил бы никто
    // и он навсегда остался бы на Диске
    final ids = {for (final t in list) t.id: _uploaderOf(t.by)};
    if (ids.isEmpty) return;
    final names = {for (final t in list) t.id: '${t.displayArtist} — ${t.title}'};
    final info = {
      for (final t in list)
        t.id: {
          'k': reason,
          if (note.trim().isNotEmpty) 'note': note.trim(),
          't': snapshotOf(t),
          if (keep != null && keep.id != t.id) 'keep': {'id': keep.id, 't': snapshotOf(keep)},
        }
    };
    commit({'op': 'deleteTracks', 'ids': ids, 'names': names, 'info': info, if (me != null) 'by': me});
    AppLog.info('Удаление с Диска: ${ids.length} (причина: $reason)');
    unawaited(processDeletions());
  }

  String _uploaderOf(String by) => by.isNotEmpty ? by : (settings.hubEmail ?? '').toLowerCase();

  /// Объединить копии в [keep] (лайки, плейлисты, прослушивания переходят на неё) и удалить остальные
  void mergeAndDelete(Track keep, Iterable<Track> copies) {
    final drop = [for (final t in copies) if (t.id != keep.id) t];
    if (drop.isEmpty) return;
    mergeTracks(keep.id, drop.map((t) => t.id));
    deleteTracks(drop, reason: 'dup', keep: keep);
  }

  /// Копии, объединённые раньше и только скрытые, — удалить с Диска
  int deleteMergedCopies() {
    final list = [
      for (final id in data.merged.keys)
        if (data.hidden.contains(id) && data.tracks[id] != null) data.tracks[id]!
    ];
    for (final t in list) {
      deleteTracks([t], reason: 'dup', keep: data.tracks[data.resolve(t.id)]);
    }
    return list.length;
  }

  /// Чьи файлы удалены, но ещё лежат на Диске и я их владелец — удаляем
  bool _purging = false;

  /// Мои файлы, которые удалил друг: сами не удаляем, спрашиваем (А3). id → кто предложил
  Map<String, String> get foreignDeletions {
    return {
      for (final e in data.deleted.entries)
        if (isMyAccount(_uploaderOf(e.value)) &&
            (data.deletedBy[e.key] ?? '').isNotEmpty &&
            !isMyAccount(data.deletedBy[e.key]!))
          e.key: data.deletedBy[e.key]!
    };
  }

  /// «Удалить» — файл уходит в корзину Диска
  Future<void> approveForeignDeletions(Iterable<String> ids) async {
    commit({'op': 'approveDeletion', 'ids': ids.toList()});
    await processDeletions();
  }

  /// «Оставить» — снимаем отметку, ближайший скан вернёт трек в библиотеку
  Future<void> keepForeignDeletions(Iterable<String> ids) async {
    commit({'op': 'purged', 'ids': ids.toList()});
    AppLog.info('Оставлены файлы, которые предлагали удалить: ${ids.length}');
    unawaited(scanAll(quiet: true));
  }

  /// Отправляет файл в корзину Диска. Свой (старый, загруженный до брокера) файл можно удалить напрямую.
  /// Файл, который принадлежит владельцу библиотеки, удаляет брокер: он проверяет, что просит владелец
  /// или тот, кто загрузил файл.
  Future<void> _trashFile(String email, String id) async {
    var direct = false;
    try {
      final c = await drive.getFile(email, id, fields: 'trashed,capabilities(canTrash)');
      if (c['trashed'] == true) return;
      direct = (c['capabilities'] as Map?)?['canTrash'] == true;
    } on DriveException catch (e) {
      if (e.notFound) return; // уже удалён
    }
    if (direct) {
      try {
        await drive.trash(email, id);
        return;
      } on DriveException catch (e) {
        if (e.notFound) return;
        if (e.status != 403) rethrow;
      }
    }
    if (drive is VpsDriveApi) {
      // На сервере права на удаление проверяет он сам: загрузивший файл или администратор библиотеки
      throw const BrokerException('forbidden', 'Удалить этот файл может только тот, кто его загрузил, или администратор');
    }
    final cfg = await brokerConfig();
    await broker.delete(cfg.url, email, id);
  }

  Future<int> processDeletions() async {
    if (_purging || data.deleted.isEmpty) return 0;
    _purging = true;
    final done = <String>[];
    try {
      final hubOwner = (settings.hubEmail ?? '').toLowerCase();
      for (final e in Map.of(data.deleted).entries) {
        final uploader = _uploaderOf(e.value).toLowerCase();
        final by = (data.deletedBy[e.key] ?? '').toLowerCase();
        final upAcc = accounts.accounts.where((a) => a.email.toLowerCase() == uploader).firstOrNull;
        final ownerAcc = hubOwner.isEmpty ? null : accounts.accounts.where((a) => a.email.toLowerCase() == hubOwner).firstOrNull;
        final Account acc;
        if (upAcc != null) {
          // Удаление записал не я и не загрузивший (я им стал) — ждёт моего подтверждения
          if (by != uploader && !isMyAccount(by)) continue;
          acc = upAcc;
        } else if (ownerAcc != null && by == hubOwner) {
          // Владелец библиотеки удаляет чужой файл: ему можно без подтверждения (если Диск и брокер разрешат)
          acc = ownerAcc;
        } else {
          continue; // не мой файл — удалит тот, кто его загрузил
        }
        try {
          await _trashFile(acc.email, e.key); // в корзину Диска, не навсегда
          done.add(e.key);
        } on BrokerException catch (err) {
          // Например, чужой старый файл: брокер его не удалит. Отметка остаётся, пока файл не удалит тот, кто им владеет
          AppLog.warn('Не получилось удалить файл ${e.key} с Диска (${err.code}): ${err.message}');
        } on DriveException catch (err) {
          if (err.notFound) {
            done.add(e.key); // уже удалён
          } else {
            AppLog.warn('Не получилось удалить файл ${e.key} с Диска', err);
          }
        } catch (err) {
          AppLog.warn('Не получилось удалить файл ${e.key} с Диска', err);
        }
      }
    } finally {
      _purging = false;
    }
    if (done.isNotEmpty) {
      commit({'op': 'purged', 'ids': done});
      AppLog.info('Удалено с Диска файлов: ${done.length}');
    }
    return done.length;
  }

  /// Точные копии (та же песня и одинаковая md5-сумма файла) объединяем сами.
  /// Выбор однозначный, поэтому у всех друзей остаётся одна и та же копия.
  /// Записи без md5 (старые, ещё не пересканированные) не трогаем.
  int mergeExactCopies() {
    var n = 0;
    for (final g in duplicates) {
      final byHash = <String, List<Track>>{};
      for (final t in g) {
        if (t.md5.isNotEmpty) byHash.putIfAbsent(t.md5, () => []).add(t);
      }
      for (final same in byHash.values.where((l) => l.length > 1)) {
        final keep = bestOf(same);
        mergeAndDelete(keep, same);
        n += same.length - 1;
      }
    }
    if (n > 0) AppLog.info('Дубликаты: объединено точных копий $n');
    return n;
  }

  static String _norm(String s) => _latinize(s
      .toLowerCase())
      .replaceAll(RegExp(r'[\(\[][^\)\]]*(official|video|audio|lyrics|клип|remaster|hq|hd|feat|ft\.|prod\.|при уч)[^\)\]]*[\)\]]'), '')
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  static const _lookalike = {
    'а': 'a', 'в': 'b', 'е': 'e', 'к': 'k', 'м': 'm', 'н': 'h', 'о': 'o', 'р': 'p', 'с': 'c', 'т': 't', 'у': 'y', 'х': 'x', 'я': 'r', 'и': 'n',
  };

  /// Латинское слово с кириллической буквой-двойником («koяn») → латиница («korn»)
  static String _latinize(String s) => s.replaceAllMapped(RegExp(r'[\p{L}]+', unicode: true), (m) {
        final w = m[0]!;
        if (!w.contains(RegExp(r'[a-z]')) || !w.contains(RegExp(r'[а-яё]'))) return w;
        return w.split('').map((c) => _lookalike[c] ?? c).join();
      });

  // ---------- правка, скрытие, удаление ----------

  /// [cover]: id картинки в папке covers, пустая строка — убрать свою обложку, null — не трогать
  Iterable<String> get emptyReleases sync* {
    _rebuild();
    for(final id in data.edits.keys.where((id)=>id.startsWith('release:'))){
      final k=id.substring(8);
      if(!_albumByKey.containsKey(k)&&_metaValue(id,'title')!=null) yield k;
    }
  }
  String releaseName(String k)=>album(k)?.title??_metaValue('release:$k','title')??'';
  Track? releaseArtwork(String k)=>data.tracks[_metaValue('release:$k','artTrack')];
  String releaseArtist(String k)=>album(k)?.artist??_metaValue('release:$k','artist')??'';

  void assignRelease(String key,Iterable<String> ids,{bool merge=false,Map<String,String> extra=const {}}){
    final title=releaseName(key);
    if(title.isEmpty)return;
    final artist=releaseArtist(key);
    final selected=ids.toSet();
    final changes=<String,Map<String,String>>{};
    final sources=<Album>{};
    for(final id in selected){
      final t=data.tracks[id];
      if(t==null) continue;
      final source=albumOf(t);
      if(source!=null && source.key!=key)sources.add(source);
      changes[id]={...extra,'release':key,'al':title,'aa':artist};
    }
    for(final a in sources){
      changes['release:${a.key}']={'title':merge?'':a.title,'artist':a.artist,'artTrack':a.coverTrack.id};
      for(final t in a.tracks.where((t)=>!selected.contains(t.id))){
        changes[t.id]={'release':a.key};
      }
    }
    for(final t in album(key)?.tracks??const <Track>[]){
      changes.putIfAbsent(t.id,()=>{'release':key});
    }
    setMeta(changes,label:'Альбом «$title»');
  }

  void editTrack(String id, {required String title, required String artist, required String album, String? cover}) {
    final t = data.tracks[id];
    final changed = t == null || t.title != title || t.artist != artist || t.album != album;
    editTracks([id], {'t': title, 'a': artist, 'al': album, if (cover != null) 'cv': cover},
        label: changed ? 'Метаданные «$title»' : null);
  }

  /// Массовая правка: только переданные поля — название 't', исполнитель 'a', альбом 'al', обложка 'cv'.
  /// Если альбом со своей обложкой переезжает целиком, обложка переезжает вместе с ним.
  void editTracks(Iterable<String> ids, Map<String, String> fields, {String? label, int? token}) {
    if (fields.isEmpty) return;
    final list = ids.toList();
    final meta = <String, Map<String, String>>{for (final id in list) id: fields};
    if (fields.containsKey('a') || fields.containsKey('al') || fields.containsKey('aa')) {
      if(fields.containsKey('al')&&!fields.containsKey('release')){
        for(final id in list){
          final t=data.tracks[id];
          if(t==null||t.album==fields['al'])continue;
          final a=albumOf(t);
          if(a!=null)meta['release:${a.key}']={'title':a.title,'artist':a.artist};
          meta[id]={...fields,'release':'','aa':fields['aa']??''};
        }
      }
      final picked = list.toSet();
      final byAlbum = <String, List<Track>>{};
      for (final id in list) {
        final t = data.tracks[id];
        if (t != null) byAlbum.putIfAbsent(t.albumKey, () => []).add(t);
      }
      // When all tracks of a release receive the same artist, keep its
      // album-artist metadata consistent as well; partial edits preserve it.
      if (fields.containsKey('a') && !fields.containsKey('aa')) {
        final handled = <String>{};
        for (final id in list) {
          final t = data.tracks[id];
          final a = t == null ? null : albumOf(t);
          if (a == null || !handled.add(a.key) || !a.tracks.every((t) => picked.contains(t.id))) continue;
          for (final t in a.tracks) {
            meta[t.id] = {...meta[t.id]!, 'aa': fields['a']!};
          }
        }
      }
      byAlbum.forEach((oldKey, tracks) {
        final cover = albumCover(oldKey);
        if (cover == null) return;
        if (!data.tracks.values.where((t) => t.albumKey == oldKey).every((t) => picked.contains(t.id))) return;
        final newKeys = {
          for (final t in tracks) t.albumKeyWith(newArtist: fields['a'], newAlbum: fields['al'], newAlbumArtist: meta[t.id]?['aa'])
        };
        if (newKeys.length != 1 || newKeys.first == oldKey || albumCover(newKeys.first) != null) return;
        meta['album:${newKeys.first}'] = {'cv': cover};
      });
    }
    setMeta(meta, label: label, token: token);
  }

  /// Правка альбома целиком (окно «Альбом»): название, год и исполнитель альбома — у всех его треков,
  /// обложка — альбому. null — поле не меняется; cover == '' — вернуть обложку из файлов.
  /// Исполнители отдельных треков не трогаются, иначе пропадут соавторы.
  void editAlbum(Album a, {String? title, String? year, String? albumArtist, String? cover}) {
    final ids = [for (final t in a.tracks) t.id];
    if (ids.isEmpty) return;
    final keep = albumCover(a.key);
    final fields = <String, String>{
      if (title != null) 'al': title,
      if (year != null) 'y': year,
      if (albumArtist != null) 'aa': albumArtist,
    };
    if (fields.isNotEmpty) {
      fields['release']=a.key;
      editTracks(ids, fields, label: 'Метаданные альбома «${title ?? a.title}»');
    }
    final now = data.tracks[ids.first];
    if (now == null) return;
    final target = cover ?? keep;
    if (target != null && (cover != null || fields.isNotEmpty)) setAlbumCover(now.albumKey, target);
  }

  // ---------- данные, которые хранятся в общих правках (edits) ----------
  // Старые версии приложения про них не знают, но сохраняют: в edits при записи файла ничего не теряется.
  // Ключи: id трека, 'album:<ключ альбома>', 'pl:<id плейлиста>', 'u:<почта>' (личные настройки).

  void setMeta(Map<String, Map<String, String>> meta, {String? label, int? token}) {
    if (meta.isEmpty) return;
    Map<String, dynamic>? undo;
    if (label != null || token != null) {
      // Прежние значения запоминаем сейчас: если Диск правку не примет, вернём их
      undo = {
        'op': 'setMeta',
        'meta': {
          for (final e in meta.entries) e.key: {for (final f in e.value.keys) f: data.edits[e.key]?[f] ?? ''},
        },
      };
    }
    commit({'op': 'setMeta', 'meta': meta}, label: label, token: token, undo: undo);
  }

  String? _metaValue(String id, String key) {
    final shown = _shown['$id|$key'];
    if (shown != null) return shown;
    final v = data.edits[id]?[key];
    return (v == null || v.isEmpty) ? null : v;
  }

  /// Explicit per-track artwork must win over album-wide artwork; the
  /// latter remains the fallback for tracks without an individual override.
  String? customCoverOf(Track t) => _shown['${t.id}|cv'] ?? t.customCover ?? albumCover(t.albumKey);
  // ---------- профиль: ник, аватарка, баннер (хранятся в edits['u:<почта>']) ----------

  String? profileNick(String email) => _metaValue('u:$email', 'nick');
  String? profileAvatar(String email) => _metaValue('u:$email', 'av');
  String? profileBanner(String email) => _metaValue('u:$email', 'bn');

  static const defaultBannerBlur = 6.0;
  static const maxBannerBlur = 24.0;

  /// Размытие баннера (сигма): 0 — резкий, по умолчанию 6
  double profileBannerBlur(String email) {
    final v = double.tryParse(_metaValue('u:$email', 'bb') ?? '');
    return (v ?? defaultBannerBlur).clamp(0.0, maxBannerBlur).toDouble();
  }

  /// Меняет только свой профиль. Значение '' возвращает прежнее (имя из Google, цветной кружок, обычную шапку)
  void setProfile({String? nick, String? avatar, String? banner, double? bannerBlur, int? token, String? label}) {
    final m = me;
    if (m == null) return;
    final f = <String, String>{
      if (nick != null) 'nick': nick,
      if (avatar != null) 'av': avatar,
      if (banner != null) 'bn': banner,
      if (bannerBlur != null) 'bb': bannerBlur.clamp(0.0, maxBannerBlur).toStringAsFixed(1),
    };
    setMeta({'u:$m': f}, token: token, label: label);
  }

  /// Все, кого мы знаем в компании: участники библиотеки, те, кто грузил треки, собирал плейлисты или лайкал
  Set<String> get people => {
        ...data.members.keys,
        for (final t in data.tracks.values) t.by,
        for (final p in data.playlists) p.by,
        for (final who in data.likes.values) ...who,
        if (me != null) me!,
      }..removeWhere((e) => e.isEmpty);

  // ---------- открытые и приватные плейлисты (edits['pl:<id>']['pub']) ----------
  // Новый плейлист приватный: его видит только автор. Старые версии приложения флаг не знают и показывают всё.

  bool isPlaylistPublic(String id) => _metaValue('pl:$id', 'pub') == '1';

  bool canSeePlaylist(Playlist p) => p.by.isEmpty || p.by == me || isPlaylistPublic(p.id);

  /// Плейлисты, которые видит этот человек: свои и открытые
  List<Playlist> get visiblePlaylists => [for (final p in data.playlists) if (canSeePlaylist(p)) p];

  void setPlaylistPublic(String id, bool on) => setMeta({'pl:$id': {'pub': on ? '1' : ''}});

  /// Своя обложка альбома. У склеенного альбома — первая найденная среди его частей, главная часть важнее
  String? albumCover(String albumKey) {
    final a = album(albumKey);
    if (a == null) return _metaValue('album:$albumKey', 'cv');
    for (final k in [a.key, ...a.keys]) {
      final v = _metaValue('album:$k', 'cv');
      if (v != null) return v;
    }
    return null;
  }
  String? playlistCover(String id) => _metaValue('pl:$id', 'cv');

  String? playlistDescription(String id) => _metaValue('pl:$id', 'description');

  void setPlaylistDescription(String id, String description) {
    if (playlist(id) == null) return;
    final value = description.trim();
    if (value == (playlistDescription(id) ?? '')) return;
    if(value.characters.length>150){ messages.add('Максимум 150 символов'); return; }
    setMeta({'pl:$id': {'description': value}}, label: 'Описание плейлиста');
  }

  /// [cover]: id картинки, пустая строка — вернуть обложку из файлов
  void setAlbumCover(String albumKey, String cover, {int? token}) {
    final a = album(albumKey);
    if (a == null) {
      setMeta({'album:$albumKey': {'cv': cover}}, token: token);
      return;
    }
    // Своя обложка ставится главной части, а со всех остальных снимается: иначе у склеенного альбома их две
    setMeta({
      for (final k in a.keys) 'album:$k': {'cv': ''},
      'album:${a.key}': {'cv': cover},
    }, token: token);
  }

  /// Метаданные ключей, у которых во время загрузки показывается временная обложка альбома: главный ключ и склеенные части
  List<String> albumCoverMetaIds(Album a) => ['album:${a.key}', for (final k in a.keys) 'album:$k'];

  void setPlaylistCover(String id, String cover, {int? token}) => setMeta({'pl:$id': {'cv': cover}}, token: token);

  /// Любимые исполнители: у каждого свой список
  bool isFavArtist(String artistKey) => me != null && _metaValue('u:$me', 'fa:${artistKey.toLowerCase()}') != null;

  void toggleFavArtist(String artistKey) {
    final m = me;
    if (m == null) return;
    setMeta({'u:$m': {'fa:${artistKey.toLowerCase()}': isFavArtist(artistKey) ? '' : '1'}});
  }

  /// Любимые плейлисты (чужие — свои и так всегда в боковой панели) и альбомы. Хранятся, как и исполнители,
  /// в общей записи человека: одинаковы на всех его компьютерах и видны друзьям в профиле
  bool isFavPlaylist(String id) => me != null && _metaValue('u:$me', 'fp:$id') != null;

  void toggleFavPlaylist(String id) {
    final m = me;
    if (m == null) return;
    setMeta({'u:$m': {'fp:$id': isFavPlaylist(id) ? '' : '1'}});
  }

  /// У склеенного альбома отметка могла стоять на любой его части
  bool isFavAlbum(Album a) => me != null && [a.key, ...a.keys].any((k) => _metaValue('u:$me', 'fl:${k.toLowerCase()}') != null);

  void toggleFavAlbum(Album a) {
    final m = me;
    if (m == null) return;
    if (isFavAlbum(a)) {
      setMeta({'u:$m': {for (final k in {a.key, ...a.keys}) 'fl:${k.toLowerCase()}': ''}});
    } else {
      setMeta({'u:$m': {'fl:${a.key.toLowerCase()}': '1'}});
    }
  }

  /// Что человек отметил сердечком: плейлисты, альбомы и исполнители (для боковой панели и профиля)
  ({List<Playlist> playlists, List<Album> albums, List<Artist> artists}) favoritesOf(String email) {
    final e = data.edits['u:$email'] ?? const <String, String>{};
    final pl = <Playlist>[];
    final al = <Album>[];
    final ar = <Artist>[];
    final seenAlbums = <String>{};
    for (final entry in e.entries) {
      if (entry.value.isEmpty) continue;
      final k = entry.key;
      if (k.startsWith('fp:')) {
        final p = playlist(k.substring(3));
        if (p != null && (p.by == email || isPlaylistPublic(p.id) || email == me)) pl.add(p);
      } else if (k.startsWith('fl:')) {
        final a = album(k.substring(3));
        if (a != null && seenAlbums.add(a.key)) al.add(a);
      } else if (k.startsWith('fa:')) {
        final a = artist(k.substring(3));
        if (a != null) ar.add(a);
      }
    }
    pl.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    al.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    ar.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return (playlists: pl, albums: al, artists: ar);
  }

  // ---------- закреплённое в коллекции ----------

  /// Жетоны закреплённых пунктов в порядке закрепа: fp:<плейлист>, fl:<ключ альбома>, fa:<ключ исполнителя>.
  /// Хранятся в личных данных человека (edits['u:<почта>']['pins']), поэтому порядок один на всех его устройствах
  List<String> get pinned {
    final m = me;
    if (m == null) return const [];
    final raw = data.edits['u:$m']?['pins'] ?? '';
    if (raw.isEmpty) return const [];
    try {
      final j = jsonDecode(raw);
      if (j is List) return [for (final x in j) '$x'];
    } catch (_) {}
    return const [];
  }

  void setPinned(List<String> tokens) {
    final m = me;
    if (m == null) return;
    setMeta({'u:$m': {'pins': tokens.isEmpty ? '' : jsonEncode(tokens)}});
  }

  static String playlistPin(String id) => 'fp:$id';
  static String albumPin(Album a) => 'fl:${a.key.toLowerCase()}';
  static String artistPin(Artist a) => 'fa:${a.key.toLowerCase()}';

  /// Все жетоны альбома: после склейки альбом может быть закреплён под любым из старых ключей
  static Iterable<String> albumPins(Album a) => {a.key, ...a.keys}.map((k) => 'fl:${k.toLowerCase()}');

  bool isPinnedToken(Iterable<String> tokens) {
    final set = pinned.toSet();
    return tokens.any(set.contains);
  }

  void togglePinToken(Iterable<String> tokens) {
    final list = pinned;
    final set = tokens.toSet();
    if (list.any(set.contains)) {
      setPinned([for (final p in list) if (!set.contains(p)) p]);
    } else {
      setPinned([...list, tokens.first]);
    }
  }

  // ---------- папка с загруженными обложками ----------

  static const coversFolderName = 'cave-covers';
  String? _coversFolderId;

  Future<String> coversFolder() async {
    final cached = _coversFolderId;
    if (cached != null) return cached;
    final id = await _withHub((email) async {
      final found = (await drive.listChildren(email, settings.hubId!, nameEquals: coversFolderName))
          .where((f) => f.isFolder)
          .toList()
        ..sort((a, b) => a.createdTime.compareTo(b.createdTime));
      return found.isNotEmpty ? found.first.id : await drive.createFolder(email, coversFolderName, parent: settings.hubId);
    });
    return _coversFolderId = id;
  }

  /// A batch (e.g. a Deezer album) usually reuses the same cover dozens of
  /// times. One Drive upload/lookup per image per library is enough.
  final Map<String, Future<String>> _coverInflight = {};
  final Map<String, String> _coverKnown = {};

  /// Upload a unique cover at most once for the currently selected hub.
  Future<String> uploadCover(Uint8List bytes, String ext) {
    final digest = '${sha1.convert(bytes)}';
    final key = '${settings.hubId}:$digest.$ext';
    final known = _coverKnown[key];
    if (known != null) return Future.value(known);
    return _coverInflight[key] ??=
        _uploadCoverUnique(bytes, '$digest.$ext').timeout(coverUploadTimeout(bytes.length)).then((id) {
          if (_coverKnown.length >= 200) _coverKnown.remove(_coverKnown.keys.first);
          _coverKnown[key] = id;
          return id;
        }).whenComplete(() => _coverInflight.remove(key));
  }

  Future<String> _uploadCoverUnique(Uint8List bytes, String name) async {
    final folder = await coversFolder();
    final tmp = File('${Directory.systemTemp.path}${Platform.pathSeparator}cave-$name');
    await tmp.writeAsBytes(bytes, flush: true);
    try {
      return await _withHub((email) async {
        final same = await drive.listChildren(email, folder, nameEquals: name);
        if (same.isNotEmpty) return same.first.id;
        return (await _brokerUpload(tmp, folderId: folder, who: email, source: 'manual')).id;
      });
    } finally {
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }

  Future<Uint8List> downloadCover(String fileId) => _withHub((email) => drive.download(email, fileId));

  // ---------- длительность треков ----------

  bool _durationsRunning = false;
  final Set<String> _durationFailed = {};

  /// Узнаёт длительность у треков, у которых её ещё нет, и записывает в общие правки:
  /// следующим друзьям считать уже не придётся. Читает по паре небольших кусков файла.
  Future<void> fillDurations() async {
    if (_durationsRunning || !hasHub) return;
    _durationsRunning = true;
    try {
      final todo = [
        for (final t in allTracks)
          if (data.edits[t.id]?['d'] == null && !_durationFailed.contains(t.id)) t,
      ];
      if (todo.isEmpty) return;
      var batch = <String, Map<String, String>>{};
      void save() {
        if (batch.isEmpty) return;
        setMeta(batch);
        batch = {};
      }

      await _pool<Track>(todo, 2, (t) async {
        try {
          final email = await accessFor(t.source);
          final ms = await probeDurationMs((s, e) => drive.readRange(email, t.id, s, e), t.size);
          // 0 — «определить не вышло», чтобы не пробовать снова; настоящую длительность запишет плеер
          batch[t.id] = {'d': '${ms ?? 0}'};
        } catch (_) {
          _durationFailed.add(t.id); // сеть или доступ — попробуем при следующем запуске
          return;
        }
        if (batch.length >= 100) save();
      });
      save();
    } finally {
      _durationsRunning = false;
    }
  }

  /// Плеер знает точную длительность: запоминаем её, если для трека ещё ничего нет
  void noteDuration(Track t, Duration d) {
    if (d <= Duration.zero || (t.durationMs ?? 0) > 0) return;
    setMeta({t.id: {'d': '${d.inMilliseconds}'}});
  }

  void hideTrack(String id, bool hide) => commit({'op': 'hideTrack', 'id': id, 'on': hide});

  /// Отправляет файл в корзину Диска (можно восстановить оттуда 30 дней) и убирает из библиотеки
  Future<void> trashTrack(Track t) async {
    final email = await accessFor(t.source);
    await _trashFile(email, t.id);
    commit({'op': 'removeTracks', 'ids': [t.id]});
  }

  // ---------- загрузка файлов на Диск ----------

  final UploadStatus upload = UploadStatus();

  /// Загружает аудиофайлы с компьютера в папку библиотеки и сразу добавляет их в список
  /// Три файла сразу: до секунды на каждый уходит только на согласование с хранилищем. [job] вернул false — остальные не начинаем
  static Future<void> _several<T>(List<T> items, Future<bool> Function(T) job) async {
    var next = 0;
    var go = true;
    await Future.wait([
      for (var w = 0; w < 3; w++)
        () async {
          while (go && next < items.length) {
            if (!await job(items[next++])) go = false;
          }
        }()
    ]);
  }

  Future<void> uploadFiles(List<String> paths, String folderId) async {
    final files = paths.where((p) => audioExt.hasMatch(p)).toList();
    if (files.isEmpty) {
      messages.add('Среди выбранных файлов нет музыки');
      return;
    }
    if (upload.running) {
      messages.add('Дождитесь окончания текущей загрузки');
      return;
    }
    upload
      ..running = true
      ..total = files.length
      ..done = 0
      ..failed = 0
      ..deferred = 0
      ..skipped = 0;
    notifyListeners();
    final source = data.sources.where((s) => s.id == folderId).firstOrNull;
    try {
      final email = await accessFor(folderId);
      final progress = <String, double>{};
      void show() {
        upload.fileProgress = progress.isEmpty ? 0 : progress.values.reduce((a, b) => a + b) / progress.length;
        notifyListeners();
      }

      final sending = <String>{};
      await _several(files, (path) async {
        final file = File(path);
        final name = file.uri.pathSegments.last;
        upload.current = name;
        progress[path] = 0;
        show();
        String? song;
        try {
          // Такая песня уже есть — не загружаем вторую копию
          final tags = parseTags(await _readHead(file), name);
          final key = '${tags.artist}|${tags.title}|${tags.album}'.toLowerCase();
          if (existing(tags.artist, tags.title, album: tags.album) != null || !sending.add(key)) {
            upload.skipped++;
            AppLog.info('Уже есть в библиотеке, не загружаю: $name');
            return true;
          }
          song = key;
          await uploadOne(file, sourceId: folderId, folderId: folderId, email: email, onProgress: (p) {
            progress[path] = p;
            show();
          });
          upload.done++;
        } on UploadDeferred catch (e) {
          upload.deferred++;
          AppLog.warn('Файл ждёт в очереди: $name (${e.reason})');
        } catch (e) {
          upload.failed++;
          sending.remove(song); // вторая копия ещё может загрузиться
          AppLog.warn('Не удалось загрузить $name', e);
        } finally {
          progress.remove(path);
        }
        return true;
      });
      final ok = upload.done;
      if (ok > 0) {
        onUploaded?.call(ok, source?.name ?? 'Cave Player');
        onEvent?.call({'k': 'upload', 'n': ok, 'folder': source?.name ?? 'Cave Player'});
      }
      final skipped = upload.skipped == 0 ? '' : ', уже были в библиотеке: ${upload.skipped}';
      final waiting = upload.deferred == 0 ? '' : ', ждут в очереди: ${upload.deferred}';
      messages.add(upload.failed == 0
          ? 'Загружено: $ok ${ok == 1 ? 'трек' : 'треков'}$skipped$waiting'
          : 'Загружено ${upload.done}, не получилось ${upload.failed}$skipped$waiting. Подробности в журнале ошибок.');
    } catch (e) {
      messages.add('Не получилось загрузить: $e');
    } finally {
      upload
        ..running = false
        ..current = '';
      notifyListeners();
    }
  }

  String? _hubOwner;

  /// Почта владельца общей папки — аккаунта с подпиской, на чьём Диске должны лежать все файлы
  Future<String?> hubOwnerEmail() async {
    final cached = _hubOwner;
    if (cached != null) return cached;
    final hub = settings.hubId;
    if (hub == null) return null;
    try {
      final owner = await _withHub((email) async {
        final f = await drive.getFile(email, hub, fields: 'id,owners(emailAddress)');
        final owners = f['owners'];
        if (owners is List && owners.isNotEmpty && owners.first is Map) return '${(owners.first as Map)['emailAddress'] ?? ''}'.toLowerCase();
        return '';
      });
      if (owner.isEmpty) return null;
      return _hubOwner = owner;
    } catch (e) {
      AppLog.warn('Не узнал владельца общей папки', e);
      return null;
    }
  }

  /// Адрес брокера и ограничения из cave-data/config.json (кэш на 10 минут)
  BrokerConfig? _brokerCfg;
  DateTime? _brokerCfgAt;

  Future<BrokerConfig> brokerConfig({bool force = false}) async {
    final cached = _brokerCfg;
    final at = _brokerCfgAt;
    if (!force && cached != null && at != null && DateTime.now().difference(at) < const Duration(minutes: 10)) return cached;
    BrokerConfig? cfg;
    try {
      final folder = await dataFolder();
      cfg = await _withHub((email) async {
        final found = (await drive.listChildren(email, folder, nameEquals: 'config.json')).where((f) => !f.isFolder).toList();
        if (found.isEmpty) return null;
        try {
          return BrokerConfig.fromJson(jsonDecode(utf8.decode(await drive.download(email, found.first.id))));
        } on FormatException {
          return null;
        }
      });
    } on LibraryException {
      rethrow;
    } catch (e) {
      // Не получилось прочитать настройки: если раньше они уже были, пользуемся прежними
      if (cached != null) return cached;
      throw BrokerException('unavailable', 'Не удалось прочитать настройки загрузки: $e');
    }
    if (cfg == null) {
      if (cached != null) return cached;
      throw BrokerException('no_broker', BrokerException.friendly('no_broker', ''));
    }
    _brokerCfg = cfg;
    _brokerCfgAt = DateTime.now();
    return cfg;
  }

  /// Единственный путь загрузки новых файлов в библиотеку: через брокера, на место владельца.
  /// Запасного пути «загрузить со своего аккаунта» нет намеренно — иначе место снова тратилось бы у друзей.
  Future<DriveFile> _brokerUpload(File file,
      {required String folderId, required String who, String source = 'manual', String? fileId, void Function(double)? onProgress}) async {
    final d = drive;
    if (d is VpsDriveApi) return _vpsUpload(d, file, folderId: folderId, who: who, source: source, fileId: fileId, onProgress: onProgress);
    final cfg = await brokerConfig();
    if (cfg.minClientVersion.isNotEmpty && kAppVersion.isNotEmpty && BrokerConfig.isNewer(cfg.minClientVersion, kAppVersion)) {
      throw BrokerException('outdated', 'Эта версия Cavey устарела для загрузки. Обновитесь до ${cfg.minClientVersion} или новее.');
    }
    return broker.upload(cfg.url, who, file, parentId: folderId, source: source, onProgress: onProgress);
  }

  /// Сервер Cavey: файл шифруется на устройстве и уходит прямо на сервер. Свойства те же, что ставил брокер,
  /// поэтому дальше программа не отличает такие файлы от загруженных через брокер.
  Future<DriveFile> _vpsUpload(VpsDriveApi d, File file,
      {required String folderId, required String who, required String source, String? fileId, void Function(double)? onProgress}) async {
    try {
      return await d.uploadNew(folderId, file, id: fileId, properties: {
        DriveFile.uploaderKey: who.toLowerCase(),
        'cave_uploaded_at': DateTime.now().toUtc().toIso8601String(),
        'cave_source': source,
      }, onProgress: onProgress);
    } on DriveException catch (e) {
      if (e.status == 507) throw const BrokerException('owner_full', 'В хранилище Cavey закончилось место');
      // 401 — вход истёк: файл подождёт в очереди, пока человек войдёт снова
      if (e.offline || e.status >= 500 || const {401, 408, 409, 429}.contains(e.status)) throw BrokerException('unavailable', e.message);
      rethrow;
    }
  }

  /// Название источника для свойства файла: что выбрано в загрузчике
  String get uploadSourceNow {
    switch (settings.downloadProvider) {
      case 'deezer':
        return 'deezer';
      case 'sockseek':
        return 'soulseek';
      case 'youtube':
        return 'youtube';
      case 'bandcamp':
        return 'bandcamp';
      default:
        return 'manual';
    }
  }

  /// Загружает один файл в папку на Диске и сразу добавляет его в библиотеку.
  /// [sourceId] — папка библиотеки, [folderId] — она же или подпапка внутри неё.
  ///
  /// Если брокер недоступен или у владельца нет места, файл остаётся в очереди «Ожидают загрузки» и
  /// выбрасывается [UploadDeferred]: это не ошибка, файл загрузится позже сам.
  Future<Track> uploadOne(File file,
      {required String sourceId,
      required String folderId,
      String path = '',
      String? email,
      String uploadSource = 'manual',
      bool defer = true,
      void Function(double)? onProgress}) async {
    final who = email ?? await accessFor(sourceId);
    final DriveFile f;
    try {
      f = await _brokerUpload(file, folderId: folderId, who: who, source: uploadSource, onProgress: onProgress);
    } on BrokerException catch (e) {
      if (defer && e.deferrable) {
        final p = await uploadQueue.add(file,
            sourceId: sourceId, folderId: folderId, relPath: path, uploadSource: uploadSource, reason: e.message);
        AppLog.warn('Загрузка отложена (${e.code}): ${file.path}');
        throw UploadDeferred(p.id, e.message);
      }
      rethrow;
    }
    return _registerUploaded(f, file, sourceId: sourceId, path: path, who: who, uploadSource: uploadSource);
  }

  Future<Track> _registerUploaded(DriveFile f, File file,
      {required String sourceId, required String path, required String who, required String uploadSource}) async {
    final name = file.uri.pathSegments.where((s) => s.isNotEmpty).last;
    final tags = parseTags(await _readHead(file), name);
    final t = Track(
      id: f.id,
      source: sourceId,
      title: tags.title,
      artist: tags.artist,
      album: tags.album,
      albumArtist: tags.albumArtist,
      no: tags.track,
      disc: tags.disc,
      year: tags.year,
      pic: tags.pic,
      cover: null,
      modified: f.modifiedTime,
      size: f.size,
      md5: f.md5,
      by: f.viaBroker ? f.uploaderEmail : (me ?? who),
      path: path,
      added: f.createdTime,
      uploadedAt: f.uploadedAt,
      uploadSource: f.uploadSource.isNotEmpty ? f.uploadSource : uploadSource,
    );
    commit({'op': 'upsertTracks', 'tracks': {f.id: t.toJson()}});
    return t;
  }

  /// Пробует загрузить всё, что лежит в очереди «Ожидают загрузки». Если брокер по-прежнему недоступен,
  /// останавливается на первом же файле, чтобы не долбить его впустую.
  Future<void> retryPendingUploads({bool manual = false}) async {
    if (uploadQueue.retrying || uploadQueue.items.isEmpty || !hasHub) return;
    uploadQueue.retrying = true;
    uploadQueue.refresh();
    var uploaded = 0;
    try {
      await _several(List.of(uploadQueue.items), (p) async {
        if (p.stuck && !manual) return true;
        final file = File(p.path);
        if (!await file.exists()) {
          await uploadQueue.remove(p, deleteFile: false);
          return true;
        }
        p.attempts++;
        try {
          final who = await accessFor(p.sourceId);
          final f = await _brokerUpload(file, folderId: p.folderId, who: who, source: p.uploadSource, fileId: p.fileId);
          final t = await _registerUploaded(f, file, sourceId: p.sourceId, path: p.relPath, who: who, uploadSource: p.uploadSource);
          if (p.edit.isNotEmpty) setMeta({t.id: p.edit});
          await uploadQueue.remove(p);
          uploaded++;
        } on BrokerException catch (e) {
          p.lastError = e.message;
          p.stuck = !e.deferrable;
          await uploadQueue.update();
          if (e.deferrable) return false; // брокер или место ещё недоступны — остальные тоже не пройдут
        } catch (e) {
          p.lastError = '$e';
          await uploadQueue.update();
          return false;
        }
        return true;
      });
    } finally {
      uploadQueue.retrying = false;
      uploadQueue.refresh();
    }
    if (uploaded > 0) {
      messages.add('Из очереди загружено: $uploaded ${uploaded == 1 ? 'трек' : 'треков'}');
      onUploaded?.call(uploaded, 'Cave Player');
      onEvent?.call({'k': 'upload', 'n': uploaded, 'folder': 'Cave Player'});
    }
  }

  /// Replaces audio in place. The Drive file ID is stable so playlist entries,
  /// likes, shared links and user metadata edits continue to refer to this track.
  Future<void> replaceTrackAudio(Track original, File audio,
      {required String mime, void Function(double)? onProgress,
       void Function(String)? onStatus}) async {
    if (data.tracks[original.id] == null) {
      throw LibraryException('Трек исчез из библиотеки.');
    }
    final email = await accessFor(original.source);
    final result = await drive.replaceFileMedia(email, original.id, audio,
        mime: mime, onProgress: onProgress, onStatus: onStatus);
    final tags = parseTags(await _readHead(audio), audio.uri.pathSegments.last);
    final json = original.toJson();
    json['m'] = result.modifiedTime;
    json['sz'] = result.size;
    if (result.md5.isNotEmpty) json['md5'] = result.md5;
    if (tags.pic != null) {
      json['p'] = [tags.pic!.offset, tags.pic!.length, tags.pic!.mime];
    } else {
      json.remove('p'); // old embedded image offset would refer to wrong bytes
    }
    commit({'op': 'upsertTracks', 'tracks': {original.id: json}});
  }

  /// Подпапка с таким именем внутри [parentId]; создаётся, если её нет
  Future<String> ensureSubfolder(String sourceId, String parentId, String name) async {
    final email = await accessFor(sourceId);
    final found = (await drive.listChildren(email, parentId, nameEquals: name)).where((f) => f.isFolder).toList();
    if (found.isNotEmpty) return found.first.id;
    return drive.createFolder(email, name, parent: parentId);
  }

  /// Вызывается после удачной загрузки — для ленты событий
  void Function(int count, String folderName)? onUploaded;

  static Future<Uint8List> _readHead(File f) async {
    final raf = await f.open();
    try {
      final len = await raf.length();
      return await raf.read(len < 131072 ? len : 131072);
    } finally {
      await raf.close();
    }
  }

  List<Track> playlistTracks(String id) {
    final p = playlist(id);
    if (p == null) return const [];
    return [for (final x in p.items) if (data.tracks[x] != null) data.tracks[x]!];
  }

  int tracksIn(String sourceId) => data.tracks.values.where((t) => t.source == sourceId).length;

  /// Как показывать человека везде: сначала ник из его профиля в плеере, имя из Google — только запасной вариант.
  /// [fallback] — имя, которое известно вызывающему (например, из статуса «Сейчас слушает»)
  String nameOf(String email, {String? fallback}) {
    if (email.isEmpty) return 'кто-то';
    final nick = profileNick(email);
    if (nick != null) return nick;
    final n = data.members[email] ?? accounts.byEmail(email)?.name;
    if (n != null && n.isNotEmpty) return n;
    if (fallback != null && fallback.trim().isNotEmpty) return fallback.trim();
    return email.split('@').first;
  }

  /// Ник показываем целиком, а имя из Google — только первое слово
  String firstNameOf(String email) => profileNick(email) ?? nameOf(email).split(' ').first;

  void _report(Object e) {
    AppLog.warn('Синхронизация', e);
    syncError = '$e';
    messages.add('$e');
    notifyListeners();
  }
}

class _Found {
  final DriveFile file;
  final String folder;
  final String path;
  _Found(this.file, this.folder, this.path);
}

// ---------- склейка альбомов ----------

/// Название для склейки: без регистра, диакритики, знаков и пометок «(Remastered)»
String _normAlbumTitle(String s) {
  final f = foldAlbumTitle(s);
  return f.isEmpty ? s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim() : f;
}

Set<String> _albumNames(Track t) => {
      for (final n in t.artists) foldText(n),
      if (t.albumArtist.isNotEmpty) ...t.albumArtists.map(foldText),
    };

/// Диск трека; если в тегах не указан, считаем первым
int discOf(Track t) => (t.disc ?? 1) < 1 ? 1 : (t.disc ?? 1);

/// Какие группы «исполнитель + название» — один альбом. Склеиваются группы с одним названием,
/// если они лежат в одной папке на Диске или у них есть общий исполнитель.
/// Треки без названия альбома в тегах (альбом — имя папки или «Без альбома») не склеиваются.
List<List<String>> mergeAlbumGroups(Map<String, List<Track>> groups) {
  final byTitle = <String, List<String>>{};
  final out = <List<String>>[];
  for (final e in groups.entries) {
    final first = e.value.first;
    if (e.value.every((t) => t.album.isEmpty)) {
      out.add([e.key]);
      continue;
    }
    byTitle.putIfAbsent(_normAlbumTitle(first.displayAlbum), () => []).add(e.key);
  }
  for (final keys in byTitle.values) {
    if (keys.length == 1) {
      out.add(keys);
      continue;
    }
    final parent = {for (final k in keys) k: k};
    final pinned={for(final k in keys)if(groups[k]!.any((t)=>t.assignedAlbum!=null))k};
    String find(String k) {
      while (parent[k] != k) {
        k = parent[k] = parent[parent[k]!]!;
      }
      return k;
    }

    final folders = {for (final k in keys) k: {for (final t in groups[k]!) '${t.source}/${t.path}'}};
    final names = {for (final k in keys) k: {for (final t in groups[k]!) ..._albumNames(t)}};
    for (var i = 0; i < keys.length; i++) {
      for (var j = i + 1; j < keys.length; j++) {
        final a = keys[i], b = keys[j];
        final left=find(a),right=find(b);
        if(left==right||pinned.contains(left)&&pinned.contains(right))continue;
        final sharedArt=groups[a]!.any((ta)=>ta.cover!=null&&ta.cover!.isNotEmpty&&groups[b]!.any((tb)=>tb.cover==ta.cover&&ta.year.isNotEmpty&&ta.year==tb.year));
        if (sharedArt||folders[a]!.any(folders[b]!.contains) || names[a]!.any(names[b]!.contains)) {
          parent[left]=right;
          if(pinned.contains(left))pinned.add(right);
        }
      }
    }
    final sets = <String, List<String>>{};
    for (final k in keys) {
      sets.putIfAbsent(find(k), () => []).add(k);
    }
    out.addAll(sets.values);
  }
  return out;
}

/// Собирает альбом из склеенных групп: ключ — у самой большой части, исполнитель — самый частый
Album buildAlbum(List<String> keys, Map<String, List<Track>> groups) {
  final sorted = List.of(keys)..sort((a,b){
    final pa=groups[a]!.any((t)=>t.assignedAlbum!=null);
    final pb=groups[b]!.any((t)=>t.assignedAlbum!=null);
    if(pa!=pb)return pa?-1:1;
    return groups[b]!.length.compareTo(groups[a]!.length);
  });
  final tracks = [for (final k in sorted) ...groups[k]!];
  if (sorted.length > 1) {
    // Склеенные части снова по порядку альбома: диск, номер, название
    tracks.sort((a, b) {
      var r = discOf(a).compareTo(discOf(b));
      if (r != 0) return r;
      r = (a.no ?? 9999).compareTo(b.no ?? 9999);
      if (r != 0) return r;
      r = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      return r != 0 ? r : a.id.compareTo(b.id);
    });
  }
  String most(Map<String, int> m) => (m.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;

  final titles = <String, int>{};
  final whole = <String, int>{}; // исполнитель альбома целиком, как в тегах
  final single = <String, int>{}; // каждый исполнитель отдельно
  final shown = <String, String>{};
  for (final t in tracks) {
    titles[t.displayAlbum] = (titles[t.displayAlbum] ?? 0) + 1;
    final w = canonicalArtistName(t.albumArtist.isNotEmpty ? t.albumArtist : t.displayArtist);
    whole[w] = (whole[w] ?? 0) + 1;
    final names = <String>{};
    for (final n in [...t.artists, if (t.albumArtist.isNotEmpty) ...t.albumArtists]) {
      final k = foldText(n);
      if (!names.add(k)) continue;
      shown.putIfAbsent(k, () => n);
      single[k] = (single[k] ?? 0) + 1;
    }
  }
  final half = (tracks.length + 1) ~/ 2;
  String artist;
  final topWhole = most(whole);
  if (whole[topWhole]! >= half) {
    artist = topWhole;
  } else if (single.isNotEmpty && single[most(single)]! >= half) {
    artist = shown[most(single)]!;
  } else {
    artist = 'Разные исполнители';
  }
  final order = single.keys.toList()..sort((a, b) => single[b]!.compareTo(single[a]!));
  return Album(sorted.first, most(titles), artist, tracks, artists: [for (final k in order) shown[k]!], keys: keys.toSet());
}
