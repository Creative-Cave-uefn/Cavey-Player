// Сессия на сервере Cavey: вход (пароль, Google, QR-привязка), токены и запросы.
//
// Ошибки отдаются как DriveException — остальной код Cavey уже умеет их показывать и повторять.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../drive.dart';
import 'gdrive_session.dart';

class VpsUser {
  final String id;
  final String username;
  final String email;
  final String name;
  final String role;

  /// Задан ли пароль Cavey (вход без Google)
  final bool password;
  const VpsUser(this.id, this.username, this.email, this.name, this.role, [this.password = false]);

  factory VpsUser.fromJson(Map j) => VpsUser('${j['id'] ?? ''}', '${j['username'] ?? ''}', '${j['email'] ?? ''}',
      '${j['name'] ?? ''}', '${j['role'] ?? 'member'}', j['password'] == true);

  Map<String, dynamic> toJson() => {'id': id, 'username': username, 'email': email, 'name': name, 'role': role, 'password': password};

  /// Как человек выглядит для остальной программы: почта, а без неё — логин
  String get identity => email.isNotEmpty ? email : username;
  bool get isAdmin => role == 'owner' || role == 'admin';
}

/// Что сохраняется на устройстве между запусками (под защитой DPAPI/Keystore — см. vps_store.dart)
class VpsCredentials {
  final String server;
  final String refreshToken;
  final VpsUser user;
  const VpsCredentials(this.server, this.refreshToken, this.user);

  Map<String, dynamic> toJson() => {'server': server, 'refreshToken': refreshToken, 'user': user.toJson()};
  factory VpsCredentials.fromJson(Map j) =>
      VpsCredentials('${j['server']}', '${j['refreshToken']}', VpsUser.fromJson(j['user'] as Map));
}

class VpsSession {
  final Uri base;
  VpsUser user;
  String _refresh;
  String? _access;
  DateTime _accessUntil = DateTime.fromMillisecondsSinceEpoch(0);
  Future<String>? _refreshing;
  final http.Client _http;

  /// Вызывается после каждой ротации refresh-токена: его надо сохранить, старый больше не работает
  void Function(VpsCredentials)? onCredentials;

  /// Сервер отозвал сессию (сменили пароль, отключили аккаунт): нужен повторный вход
  void Function()? onSignedOut;

  VpsSession._(this.base, this.user, this._refresh, this._http);

  /// Для хранилища на Google Диске ([GdriveSession]): то же самое, но без сервера Cavey
  VpsSession.raw(this.base, this.user, this._refresh, this._http);

  http.Client get client => _http;

  /// Соединение живёт между треками: новое (TCP и TLS) добавляет к старту до полусекунды, а стандартные 15 с короче паузы между нажатиями
  static http.Client newClient() => IOClient(HttpClient()..idleTimeout = const Duration(minutes: 3));

  /// Размер и версия файла в хранилище, если они известны без запроса
  (int, int)? known(String id) => null;

  VpsCredentials get credentials => VpsCredentials(base.toString(), _refresh, user);

  static Uri normalizeServer(String input) {
    var s = input.trim();
    if (!s.contains('://')) s = 'https://$s';
    final u = Uri.parse(s);
    final local = u.host == '127.0.0.1' || u.host == 'localhost';
    if (u.host.isEmpty || (u.scheme != 'https' && !(local && u.scheme == 'http'))) {
      // Только HTTPS: пароль и токены не должны идти открытым текстом. Исключение — SSH-туннель на localhost.
      throw const FormatException('Адрес сервера должен начинаться с https://');
    }
    return u.replace(path: u.path.endsWith('/') ? u.path.substring(0, u.path.length - 1) : u.path, query: null, fragment: null);
  }

  static Future<VpsSession> resume(VpsCredentials c, {http.Client? client}) async => GdriveSession.isGateway(c.server)
      ? GdriveSession(normalizeServer(c.server), c.user, c.refreshToken, client ?? newClient())
      : VpsSession._(normalizeServer(c.server), c.user, c.refreshToken, client ?? http.Client());

