// VpsDriveApi — те же операции, что у DriveApi (Google Диск), но над своим сервером Cavey
// с шифрованием на устройстве. Остальная программа работает с ним как с Диском:
// ID файлов, папки, имена, свойства, md5, время изменения и версии выглядят так же.
//
// На сервер уходят только ID, тег имени (HMAC), шифротекст метаданных и шифротекст содержимого.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:http/http.dart' as http;

import '../drive.dart';
import '../vps/e2ee.dart';
import '../log.dart';
import 'track_heads.dart';
import 'vps_accounts.dart';
import 'gdrive_session.dart';
import 'vps_session.dart';
import 'vps_vault.dart';

const _folderMime = 'application/vnd.google-apps.folder';

class VpsDriveApi extends DriveApi {
  final VpsSession Function() _session;
  final VpsVault Function() _vault;

  VpsSession get session => _session();

  @override
  Future<String?> storeId() async {
    final s = session;
    return s is GdriveSession ? s.storeId() : null;
  }
  VpsVault get vault => _vault();

  /// id → (размер шифротекста, версия): чтобы читать диапазоны, не спрашивая сервер каждый раз
  final _stored = <String, (int, int)>{};

  VpsDriveApi(super.accounts, VpsSession session, VpsVault vault, {super.client})
      : _session = (() => session),
        _vault = (() => vault);

  /// Для приложения: вход и ключ появляются после экрана входа
  VpsDriveApi.forAccounts(VpsAccountManager super.accounts)
      : _session = (() => accounts.session ?? (throw DriveException(401, 'Войдите на сервер Cavey'))),
        _vault = (() => accounts.vault ?? (throw DriveException(401, 'На этом устройстве нет ключа библиотеки')));

  static String _iso(Object? ms) =>
      DateTime.fromMillisecondsSinceEpoch((ms as num?)?.toInt() ?? 0, isUtc: true).toIso8601String();

  /// Переводит запись сервера в JSON в форме Google Диска (для DriveFile.fromJson и getFile)
  Future<Map<String, dynamic>> _toDrive(Map f) async {
    final id = '${f['id']}';
    final Map<String, dynamic> meta;
    try {
      meta = await vault.openMeta(id, '${f['meta']}');
    } catch (_) {
      throw DriveException(422, 'Не удалось расшифровать файл $id: ключ библиотеки не подходит к этому серверу');
    }
    final stored = (f['size'] as num?)?.toInt() ?? 0;
    final version = (f['version'] as num?)?.toInt() ?? 1;
    _stored[id] = (stored, version);
    final folder = f['folder'] == true;
    // У перенесённых с Диска файлов исходный владелец лежит в метаданных; у новых — аккаунт на сервере
    final ownerMeta = meta['owner'] is Map ? meta['owner'] as Map : null;
    final serverOwner = f['owner'] is Map ? f['owner'] as Map : const {};
    final ownerEmail = '${ownerMeta?['email'] ?? serverOwner['email'] ?? ''}';
    final ownerName = '${ownerMeta?['name'] ?? serverOwner['name'] ?? ''}';
    return {
      'id': id,
      'name': '${meta['name'] ?? ''}',
      'mimeType': folder ? _folderMime : '${meta['mimeType'] ?? 'application/octet-stream'}',
      if (!folder) 'size': '${meta['size'] ?? plainSizeOf(stored)}',
      if (meta['md5'] != null) 'md5Checksum': '${meta['md5']}',
      'modifiedTime': _iso(f['modified']),
      'createdTime': meta['createdTime'] ?? _iso(f['created']),
      'parents': [for (final p in (f['parents'] as List? ?? const [])) '$p'],
      'trashed': f['trashed'] == true,
      'version': '$version',
      if (ownerEmail.isNotEmpty || ownerName.isNotEmpty) 'owners': [
        {'emailAddress': ownerEmail, 'displayName': ownerName}
      ],
      'properties': (meta['properties'] as Map?)?.map((k, v) => MapEntry('$k', '$v')) ?? const <String, String>{},
      'capabilities': {'canTrash': f['canTrash'] == true},
    };
  }

  Future<Map<String, dynamic>> _rawFile(String id) => session.getJson('/v1/files/$id');

