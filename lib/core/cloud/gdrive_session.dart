// Хранилище Cavey на Google Диске: аккаунты и запись — через шлюз владельца (tools/gateway, Apps Script),
// чтение — прямо с Google коротким токеном, которому видна только папка хранилища.
//
// Для VpsDriveApi это та же сессия, что и у сервера Cavey: те же адреса /v1/…, те же ответы.
// Поэтому шифрование, проигрывание, очередь загрузок и библиотека работают без изменений.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../drive.dart';
import 'gdrive_catalog.dart';
import 'vps_session.dart';

/// Пароль наружу не уходит: шлюз получает результат Argon2id, посчитанный на устройстве
Future<String> passwordProof(String username, String password) async {
  final key = await Argon2id(memory: 19456, iterations: 2, parallelism: 1, hashLength: 32).deriveKey(
      secretKey: SecretKey(utf8.encode(password)), nonce: utf8.encode('cavey/gateway/v1/${username.trim().toLowerCase()}'));
  return hash.Digest(await key.extractBytes()).toString();
}

class _Upload {
  final Uri uri;
  final int size;
  final String sha256;
  Map? done;
  _Upload(this.uri, this.size, this.sha256);
}

/// Границы отрезков времени для полного чтения списка: поровну файлов, если каталог уже есть, иначе поровну дней
List<String> catalogCuts(List<int> modified, DateTime now) {
  String iso(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String();
  if (modified.length >= 1000) {
    final m = [...modified]..sort();
    final parts = (m.length / 900).ceil().clamp(2, 40);
    return {for (var i = 1; i < parts; i++) iso(m[m.length * i ~/ parts])}.toList();
  }
  final from = DateTime.utc(2026, 10, 1).millisecondsSinceEpoch, to = now.millisecondsSinceEpoch;
  return [for (var i = 0; i < 24; i++) iso(from + (to - from) * i ~/ 24)];
}

class GdriveSession extends VpsSession {
  /// Адреса Google можно подменить только в тестах
  static Uri driveBase = Uri.parse('https://www.googleapis.com/drive/v3');

  /// Куда складывать каталог; задаёт приложение при запуске
  static File? catalogFile;

  static bool isGateway(String server) {
    final u = Uri.tryParse(server.trim());
    return u != null && ((u.host == 'script.google.com' && u.path.startsWith('/macros/s/')) || (u.host == '127.0.0.1' && u.path == '/gateway'));
  }

  static const _fields = 'id,description,properties,size,createdTime,modifiedTime,sha256Checksum';

  final GdriveCatalog catalog;
  final _uploads = <String, _Upload>{};
  Map _people = const {};
  String _readToken = '';
  DateTime _readUntil = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void>? _loading, _syncing;
  DateTime _syncedAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _saveTimer;

  GdriveSession(super.base, super.user, super.refresh, super.client, {GdriveCatalog? catalog})
      : catalog = catalog ?? GdriveCatalog(catalogFile),
        super.raw();

  // ───────── шлюз ─────────

  static Future<GdriveSession> login(String server, Map<String, Object?> body, {http.Client? client}) async {
    // Тот же клиент, что и после перезапуска. Обычный http.Client на Android отдаёт ответ только целиком,
    // и ожидание первых байтов обрывало скачивание треков, пока приложение не перезапустят
    final c = client ?? VpsSession.newClient();
    final base = VpsSession.normalizeServer(server);
    final j = await _post(c, base, body);
    return GdriveSession(base, VpsUser.fromJson(const {}), '', c)..accept(j);
  }

  /// Apps Script отвечает редиректом на адрес с результатом: его забираем отдельным GET.
  /// Потерянный POST не повторяем — это решает вызывающий; повторить GET за готовым ответом безопасно
  static Future<Map<String, dynamic>> _post(http.Client c, Uri base, Map<String, Object?> body) async {
    http.Response res;
    try {
      final req = http.Request('POST', base)
        ..followRedirects = false
        ..headers['Content-Type'] = 'text/plain; charset=utf-8'
        ..body = jsonEncode(body);
      res = await http.Response.fromStream(await c.send(req).timeout(const Duration(seconds: 90))).timeout(const Duration(seconds: 90));
      for (var hop = 0; hop < 5 && const {301, 302, 303, 307, 308}.contains(res.statusCode); hop++) {
        final to = base.resolve(res.headers['location'] ?? '');
        for (var attempt = 0;; attempt++) {
          try {
            res = await c.get(to).timeout(const Duration(seconds: 45));
            break;
          } catch (e) {
            if (attempt >= 2) rethrow;
            await Future<void>.delayed(DriveApi.retryDelay(attempt));
          }
        }
      }
    } on TimeoutException {
      throw DriveException(408, 'Шлюз Cavey не ответил вовремя');
    } on SocketException catch (e) {
      throw DriveException(503, 'Нет связи со шлюзом Cavey: ${e.message}', offline: true);
    } on http.ClientException catch (e) {
      throw DriveException(503, 'Нет связи со шлюзом Cavey: ${e.message}', offline: true);
    }
    Object? j;
    try {
      j = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {}
    // Вместо JSON пришла страница Google: кончилась суточная квота скрипта или он снят с публикации
    if (j is! Map) throw DriveException(503, 'Шлюз Cavey временно недоступен (${res.statusCode})');
    if (j['ok'] == true) return j.cast<String, dynamic>();
    throw DriveException((j['status'] as num?)?.toInt() ?? 500, VpsSession.describe('${j['error']}') ?? '${j['error']}');
  }

  @override
  void accept(Map j) {
    if (j['people'] is Map) _people = j['people'] as Map;
    if (j['drive'] is Map) {
      final d = j['drive'] as Map;
      _readToken = '${d['token']}';
      _readUntil = DateTime.now().add(Duration(seconds: max(60, (d['expiresIn'] as num).toInt() - 120)));
      _store = '${d['store']}';
      // Библиотеку снесли или вернули, пока программа работала: прежний каталог не подходит
      if (_catalogReady && catalog.store != _store) {
        catalog.reset(_store);
        _syncedAt = DateTime.fromMillisecondsSinceEpoch(0);
      }
    }
    super.accept(j);
  }

  String _store = '';
  bool _catalogReady = false;

  /// Папка хранилища: другая — значит, библиотеку снесли и начали заново
  Future<String> storeId() async {
    await _reader();
    return _store;
  }

  /// Вход логином и паролем без Google. [old] нужен, если пароль уже был: остальные устройства тогда выйдут
  Future<void> setPassword(String password, {String? old}) async {
    if (password.length < 12) throw DriveException(400, VpsSession.describe('weak_password')!);
    accept(await _call('password', {
      'proof': await passwordProof(user.username, password),
      if (old != null) 'old': await passwordProof(user.username, old),
    }));
  }

  /// Снос библиотеки (владелец и модераторы). Старая папка 30 дней лежит в корзине Диска владельца
  Future<void> wipe() async {
    await _call('wipe', {'confirm': 'УДАЛИТЬ', 'store': await storeId()});
    await token(force: true);
  }

  @override
  Future<Map> refreshRequest(String refreshToken) => _post(client, base, {'a': 'refresh', 'refreshToken': refreshToken});

  @override
  Future<void> logout() async {
    _saveTimer?.cancel();
    try {
      await _post(client, base, {'a': 'logout', 'refreshToken': credentials.refreshToken});
    } catch (_) {} // локально выйдем всё равно
    try {
      await catalog.file?.delete();
    } catch (_) {}
  }

  Future<Map<String, dynamic>> _call(String action, [Map body = const {}]) async {
    for (var attempt = 0;; attempt++) {
      try {
        return await _post(client, base, {...body, 'a': action, 't': await token(force: attempt > 0)});
      } on DriveException catch (e) {
        if (e.status != 401 || attempt > 0) rethrow;
      }
    }
  }

  // ───────── чтение с Google ─────────

  Future<String> _reader({bool force = false}) async {
    if (force || DateTime.now().isAfter(_readUntil)) await token(force: true);
    return _readToken;
  }

  Future<http.Response> _google(Uri uri, {Map<String, String>? headers, Duration timeout = const Duration(seconds: 60), Duration? firstByte}) async {
    var renewed = false;
    for (var attempt = 0;; attempt++) {
      http.Response res;
      try {
        res = await exchange('GET', uri, {...?headers, 'Authorization': 'Bearer ${await _reader(force: renewed && attempt > 0)}'}, null,
            timeout: timeout, firstByte: firstByte);
      } catch (e) {
        if (DriveApi.isRetryableReadFailure(e) && attempt < 4) {
          await Future<void>.delayed(DriveApi.retryDelay(attempt));
          continue;
        }
        if (e is TimeoutException) throw DriveException(408, 'Google Диск не ответил вовремя');
        if (DriveApi.isRetryableReadFailure(e)) throw DriveException(503, 'Нет связи с Google Диском: $e', offline: e is SocketException);
        rethrow;
      }
      if (res.statusCode == 401 && !renewed) {
        renewed = true;
        continue;
      }
      renewed = renewed && res.statusCode == 401;
      final limited = res.statusCode == 429 || (res.statusCode == 403 && res.body.contains('ateLimitExceeded'));
      if ((limited || res.statusCode >= 500) && attempt < 4) {
        await Future<void>.delayed(DriveApi.retryDelay(attempt, retryAfterSeconds: int.tryParse(res.headers['retry-after'] ?? '')));
        continue;
      }
      if (res.statusCode >= 400) {
        // 401 от Google — это не выход из аккаунта Cavey: пусть повторят позже
        throw DriveException(limited ? 429 : (res.statusCode == 401 ? 503 : res.statusCode), 'Google Диск ответил ${res.statusCode}');
      }
      return res;
    }
  }

  /// Содержимое файла. Адрес для скачивания отвечает на 0,2–0,3 с раньше обычного (замер 27.12.2026)
  Uri _media(String gid) {
    final u = _api('files/$gid', {'alt': 'media'});
    return u.host == 'www.googleapis.com' ? u.replace(path: '/download${u.path}') : u;
  }

  Uri _api(String path, Map<String, String> q) => driveBase.replace(path: '${driveBase.path}/$path', queryParameters: q);

  Future<void> _ready() => _loading ??= () async {
        await catalog.load();
        await _reader();
        if (catalog.store != _store) catalog.reset(_store); // другое хранилище — прежний каталог не подходит
        _catalogReady = true;
      }()
          .catchError((Object e) {
        _loading = null; // нет сети при запуске — попробуем со следующим запросом
        throw e;
      });

  /// Сверяет каталог с Диском. Частые вызовы (статусы друзей, обложки, сканирование) сливаются в один запрос
  Future<void> sync({Duration maxAge = const Duration(seconds: 4)}) async {
    await _ready();
    if (DateTime.now().difference(_syncedAt) < maxAge) return;
    return _syncing ??= _sync().whenComplete(() => _syncing = null);
  }

  Future<void> _sync() async {
    final full = catalog.lastFull == null || DateTime.now().difference(catalog.lastFull!) > const Duration(hours: 24);
    // Поиск Google отстаёт: берём с запасом в 5 минут, повторы каталог отбросит сам
    final since = DateTime.fromMillisecondsSinceEpoch(max(0, catalog.seen - 300000), isUtc: true).toIso8601String();
    final before = catalog.seen - 300000;
    final ids = <String>{};
    final seqBefore = catalog.seq;
    Future<void> walk(String range) async {
      String? page;
      do {
        final j = jsonDecode((await _google(_api('files', {
          'q': "'$_store' in parents and trashed = false$range",
          'fields': 'nextPageToken,incompleteSearch,files($_fields)',
          'pageSize': '1000',
          if (page != null) 'pageToken': page,
        })))
            .body) as Map;
        for (final f in j['files'] as List? ?? const []) {
          final e = GEntry.fromDrive(f as Map);
          if (e == null) continue;
          ids.add(e.id);
          catalog.put(e);
        }
        if (j['incompleteSearch'] == true) throw DriveException(503, 'Google Диск отдал неполный список');
        page = j['nextPageToken'] as String?;
      } while (page != null);
    }

    if (full) {
      // Страницы списка идут строго друг за другом (~2 с на тысячу файлов), зато отрезки времени можно читать разом
      final cuts = catalogCuts([for (final e in catalog.byId.values) e.modified], DateTime.now());
      final ranges = [
        for (var i = 0; i < cuts.length; i++) "${i == 0 ? '' : " and modifiedTime >= '${cuts[i - 1]}'"} and modifiedTime < '${cuts[i]}'",
      ];
      var next = 0;
      await Future.wait([
        for (var w = 0; w < 8; w++)
          () async {
            while (next < ranges.length) {
              await walk(ranges[next++]);
            }
          }()
      ]);
      // Последний отрезок — после остальных: файл, изменённый во время чтения, переходит именно в него
      await walk(" and modifiedTime >= '${cuts.last}'");
    } else {
      await walk(" and modifiedTime > '$since'");
    }
    if (full) {
      // Пустой ответ при непустом каталоге — сбой доступа, а не «всё удалили». Только что созданное поиск ещё не видит — это не сбой
      if (ids.isEmpty && catalog.byId.values.any((e) => e.state != 'd' && e.modified < before)) throw DriveException(503, 'Google Диск отдал пустой список');
      catalog.retain(ids, before);
      catalog.lastFull = DateTime.now();
    }
    _syncedAt = DateTime.now();
    if (full || catalog.seq != seqBefore) _saveSoon();
  }

  void _saveSoon() {
    _saveTimer ??= Timer(const Duration(seconds: 5), () {
      _saveTimer = null;
      unawaited(catalog.save().catchError((Object _) {}));
    });
  }

  GEntry _took(Object? file) {
    final e = GEntry.fromDrive(file as Map);
    if (e == null) throw DriveException(502, 'Google Диск вернул непонятный файл');
    catalog.put(e);
    _saveSoon();
    return e;
  }

  /// Файл по ID Cavey. Свежесозданного друзьями файла в каталоге ещё может не быть
  Future<GEntry> _entry(String id) async {
    await _ready();
    if (catalog.byId.isEmpty) await sync();
    var e = catalog.byId[id];
    if (e == null) {
      await sync(maxAge: const Duration(seconds: 1));
      e = catalog.byId[id];
    }
    if (e == null || e.state == 'd') throw DriveException(404, 'File not found');
    return e;
  }

  /// Свежее состояние файла прямо по ID Диска: этот запрос, в отличие от поиска, не отстаёт
  Future<GEntry> _fresh(String id) async {
    final e = _took(jsonDecode((await _google(_api('files/${(await _entry(id)).gid}', {'fields': _fields}))).body));
    if (e.state == 'd') throw DriveException(404, 'File not found');
    return e;
  }

  Map<String, dynamic> _json(GEntry e) {
    final who = _people[e.owner];
    return {
      'id': e.id,
      'parents': [if (e.parent.isNotEmpty) e.parent],
      'folder': e.folder,
      'nameTag': e.tag,
      'meta': e.meta,
      'size': e.size,
      'version': e.modified,
      'created': e.created,
      'modified': e.modified,
      if (who is Map) 'owner': who,
      'trashed': e.state == 't',
      'canTrash': user.isAdmin || (e.owner.isNotEmpty && e.owner == user.id),
    };
  }

  @override
  (int, int)? known(String id) {
    final e = catalog.byId[id];
    return e == null || e.state == 'd' ? null : (e.size, e.modified);
  }

  // ───────── те же адреса, что у сервера Cavey ─────────

  static http.Response _reply(Object body, [Map<String, String> headers = const {}]) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json; charset=utf-8', ...headers});

  @override
  Future<http.Response> send(String method, String path,
      {Map<String, String>? query,
      Map<String, String>? headers,
      List<int>? body,
      Duration timeout = const Duration(seconds: 60),
      Duration? firstByte}) async {
    final p = path.split('/').where((s) => s.isNotEmpty).skip(1).toList(); // без «v1»
    Map json() => jsonDecode(utf8.decode(body ?? const [])) as Map;
    switch ('$method ${p.first}${p.length > 1 && p.first != 'changes' ? '/*' : ''}${p.length > 2 ? '/${p[2]}' : ''}') {
      case 'GET about':
        return _reply(await _call('about'));
      case 'GET files':
        return _reply(await _list(query ?? const {}));
      case 'GET files/*':
        return _reply(_json(await _fresh(p[1])));
      case 'GET files/*/content':
        return _content(p[1], headers, timeout, firstByte);
      case 'POST files':
        return _reply(_json(await _create(json())));
      case 'PUT files/*/content':
        return _reply(_json(await _write(p[1], headers ?? const {}, body ?? const [])));
      case 'PATCH files/*':
        final e = await _entry(p[1]);
        return _reply(_json(_took((await _call('patch', {...json(), 'id': e.id, 'gid': e.gid}))['file'])));
      case 'DELETE files/*':
        final e = await _entry(p[1]);
        _took((await _call('remove', {'id': e.id, 'gid': e.gid}))['file']);
        return http.Response('', 204);
      case 'GET changes':
        await sync();
        if (p.length > 1) return _reply({'cursor': '${catalog.epoch}:${catalog.seq}'});
        return _reply(_changes(query?['cursor'] ?? ''));
      case 'POST uploads':
        return _reply({'id': await _begin(json())});
      case 'PATCH uploads/*':
        return _reply(const {}, {'upload-offset': '${await _chunk(p[1], int.parse(headers!['Upload-Offset']!), body!, timeout)}'});
      case 'HEAD uploads/*':
        return _reply(const {}, {'upload-offset': '${await _chunk(p[1], -1, const [], timeout)}'});
      case 'POST uploads/*/complete':
        return _reply(_json(_finish(p[1])));
      case 'POST pairings':
        return _reply(await _call('pairing'));
      case 'GET invites':
        return _reply(await _call('invites'));
      case 'POST invites':
        return _reply(await _call('inviteCreate', json()));
      case 'DELETE invites/*':
        await _call('inviteRevoke', {'id': p[1]});
        return http.Response('', 204);
      case 'GET members':
        return _reply(await _call('members'));
      case 'PATCH members/*':
        return _reply(await _call('memberSet', {...json(), 'id': p[1]}));
      case 'DELETE members/*':
        await _call('memberRemove', {'id': p[1]});
        return http.Response('', 204);
    }
    throw UnsupportedError('Хранилище на Google Диске не знает запроса $method $path');
  }

  Future<Map> _list(Map<String, String> q) async {
    await sync();
    final parent = q['parent'], tag = q['nameTag'];
    final found = [
      for (final e in parent != null ? catalog.children(parent) : catalog.byId.values)
        if (e.state == '' && (tag == null || e.tag == tag)) e
    ];
    found.sort(q['order'] == 'modified_desc'
        ? (a, b) => b.modified.compareTo(a.modified)
        : (a, b) => a.created != b.created ? a.created.compareTo(b.created) : a.id.compareTo(b.id));
    return {'files': [for (final e in found.take(int.tryParse(q['limit'] ?? '') ?? found.length)) _json(e)]};
  }

  Map _changes(String cursor) {
    final at = cursor.split(':');
    // Метка другого каталога (или сервера на VPS): вызывающий пересканирует папки целиком
    if (at.length != 2 || at[0] != catalog.epoch) throw const FormatException('Каталог сменился: нужна полная проверка');
    final from = int.parse(at[1]);
    return {
      'changes': [
        for (final e in catalog.byId.values)
          if (e.seq > from) {'fileId': e.id, 'parents': {e.parent, e.prevParent}.where((s) => s.isNotEmpty).toList(), 'removed': e.state == 'd'}
      ],
      'cursor': '${catalog.epoch}:${catalog.seq}',
      'more': false,
    };
  }

  Future<http.Response> _content(String id, Map<String, String>? headers, Duration timeout, Duration? firstByte) async {
    final e = await _entry(id);
    if (e.size == 0) return http.Response.bytes(const [], 200, headers: {'x-cavey-version': '${e.modified}'});
    final http.Response res;
    try {
      res = await _google(_media(e.gid), headers: headers, timeout: timeout, firstByte: firstByte);
    } on DriveException catch (x) {
      if (x.status == 416) await _fresh(id);
      if (x.status == 416) throw DriveException(409, 'Файл изменился во время чтения');
      rethrow;
    }
    // Google не сообщает версию вместе с содержимым; другой размер значит, что файл уже заменили
    final total = int.tryParse(RegExp(r'/(\d+)$').firstMatch(res.headers['content-range'] ?? '')?[1] ?? '') ??
        (res.statusCode == 200 ? res.bodyBytes.length : e.size);
    final version = total == e.size ? e.modified : (await _fresh(id)).modified;
    return http.Response.bytes(res.bodyBytes, res.statusCode, headers: {...res.headers, 'x-cavey-version': '$version'});
  }

  // ───────── запись ─────────

  /// До этого размера содержимое идёт одним запросом через шлюз; больше — прямо в Google по адресу загрузки
  static const _inline = 1024 * 1024;

  static String _parent(Object? p) => '${p ?? ''}';

  Future<GEntry> _create(Map j) async {
    await _ready(); // иначе загрузка каталога с устройства потом сотрёт запись о новом файле
    final content = j['content'] == null ? null : base64.decode('${j['content']}');
    if (content != null && content.length > _inline) {
      return _whole({'create': {...j}..remove('content')}, content);
    }
    final body = {...j, 'parent': _parent(j['parent'])};
    try {
      return _took((await _call('create', body))['file']);
    } on DriveException catch (e) {
      // Ответ потерялся: повтор с тем же ID второго файла не создаст (шлюз помнит его)
      if (e.status != 408 && !e.offline) rethrow;
      return _took((await _call('create', body))['file']);
    }
  }

  Future<GEntry> _write(String id, Map<String, String> headers, List<int> body) async {
    final e = await _entry(id);
    final target = {'id': id, 'gid': e.gid, 'meta': headers['X-Cavey-Meta'], if (headers['X-Cavey-Expect'] != null) 'expect': headers['X-Cavey-Expect']};
    if (body.length > _inline) return _whole(target, body);
    return _took((await _call('write', {...target, if (body.isNotEmpty) 'content': base64.encode(body)}))['file']);
  }

  Future<GEntry> _whole(Map spec, List<int> body) async {
    final id = await _begin({...spec, 'size': body.length, 'sha256': '${hash.sha256.convert(body)}'});
    const step = 8 * 1024 * 1024;
    final bytes = body is Uint8List ? body : Uint8List.fromList(body);
    var offset = 0;
    for (var failures = 0; offset < bytes.length;) {
      try {
        offset = failures == 0 || offset < 0
            ? await _chunk(id, offset, Uint8List.sublistView(bytes, offset, min(offset + step, bytes.length)), const Duration(seconds: 120))
            : await _chunk(id, -1, const [], const Duration(seconds: 60));
        failures = 0;
      } on DriveException catch (e) {
        if (++failures > 5 || (e.status != 408 && e.status < 500)) rethrow;
        await Future<void>.delayed(DriveApi.retryDelay(failures));
      }
    }
    return _finish(id);
  }

  Future<String> _begin(Map spec) async {
    await _ready();
    final body = <String, Object?>{'size': spec['size']};
    if (spec['create'] is Map) {
      body['create'] = {...spec['create'] as Map, 'parent': _parent((spec['create'] as Map)['parent'])};
    } else {
      final id = '${spec['fileId'] ?? spec['id']}';
      body.addAll({'id': id, 'gid': (await _entry(id)).gid, 'meta': spec['meta'], if (spec['expect'] != null) 'expect': spec['expect']});
    }
    final uri = Uri.parse('${(await _call('begin', body))['uri']}');
    if (uri.host != driveBase.host || uri.scheme != driveBase.scheme) throw DriveException(500, 'Небезопасный адрес загрузки');
    final id = Random.secure().nextInt(1 << 32).toRadixString(16) + DateTime.now().microsecondsSinceEpoch.toRadixString(16);
    _uploads[id] = _Upload(uri, spec['size'] as int, '${spec['sha256']}');
    return id;
  }

  /// Передаёт часть файла и возвращает, сколько байт Google уже принял. offset = -1 — только спросить
  Future<int> _chunk(String id, int offset, List<int> data, Duration timeout) async {
    final u = _uploads[id] ?? (throw DriveException(404, 'Загрузка не найдена'));
    if (u.done != null) return u.size;
    final http.Response res;
    try {
      res = await exchange('PUT', u.uri,
          {'Content-Range': offset < 0 ? 'bytes */${u.size}' : 'bytes $offset-${offset + data.length - 1}/${u.size}'}, data,
          timeout: timeout);
    } catch (e) {
      if (e is TimeoutException) throw DriveException(408, 'Google Диск не ответил вовремя');
      if (DriveApi.isRetryableReadFailure(e)) throw DriveException(503, 'Нет связи с Google Диском: $e', offline: e is SocketException);
      rethrow;
    }
    if (res.statusCode == 308) return DriveApi.resumableOffset(res.headers['range'], u.size);
    if (res.statusCode == 200 || res.statusCode == 201) {
      u.done = jsonDecode(res.body) as Map;
      return u.size;
    }
    if (res.body.contains('storageQuotaExceeded')) throw DriveException(507, 'На Диске владельца библиотеки закончилось место');
    throw DriveException(res.statusCode, 'Google Диск не принял файл (${res.statusCode})');
  }

  GEntry _finish(String id) {
    final u = _uploads[id];
    final done = u?.done;
    if (u == null || done == null) throw DriveException(409, 'Загрузка ещё не закончена');
    final sum = '${done['sha256Checksum'] ?? ''}';
    if (sum.isNotEmpty && sum != u.sha256) throw DriveException(502, 'Файл повредился при передаче');
    _uploads.remove(id);
    return _took(done);
  }
}