  static Future<VpsSession> _login(String server, String path, Map<String, String> body, {http.Client? client}) async {
    final base = normalizeServer(server);
    final c = client ?? http.Client();
    final http.Response res;
    try {
      res = await c
          .post(base.replace(path: '${base.path}$path'), headers: {'Content-Type': 'application/json'}, body: jsonEncode(body))
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw DriveException(408, 'Сервер Cavey не ответил вовремя');
    } on SocketException catch (e) {
      throw DriveException(503, 'Нет связи с сервером Cavey: ${e.message}', offline: true);
    }
    if (res.statusCode != 200) throw DriveException(res.statusCode, _loginError(res));
    final s = VpsSession._(base, VpsUser.fromJson({}), '', c)..accept(jsonDecode(res.body) as Map);
    return s;
  }

  static String _loginError(http.Response res) => describe(_code(res)) ?? 'Сервер Cavey ответил ${res.statusCode}';

  /// Понятное объяснение кода ошибки сервера или шлюза; null — код незнакомый
  static String? describe(String code) {
    switch (code) {
      case 'invalid_credentials':
        return 'Неверный логин или пароль';
      case 'wrong_password':
        return 'Прежний пароль не подошёл';
      case 'rate_limited':
        return 'Слишком много попыток. Подождите минуту';
      case 'account_not_found':
        return 'На сервере нет аккаунта с этой почтой Google. Войдите по ссылке-приглашению';
      case 'invalid_invite':
        return 'Приглашение устарело, отозвано или уже использовано. Попросите новую ссылку';
      case 'username_taken':
        return 'Такой логин уже занят';
      case 'invalid_username':
        return 'Логин: 3–48 символов, латиница, цифры, точка, дефис, подчёркивание';
      case 'weak_password':
        return 'Пароль должен быть не короче 12 символов';
      case 'invalid_google_token':
        return 'Google не подтвердил вход. Попробуйте ещё раз';
      case 'google_disabled':
        return 'На этом сервере вход через Google не настроен';
      case 'invalid_pairing':
        return 'QR-код устарел или уже использован. Покажите новый';
      case 'not_found':
        return 'File not found';
      case 'forbidden':
        return 'Удалить или убрать в корзину файл может только тот, кто его загрузил, или владелец библиотеки';
      case 'storage_quota_exceeded':
        return 'В хранилище Cavey закончилось место';
      case 'invalid_session':
        return 'Вход в Cavey закончился — войдите заново';
      case 'changed':
        return 'Файл только что изменил кто-то ещё';
      case 'not_configured':
      case 'read_token_failed':
        return 'Хранилище Cavey ещё не настроено владельцем';
      default:
        return null;
    }
  }

  static String _code(http.Response res) {
    try {
      return '${(jsonDecode(res.body) as Map)['error'] ?? ''}';
    } catch (_) {
      return '';
    }
  }

  static Future<VpsSession> loginPassword(String server, String identifier, String password) =>
      GdriveSession.isGateway(server)
          ? passwordProof(identifier, password).then((p) => GdriveSession.login(server, {'a': 'login', 'username': identifier, 'proof': p}))
          : _login(server, '/v1/auth/login', {'identifier': identifier, 'password': password});

  /// [idToken] — ID-токен Google (scope openid email). Доступа к Диску сервер не получает
  static Future<VpsSession> loginGoogle(String server, String idToken, {String? invite}) =>
      GdriveSession.isGateway(server)
          ? GdriveSession.login(server, {'a': 'google', 'idToken': idToken, if (invite != null) 'invite': invite})
          : _login(server, '/v1/auth/google', {'idToken': idToken, if (invite != null) 'invite': invite});

  /// Регистрация логином и паролем по приглашению (для тех, у кого нет Google)
  static Future<VpsSession> register(String server, String invite, String username, String password, String name) async {
    if (!GdriveSession.isGateway(server)) {
      return _login(server, '/v1/auth/register', {'invite': invite, 'username': username, 'password': password, 'name': name});
    }
    // Длину проверяем здесь: сам пароль до шлюза не доходит
    if (password.length < 12) throw DriveException(400, describe('weak_password')!);
    return GdriveSession.login(
        server, {'a': 'register', 'invite': invite, 'username': username, 'proof': await passwordProof(username, password), 'name': name});
  }