  Future<Map<String, dynamic>> _meta(Map raw) => vault.openMeta('${raw['id']}', '${raw['meta']}');

  Future<List<Map<String, dynamic>>> _list(Map<String, String> query) async {
    final j = await session.getJson('/v1/files', query);
    return [for (final f in (j['files'] as List? ?? const [])) await _toDrive(f as Map)];
  }

  // ---- чтение ----

  @override
  Future<http.Response> send(String email, String method, Uri uri,
      {Map<String, String>? headers, List<int>? body, bool quick = false}) {
    throw UnsupportedError('Прямые запросы к Google Диску в режиме сервера Cavey не используются: $uri');
  }

  @override
  Future<StorageQuota> storageQuota(String email) async {
    final j = await session.getJson('/v1/about');
    return StorageQuota((j['usedBytes'] as num?)?.toInt() ?? 0, (j['limitBytes'] as num?)?.toInt());
  }

  @override
  Future<Map<String, dynamic>> getFile(String email, String id, {String fields = 'id,name,mimeType,modifiedTime'}) async =>
      _toDrive(await _rawFile(id));

  @override
  Future<List<DriveFile>> listChildren(String email, String folderId, {String? nameEquals}) async {
    final files = await _list({
      'parent': folderId,
      if (nameEquals != null) 'nameTag': await vault.nameTag(nameEquals),
    });
    return [for (final f in files) DriveFile.fromJson(f)];
  }

  @override
  Future<List<Map<String, dynamic>>> findLibraries(String email) async {
    final files = await _list({'nameTag': await vault.nameTag('library.json'), 'order': 'modified_desc', 'limit': '20'});
    return [
      for (final f in files) {'id': f['id'], 'parents': f['parents'], 'modifiedTime': f['modifiedTime'], 'size': f['size']}
    ];
  }

  @override
  Future<String> startPageToken(String email) async => '${(await session.getJson('/v1/changes/start'))['cursor']}';

  @override
  Future<DriveChanges> changesSince(String email, String cursor) async {
    final ids = <String>{};
    final parents = <String>{};
    var at = cursor;
    for (var page = 0; page < 20; page++) {
      final j = await session.getJson('/v1/changes', {'cursor': at});
      for (final c in (j['changes'] as List? ?? const [])) {
        final m = c as Map;
        ids.add('${m['fileId']}');
        for (final p in (m['parents'] as List? ?? const [])) {
          parents.add('$p');
        }
      }
      at = '${j['cursor']}';
      if (j['more'] != true) return DriveChanges(at, ids, parents);
    }
    throw const FormatException('Слишком много изменений: нужно полное пересканирование');
  }

  Future<(int, int)> _sizeOf(String id) async {
    final known = _stored[id];
    if (known != null) return known;
    await _toDrive(await _rawFile(id));
    return _stored[id]!;
  }

  /// [patient] — целый файл в фоне: на медленной сети кусок может идти минуты, обрывать его нельзя
  Future<Uint8List> _cipherRange(String id, int start, int endExclusive, {bool quick = false, bool patient = false}) async {
    final res = await session.send('GET', '/v1/files/$id/content',
        headers: {'Range': 'bytes=$start-${endExclusive - 1}'}, timeout: Duration(seconds: patient ? 300 : (quick ? 20 : 60)), firstByte: patient ? const Duration(seconds: 25) : _firstByte);
    final version = int.tryParse(res.headers['x-cavey-version'] ?? '');
    final known = _stored[id];
    if (version != null && known != null && known.$2 != version) {
      _stored.remove(id); // файл поменялся между запросами — прочитаем заново с новым размером
      throw DriveException(409, 'Файл изменился во время чтения');
    }
    return res.bodyBytes;
  }

  /// Сколько шифротекста берём первым запросом при [openReader] с warm: заголовок и первый кусок.
  /// Канал до VPS ~0,4 МБ/с на соединение: 1 МБ шёл до 2,5 с, а 256 КиБ — это ~6 с звука,
  /// за которые следующие куски успевают докачаться
  static const warmHead = v2HeaderSize + v2ChunkSize + v2TagSize;

