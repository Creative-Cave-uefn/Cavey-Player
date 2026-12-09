/// Transport for the self-hosted server. Not yet wired into AppServices.
/// Sessions deliberately remain in memory until platform secure-store integration.
library;
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

class CaveyVpsException implements Exception {
  final int status;
  final String code;
  const CaveyVpsException(this.status, this.code);
  @override
  String toString() => 'Cavey server ($status): $code';
}

class CaveyVpsSession {
  final String accessToken, refreshToken;
  final Map<String, dynamic> user;
  final DateTime expiresAt;
  CaveyVpsSession(this.accessToken, this.refreshToken, this.user, {int expiresIn = 900})
      : expiresAt = DateTime.now().add(Duration(seconds: expiresIn));
  factory CaveyVpsSession.fromJson(Map<String, dynamic> json) =>
      CaveyVpsSession(json['accessToken'] as String,
          json['refreshToken'] as String, Map<String, dynamic>.from(json['user'] as Map),
          expiresIn: (json['expiresIn'] as num?)?.toInt() ?? 900);
}

class CaveyVpsApi {
  final Uri origin;
  final http.Client _client;
  CaveyVpsSession? _session;
  Future<CaveyVpsSession>? _refreshing;
  int _generation = 0;
  CaveyVpsApi(Uri server, {http.Client? client})
      : origin = _validate(server), _client = client ?? http.Client();

  static Uri _validate(Uri u) {
    if (u.scheme != 'https' || u.host.isEmpty || u.userInfo.isNotEmpty ||
        (u.path.isNotEmpty && u.path != '/') || u.hasQuery || u.hasFragment) {
      throw ArgumentError('An HTTPS server origin is required');
    }
    return u.replace(path: '');
  }
  CaveyVpsSession? get session => _session;
  Uri _uri(String path, [Map<String, String>? q]) =>
      origin.replace(path: path, queryParameters: q);
  Uri mediaUri(String id) {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,256}$').hasMatch(id)) {
      throw ArgumentError('Invalid object ID');
    }
    return _uri('/v1/media/$id');
  }

  Future<Map<String, dynamic>> _json(String method, Uri uri,
      {Map<String, dynamic>? body, String? token}) async {
    final req = http.Request(method, uri)..followRedirects = false;
    req.headers['Accept'] = 'application/json';
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final res = await (() async => http.Response.fromStream(await _client.send(req)))()
        .timeout(const Duration(seconds: 30));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String code = 'request_failed';
      try {
        final j = jsonDecode(res.body);
        if (j is Map && j['error'] is String) code = j['error'] as String;
      } catch (_) {}
      throw CaveyVpsException(res.statusCode, code);
    }
    if (res.body.isEmpty) return {};
    return Map<String, dynamic>.from(jsonDecode(utf8.decode(res.bodyBytes)) as Map);
  }

  /// Email or username, both use the same local password authentication endpoint.
  Future<CaveyVpsSession> login(String identifier, String password) async {
    final generation = ++_generation;
    _session = null;
    _refreshing = null;
    final result = CaveyVpsSession.fromJson(await _json('POST', _uri('/v1/auth/login'),
        body: {'identifier': identifier, 'password': password}));
    if (generation != _generation) throw const CaveyVpsException(401, 'session_changed');
    return _session = result;
  }

  Future<CaveyVpsSession> _refresh() {
    final old = _session;
    if (old == null) return Future.error(const CaveyVpsException(401, 'invalid_session'));
    final generation = _generation;
    return _refreshing ??= () async {
      try {
        final next = CaveyVpsSession.fromJson(await _json('POST', _uri('/v1/auth/refresh'),
            body: {'refreshToken': old.refreshToken}));
        if (generation != _generation) throw const CaveyVpsException(401, 'session_changed');
        return _session = next;
      } on CaveyVpsException catch (e) {
        if (generation == _generation && e.status == 401) _session = null;
        rethrow;
      } finally {
        if (generation == _generation) _refreshing = null;
      }
    }();
  }

  Future<Map<String, dynamic>> request(String method, String path,
      {Map<String, dynamic>? body, Map<String, String>? query}) async {
    if (!path.startsWith('/v1/')) throw ArgumentError('Only Cavey API paths are allowed');
    final old = _session;
    if (old == null) throw const CaveyVpsException(401, 'invalid_session');
    final generation = _generation;
    try {
      return await _json(method, _uri(path, query), body: body, token: old.accessToken);
    } on CaveyVpsException catch (e) {
      if (e.status != 401 || generation != _generation) rethrow;
      final current = _session;
      final next = current != null && current.accessToken != old.accessToken
          ? current : await _refresh();
      if (generation != _generation) throw const CaveyVpsException(401, 'session_changed');
      return _json(method, _uri(path, query), body: body, token: next.accessToken);
    }
  }

  /// Fresh bearer for the loopback proxy or native media engine.
  Future<String> mediaToken() async {
    final current = _session;
    if (current == null) throw const CaveyVpsException(401, 'invalid_session');
    if (current.expiresAt.difference(DateTime.now()) < const Duration(minutes: 1)) {
      return (await _refresh()).accessToken;
    }
    return current.accessToken;
  }

  Future<Map<String, dynamic>> library() => request('GET', '/v1/library');
  Future<Map<String, dynamic>> changes(int after) =>
      request('GET', '/v1/changes', query: {'after': '$after'});
  Future<Map<String, dynamic>> operation(String id, Map<String, dynamic> op) =>
      request('POST', '/v1/library/ops', body: {'id': id, 'op': op});

  Future<void> logout() async {
    final old = _session;
    ++_generation;
    _session = null;
    _refreshing = null;
    if (old != null) {
      await _json('POST', _uri('/v1/auth/logout'), token: old.accessToken,
          body: {'refreshToken': old.refreshToken});
    }
  }
  void dispose() {
    ++_generation;
    _session = null;
    _refreshing = null;
    _client.close();
  }
}