  static Future<VpsSession> loginPairing(String server, String code) =>
      GdriveSession.isGateway(server)
          ? GdriveSession.login(server, {'a': 'pair', 'code': code})
          : _login(server, '/v1/auth/pair', {'code': code});

  void accept(Map j) {
    _access = '${j['accessToken']}';
    _refresh = '${j['refreshToken']}';
    final expires = (j['expiresIn'] as num?)?.toInt() ?? 900;
    _accessUntil = DateTime.now().add(Duration(seconds: max(60, expires - 60)));
    if (j['user'] is Map) user = VpsUser.fromJson(j['user'] as Map);
    onCredentials?.call(credentials);
  }

  Future<String> token({bool force = false}) {
    if (!force && _access != null && DateTime.now().isBefore(_accessUntil)) return Future.value(_access);
    return _refreshing ??= _doRefresh().whenComplete(() => _refreshing = null);
  }

  Future<String> _doRefresh() async {
    final Map j;
    try {
      j = await refreshRequest(_refresh);
    } on DriveException catch (e) {
      if (e.status == 401) onSignedOut?.call();
      rethrow;
    }
    accept(j);
    return _access!;
  }

  Future<Map> refreshRequest(String refreshToken) async {
    final http.Response res;
    try {
      res = await _http
          .post(url('/v1/auth/refresh'), headers: {'Content-Type': 'application/json'}, body: jsonEncode({'refreshToken': refreshToken}))
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw DriveException(408, 'Сервер Cavey не ответил вовремя');
    } on SocketException catch (e) {
      throw DriveException(503, 'Нет связи с сервером Cavey: ${e.message}', offline: true);
    }
    if (res.statusCode == 401) throw DriveException(401, 'Сессия на сервере Cavey закончилась — войдите заново');
    if (res.statusCode != 200) throw DriveException(res.statusCode, 'Сервер Cavey не обновил сессию (${res.statusCode})');
    return jsonDecode(res.body) as Map;
  }

  Uri url(String path, [Map<String, String>? query]) =>
      base.replace(path: '${base.path}$path', queryParameters: (query == null || query.isEmpty) ? null : query);

  static bool _retryable(Object e) =>
      e is SocketException || e is http.ClientException || e is HttpException || e is TimeoutException;

  /// Один запрос без повторов: зависшее соединение обрывается, а не возвращается в пул
  Future<http.Response> exchange(String method, Uri uri, Map<String, String> headers, List<int>? body,
      {required Duration timeout, Duration? firstByte}) async {
    final abort = Completer<void>();
    void cancel() {
      if (!abort.isCompleted) abort.complete();
    }

    final req = http.AbortableRequest(method, uri, abortTrigger: abort.future)
      ..followRedirects = method == 'GET'
      ..headers.addAll(headers);
    if (body != null) req.bodyBytes = body;
    final streamed = await _http.send(req).timeout(firstByte ?? timeout, onTimeout: () {
      cancel();
      throw TimeoutException('Хранилище не начало отвечать', firstByte ?? timeout);
    });
    Stream<List<int>> data = streamed.stream;
    if (firstByte != null) {
      data = data.timeout(firstByte, onTimeout: (sink) {
        cancel();
        sink.addError(TimeoutException('Ответ хранилища замер', firstByte));
        sink.close();
      });
    }
    final bytes = await http.ByteStream(data).toBytes().timeout(timeout, onTimeout: () {
      cancel();
      throw TimeoutException('Ответ хранилища оборвался', timeout);
    });
    return http.Response.bytes(bytes, streamed.statusCode,
        request: streamed.request,
        headers: streamed.headers,
        isRedirect: streamed.isRedirect,
        persistentConnection: streamed.persistentConnection,
        reasonPhrase: streamed.reasonPhrase);
  }