  /// Сколько ждать начала ответа на чтение куска и сколько терпеть паузу в данных. При пинге ~200 мс
  /// и ~0,4 МБ/с данные идут без пауз; пауза дольше — соединение зависло или «заморожено» провайдером:
  /// обрываем и повторяем на новом, пока mpv (30 с) не сдался
  static const _firstByte = Duration(seconds: 6);

  /// Начала треков на диске: с ними нескачанный трек играет сразу. Папку задаёт приложение
  static TrackHeads? heads;

  /// Расшифровывающий читатель файла: проверяет каждый кусок 256 КиБ до выдачи данных.
  /// warm — для проигрывания: одним запросом берём начало файла (из ответа же узнаём размер и версию),
  /// параллельно — последний кусок (там теги и индекс m4a, mpv читает их при старте), и держим их
  /// у читателя: при пинге ~200 мс это экономит 2–3 последовательных запроса на старте трека
  Future<V2Reader> openReader(String id, {bool quick = false, bool warm = false, bool quiet = false, bool keep = false}) async {
    if (warm) {
      if (!keep) _urgent = DateTime.now().add(const Duration(seconds: 4));
      try {
        return await _openWarm(id, quick, quiet, keep);
      } on DriveException catch (e) {
        if (e.status != 409) rethrow;
        return _openWarm(id, quick, quiet, keep);
      }
    }
    final (stored, _) = await _sizeOf(id);
    if (stored == 0) throw DriveException(416, 'Пустой файл');
    try {
      return await V2Reader.open(vault.root, id, stored, (a, b) => _cipherRange(id, a, b, quick: quick));
    } on DriveException catch (e) {
      if (e.status != 409) rethrow;
      final (fresh, _) = await _sizeOf(id);
      return V2Reader.open(vault.root, id, fresh, (a, b) => _cipherRange(id, a, b, quick: quick));
    }
  }

  /// Человек что-то открывает: до этого момента фоновая подгрузка начал уступает ему канал
  DateTime _urgent = DateTime(0);

  /// [quiet] — трек только готовим: продолжение не качаем, пока его не включат.
  /// [keep] — дождаться, пока начало ляжет на диск (фоновая подгрузка); человеку этого ждать нельзя
  Future<V2Reader> _openWarm(String id, bool quick, bool quiet, bool keep) async {
    final clock = Stopwatch()..start();
    const step = v2ChunkSize + v2TagSize;
    final parts = <(int, int), Future<Uint8List?>>{};
    void ahead(int a, int b) {
      if (a < b) parts[(a, b)] ??= _cipherRange(id, a, b, quick: quick).then<Uint8List?>((x) => x, onError: (Object _) => null);
    }

    int tailAt(int total) => v2HeaderSize + (total - v2HeaderSize - 1) ~/ step * step;
    // Размер известен заранее — начало, продолжение и конец просим сразу, а не друг за другом
    void around(int total, int from) {
      if (!quiet) ahead(from, min(from + 4 * step, total));
      if (tailAt(total) >= from + (quiet ? 0 : 4 * step)) ahead(tailAt(total), total);
    }

    final known = session.known(id);
    final saved = known == null ? null : await heads?.read(id, known.$1, known.$2);
    final Uint8List head;
    final int total;
    if (saved != null) {
      head = saved.head;
      total = known!.$1;
      _stored[id] = known;
      if (saved.tail.isNotEmpty) parts[(total - saved.tail.length, total)] = Future.value(saved.tail);
      around(total, head.length);
    } else {
      final guess = known?.$1 ?? _stored[id]?.$1;
      if (guess != null && guess > 0) around(guess, warmHead);
      final res = await _headOf(id, quick);
      head = res.bodyBytes;
      final range = RegExp(r'/(\d+)$').firstMatch(res.headers['content-range'] ?? '');
      total = range != null ? int.parse(range[1]!) : head.length;
      final version = int.tryParse(res.headers['x-cavey-version'] ?? '');
      if (total == 0) throw DriveException(416, 'Пустой файл');
      if (version != null) _stored[id] = (total, version);
      if (guess != total) {
        parts.clear();
        around(total, head.length);
      }
    }
    Future<Uint8List> fetch(int a, int b) async {
      if (b <= head.length) return Uint8List.sublistView(head, a, b);
      for (final e in parts.entries.toList()) {
        if (a < e.key.$1 || b > e.key.$2) continue;
        final got = await e.value;
        if (got != null && got.length == e.key.$2 - e.key.$1) return Uint8List.sublistView(got, a - e.key.$1, b - e.key.$1);
      }
      return _cipherRange(id, a, b, quick: quick);
    }

    final reader = await V2Reader.open(vault.root, id, total, fetch);
    reader
      ..headChunks = head.length >= total ? reader.header.count : (head.length - v2HeaderSize) ~/ step
      ..onPlay = quiet ? () => ahead(head.length, min(head.length + 4 * step, total)) : null;
    if (saved == null && heads != null) {
      final kept = _keepHead(id, reader, head, total, fetch);
      if (keep) await kept;
    }
    if (!quiet) AppLog.info('Начало трека ${saved != null ? 'сохранено' : 'с Google Диска'}: ${clock.elapsedMilliseconds} мс');
    return reader;
  }

  Future<void> _keepHead(String id, V2Reader reader, Uint8List head, int total, CipherRange fetch) async {
    try {
      const step = v2ChunkSize + v2TagSize;
      final version = _stored[id]?.$2;
      if (version == null) return;
      final first = [for (final p in await reader.read(0, min(reader.plainSize, v2ChunkSize)).toList()) ...p];
      // Большая обложка стоит перед звуком: берём столько кусков, чтобы звук в них попал, но не больше 2 МБ
      final chunks = (bytesToSound(Uint8List.fromList(first)) / v2ChunkSize).ceil().clamp(1, 8);
      final end = min(v2HeaderSize + chunks * step, total);
      final tailStart = v2HeaderSize + (total - v2HeaderSize - 1) ~/ step * step;
      final b = BytesBuilder(copy: false)..add(Uint8List.sublistView(head, 0, min(head.length, end)));
      for (var at = b.length; at < end; at = b.length) {
        b.add(await fetch(at, min(at + 4 * step, end)));
      }
      final tail = end >= total ? Uint8List(0) : await fetch(tailStart, total);
      if (_stored[id] == (total, version)) await heads!.write(id, total, version, b.takeBytes(), tail);
    } catch (_) {} // не вышло — трек просто откроется как раньше
  }

  /// Фоном запоминает начала треков, начиная с самых нужных, пока есть место
  Future<void> fillHeads(List<String> ids) async {
    final store = heads;
    if (store == null) return;
    var next = 0, failed = 0, done = 0;
    await Future.wait([
      for (var w = 0; w < 2; w++)
        () async {
          while (next < ids.length && failed < 5 && await store.hasRoom()) {
            final id = ids[next++];
            if (await store.has(id)) continue;
            while (DateTime.now().isBefore(_urgent)) {
              await Future<void>.delayed(const Duration(milliseconds: 500));
            }
            try {
              await openReader(id, warm: true, quiet: true, keep: true);
              failed = 0;
              done++;
            } catch (_) {
              failed++;
            }
          }
        }()
    ]);
    if (done > 0) AppLog.info('Начала треков: сохранено $done');
  }

  /// Начало трека. Google иногда думает секунду-другую: не ответил быстро — просим ещё раз и берём первый ответ
  Future<http.Response> _headOf(String id, bool quick) {
    final done = Completer<http.Response>();
    var going = 0;
    void ask() {
      going++;
      session.send('GET', '/v1/files/$id/content',
          headers: {'Range': 'bytes=0-${warmHead - 1}'}, timeout: Duration(seconds: quick ? 20 : 60), firstByte: _firstByte).then((r) {
        if (!done.isCompleted) done.complete(r);
      }, onError: (Object e, StackTrace st) {
        if (--going == 0 && !done.isCompleted) done.completeError(e, st);
      });
    }

    ask();
    final again = Timer(const Duration(milliseconds: 900), ask);
    return done.future.whenComplete(again.cancel);
  }

  @override
  Future<Uint8List> readRange(String email, String id, int start, int endInclusive, {bool quick = false}) async {
    final reader = await openReader(id, quick: quick);
    final end = min(endInclusive + 1, reader.plainSize);
    if (start >= end) return Uint8List(0);
    final b = BytesBuilder(copy: false);
    await for (final part in reader.read(start, end)) {
      b.add(part);
    }
    return b.takeBytes();
  }