  /// Запрос к API. GET повторяется при обрыве и 5xx; изменяющие запросы — только при 401 (после обновления токена).
  /// [firstByte] — сколько ждать заголовков ответа. Запрос, попавший в «мёртвое» соединение из пула
  /// (сон, смена сети), иначе висит весь [timeout]: при старте трека mpv сдаётся через 30 с раньше,
  /// чем мы успели бы повторить. Зависший запрос обрываем — сокет не вернётся в пул — и сразу повторяем.
  /// С [firstByte] то же правило и для тела ответа: данные не шли дольше [firstByte] — обрыв и повтор.
  /// Так ведёт себя «заморозка» зарубежных хостингов у части провайдеров РФ: первые килобайты приходят,
  /// потом соединение молча замирает. Замирает не каждое — новое соединение обычно проходит
  Future<http.Response> send(String method, String path,
      {Map<String, String>? query,
      Map<String, String>? headers,
      List<int>? body,
      Duration timeout = const Duration(seconds: 60),
      Duration? firstByte}) async {
    final reading = method == 'GET' || method == 'HEAD';
    final attempts = reading ? 5 : 2;
    var refreshed = false;
    for (var attempt = 0;; attempt++) {
      http.Response res;
      try {
        res = await exchange(method, url(path, query),
            {'Authorization': 'Bearer ${await token(force: refreshed)}', ...?headers}, body,
            timeout: timeout, firstByte: firstByte);
      } catch (e) {
        if (reading && _retryable(e) && attempt + 1 < attempts) {
          await Future<void>.delayed(DriveApi.retryDelay(attempt));
          continue;
        }
        if (e is TimeoutException) throw DriveException(408, 'Сервер Cavey не ответил вовремя');
        if (_retryable(e)) throw DriveException(503, 'Нет связи с сервером Cavey: $e', offline: e is SocketException);
        rethrow;
      }
      if (res.statusCode == 401 && !refreshed) {
        refreshed = true;
        continue;
      }
      if (reading && (res.statusCode == 429 || res.statusCode >= 500) && attempt + 1 < attempts) {
        await Future<void>.delayed(DriveApi.retryDelay(attempt));
        continue;
      }
      if (res.statusCode >= 400) throw DriveException(res.statusCode, _apiError(res));
      return res;
    }
  }

  static String _apiError(http.Response res) {
    switch (_code(res)) {
      case 'not_found':
        return 'File not found';
      case 'forbidden':
        return 'Удалить или убрать в корзину файл может только тот, кто его загрузил, или владелец библиотеки';
      case 'storage_quota_exceeded':
        return 'На сервере Cavey закончилось место';
      case 'invalid_session':
        return 'Сессия на сервере Cavey закончилась — войдите заново';
      case '':
        return 'HTTP ${res.statusCode}';
      default:
        return _code(res);
    }
  }

  Future<Map<String, dynamic>> getJson(String path, [Map<String, String>? query]) async =>
      (jsonDecode((await send('GET', path, query: query)).body) as Map).cast<String, dynamic>();

  Future<Map<String, dynamic>> sendJson(String method, String path, Object body) async {
    final res = await send(method, path, headers: {'Content-Type': 'application/json'}, body: utf8.encode(jsonEncode(body)));
    return res.body.isEmpty ? <String, dynamic>{} : (jsonDecode(res.body) as Map).cast<String, dynamic>();
  }

  /// Одноразовый код для QR (10 минут). Сам ключ библиотеки в QR добавляет приложение — на сервер он не уходит
  Future<String> createPairing() async => '${(await sendJson('POST', '/v1/pairings', const {}))['code']}';

  Future<void> logout() async {
    try {
      await _http
          .post(url('/v1/auth/logout'),
              headers: {'Content-Type': 'application/json', if (_access != null) 'Authorization': 'Bearer $_access'},
              body: jsonEncode({'refreshToken': _refresh}))
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      // Выход локально всё равно произойдёт
    }
  }
}