  @override
  Future<Uint8List> download(String email, String id, {bool quick = false}) async {
    final res = await session.send('GET', '/v1/files/$id/content', timeout: Duration(seconds: quick ? 20 : 120));
    try {
      return await vault.openContent(id, res.bodyBytes);
    } on FormatException {
      throw DriveException(422, 'Файл $id повреждён или зашифрован другим ключом');
    }
  }

  /// Скачивает шифротекст с докачкой (Range), проверяет и расшифровывает в [target].
  @override
  Future<void> downloadToFile(String email, String id, File target,
      {String? expectedModified, void Function(int got, int total)? onProgress}) async {
    final raw = await _rawFile(id);
    final stored = (raw['size'] as num?)?.toInt() ?? 0;
    final version = '${raw['version']}';
    if (stored == 0) {
      await target.writeAsBytes(const [], flush: true);
      onProgress?.call(0, 0);
      return;
    }
    final part = File('${target.path}.enc.part');
    final marker = File('${target.path}.enc.version');
    if (!await marker.exists() || await marker.readAsString() != version) {
      if (await part.exists()) await part.delete();
      await marker.writeAsString(version, flush: true);
    }
    var got = await part.exists() ? await part.length() : 0;
    if (got > stored) {
      await part.delete();
      got = 0;
    }
    // На телефоне куски меньше и потоков меньше: оборвавшийся кусок качается заново целиком, и на мобильной сети
    // четыре больших сразу не успевали дойти никогда
    final step = (Platform.isAndroid ? 1 : 4) * 1024 * 1024, streams = Platform.isAndroid ? 2 : 4;
    // Google отдаёт одно соединение медленно (~1,3 МБ/с), а четыре сразу — больше чем вдвое быстрее. Пишем строго
    // по порядку: на диске всегда лежит целое начало файла, и докачка после обрыва работает как раньше
    final ahead = Queue<(int, Future<Uint8List>)>();
    var next = got;
    while (got < stored) {
      while (ahead.length < streams && next < stored) {
        final end = min(next + step, stored);
        final part = _cipherRange(id, next, end, patient: true);
        part.ignore(); // ошибку увидим, когда дойдёт очередь; если раньше упал другой кусок — она уже не важна
        ahead.add((end - next, part));
        next = end;
      }
      final (length, load) = ahead.removeFirst();
      final chunk = await load;
      if (chunk.length != length) throw DriveException(503, 'Сервер прервал скачивание');
      await part.writeAsBytes(chunk, mode: FileMode.append, flush: true);
      got += chunk.length;
      onProgress?.call(plainSizeOf(got), plainSizeOf(stored));
    }
    final tmp = File('${target.path}.dec.part');
    try {
      await unsealFileInBackground(vault.root, id, part.path, tmp.path);
    } on FileSystemException {
      rethrow; // нет места или файл занят: скачанное цело
    } catch (_) {
      // Не сошлась подпись куска — тоже повреждение. Оставить файл нельзя: он уже «скачан целиком»,
      // и каждая новая попытка спотыкалась бы о него же
      await part.delete();
      throw DriveException(422, 'Файл $id повреждён или зашифрован другим ключом');
    }
    if (await target.exists()) await target.delete();
    await tmp.rename(target.path);
    await part.delete();
    if (await marker.exists()) await marker.delete();
  }

  // ---- запись ----

  Map<String, dynamic> _newMeta(String name, String mime, List<int>? content, {Map<String, String>? properties}) => {
        'name': name,
        'mimeType': mime,
        if (content != null) 'size': content.length,
        if (content != null && content.isNotEmpty) 'md5': hash.md5.convert(content).toString(),
        if (properties != null && properties.isNotEmpty) 'properties': properties,
      };

  @override
  Future<String> createFolder(String email, String name, {String? parent}) async {
    final id = newVpsFileId();
    await session.sendJson('POST', '/v1/files', {
      'id': id,
      'parent': parent ?? '',
      'folder': true,
      'nameTag': await vault.nameTag(name),
      'meta': await vault.sealMeta(id, {'name': name, 'mimeType': _folderMime}),
    });
    return id;
  }

  @override
  Future<Map<String, dynamic>> createFile(String email, String parent, String name, String content,
      {String mime = 'application/json'}) async {
    final id = newVpsFileId();
    final bytes = utf8.encode(content);
    final f = await session.sendJson('POST', '/v1/files', {
      'id': id,
      'parent': parent,
      'nameTag': await vault.nameTag(name),
      'meta': await vault.sealMeta(id, _newMeta(name, mime, bytes)),
      if (bytes.isNotEmpty) 'content': base64.encode(await vault.sealContent(id, bytes)),
    });
    return {'id': id, 'modifiedTime': _iso(f['modified'])};
  }

  @override
  Future<(String, String?)> updateFileWithVersion(String email, String id, String content,
      {String mime = 'application/json', String? expectVersion}) async {
    final bytes = utf8.encode(content);
    final meta = await _meta(await _rawFile(id));
    meta
      ..['mimeType'] = mime
      ..['size'] = bytes.length
      ..remove('md5');
    if (bytes.isNotEmpty) meta['md5'] = hash.md5.convert(bytes).toString();
    final res = await session.send('PUT', '/v1/files/$id/content',
        headers: {'Content-Type': 'application/octet-stream', 'X-Cavey-Meta': await vault.sealMeta(id, meta), if (expectVersion != null) 'X-Cavey-Expect': expectVersion},
        body: await vault.sealContent(id, bytes));
    final f = jsonDecode(res.body) as Map;
    _stored[id] = ((f['size'] as num).toInt(), (f['version'] as num).toInt());
    return (_iso(f['modified']), '${f['version']}');
  }

  @override
  Future<DriveFile> uploadFile(String email, String parent, File file, {void Function(double progress)? onProgress}) =>
      uploadNew(parent, file, onProgress: onProgress);

  /// Загрузка нового файла в папку. [properties] — те же свойства, что ставил брокер (cave_uploader и т. д.)
  Future<DriveFile> uploadNew(String parent, File file,
      {String? id, String? name, String? mime, Map<String, String>? properties, void Function(double)? onProgress,
      void Function(String)? onStatus}) async {
    if (id != null) {
      // Повтор из очереди: прошлая попытка могла дойти, а потерялся только ответ
      try {
        final f = DriveFile.fromJson(await getFile('', id));
        if (f.size == await file.length()) return f;
      } on DriveException catch (e) {
        if (!e.notFound) rethrow;
      }
    }
    id ??= newVpsFileId();
    final fileName = name ?? file.uri.pathSegments.where((s) => s.isNotEmpty).last;
    final meta = await _plainMeta(file, fileName, mime ?? _guessMime(fileName), properties);
    return _upload(file, id,
        spec: {
          'create': {'id': id, 'parent': parent, 'nameTag': await vault.nameTag(fileName), 'meta': await vault.sealMeta(id, meta)}
        },
        onProgress: onProgress,
        onStatus: onStatus);
  }

  @override
  Future<DriveFile> replaceFileMedia(String email, String id, File file,
      {required String mime, void Function(double progress)? onProgress, void Function(String status)? onStatus}) async {
    final length = await file.length();
    if (length < 1024) throw DriveException(0, 'Файл для замены пустой');
    final old = await _meta(await _rawFile(id));
    final meta = {...old, ...await _plainMeta(file, '${old['name'] ?? ''}', mime, null)}
      ..['name'] = old['name']
      ..['properties'] = old['properties'];
    meta.removeWhere((k, v) => v == null);
    return _upload(file, id, spec: {'fileId': id, 'meta': await vault.sealMeta(id, meta)}, onProgress: onProgress, onStatus: onStatus);
  }

  @override
  Future<DriveFile> uploadToSession(Uri uri, File file,
      {required String mime, String? authEmail, void Function(double progress)? onProgress, void Function(String status)? onStatus}) {
    throw UnsupportedError('Брокер загрузки в режиме сервера Cavey не используется');
  }

  Future<Map<String, dynamic>> _plainMeta(File file, String name, String mime, Map<String, String>? properties) async {
    final digest = await hash.md5.bind(file.openRead()).first;
    return {
      'name': name,
      'mimeType': mime,
      'size': await file.length(),
      'md5': digest.toString(),
      if (properties != null && properties.isNotEmpty) 'properties': properties,
    };
  }

  static String _guessMime(String name) {
    final ext = name.contains('.') ? name.substring(name.lastIndexOf('.') + 1).toLowerCase() : '';
    const types = {
      'mp3': 'audio/mpeg', 'flac': 'audio/flac', 'm4a': 'audio/mp4', 'aac': 'audio/aac', 'ogg': 'audio/ogg',
      'opus': 'audio/opus', 'wav': 'audio/wav', 'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png',
      'webp': 'image/webp', 'json': 'application/json', 'lrc': 'text/plain', 'txt': 'text/plain',
    };
    return types[ext] ?? 'application/octet-stream';
  }

  static const _chunk = 8 * 1024 * 1024;

  /// Шифрует файл во временную копию и передаёт её частями с докачкой.
  /// Потерянный ответ на «завершить» безопасно повторяется: сервер вернёт тот же файл.
  Future<DriveFile> _upload(File plain, String id,
      {required Map<String, dynamic> spec, void Function(double)? onProgress, void Function(String)? onStatus}) async {
    final dir = await Directory.systemTemp.createTemp('cavey-upload-');
    final sealed = File('${dir.path}${Platform.pathSeparator}object');
    try {
      onStatus?.call('Шифрую файл');
      await sealFileInBackground(vault.root, id, plain.path, sealed.path);
      final size = await sealed.length();
      final sum = (await hash.sha256.bind(sealed.openRead()).first).toString();
      final begin = await session.sendJson('POST', '/v1/uploads', {...spec, 'size': size, 'sha256': sum});
      final upload = '${begin['id']}';
      onStatus?.call('Передаю в хранилище');
      var offset = 0;
      var failures = 0;
      final reader = await sealed.open();
      try {
        while (offset < size) {
          final n = min(_chunk, size - offset);
          await reader.setPosition(offset);
          final data = await reader.read(n);
          try {
            final res = await session.send('PATCH', '/v1/uploads/$upload',
                headers: {'Upload-Offset': '$offset', 'Content-Type': 'application/offset+octet-stream'},
                body: data,
                timeout: const Duration(seconds: 120));
            offset = int.parse(res.headers['upload-offset'] ?? '${offset + n}');
            failures = 0;
          } on DriveException catch (e) {
            // 409 — сервер принял другой объём (ответ потерялся); остальное — повторяем, спросив, сколько принято
            if (e.status != 409 && e.status != 408 && e.status < 500 && !e.offline) rethrow;
            if (++failures > 5) rethrow;
            await Future<void>.delayed(DriveApi.retryDelay(failures));
            final head = await session.send('HEAD', '/v1/uploads/$upload');
            offset = int.parse(head.headers['upload-offset'] ?? '$offset');
          }
          onProgress?.call(offset / size);
        }
      } finally {
        await reader.close();
      }
      onStatus?.call('Сохраняю');
      Map<String, dynamic>? done;
      for (var attempt = 0; done == null; attempt++) {
        try {
          done = await session.sendJson('POST', '/v1/uploads/$upload/complete', const {});
        } on DriveException catch (e) {
          if (attempt >= 3 || !(e.status == 408 || e.status >= 500 || e.offline)) rethrow;
          await Future<void>.delayed(DriveApi.retryDelay(attempt));
        }
      }
      onProgress?.call(1);
      return DriveFile.fromJson(await _toDrive(done));
    } finally {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  @override
  Future<void> deleteFile(String email, String id) async {
    await session.send('DELETE', '/v1/files/$id');
    _stored.remove(id);
  }

  @override
  Future<void> trash(String email, String id) async {
    await session.sendJson('PATCH', '/v1/files/$id', {'trashed': true});
  }

  /// Доступ к библиотеке на сервере выдаёт администратор (аккаунты), а не права на файлы
  @override
  Future<void> share(String email, String fileId, String withEmail, {String role = 'writer', String? message}) async {}

  /// На сервере нет «владельца на Диске»: место считается общей квотой
  @override
  Future<void> offerOwnership(String email, String fileId, String newOwner) async {}
}
