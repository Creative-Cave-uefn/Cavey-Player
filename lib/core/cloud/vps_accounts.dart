// Аккаунт на сервере Cavey вместо Google-аккаунтов с доступом к Диску.
// Для остальной программы это тот же AccountManager с одним аккаунтом:
// почта (или логин) пользователя сервера, «основной» и с доступом ко всем папкам.
//
// Секреты (refresh-токен сервера и ключ библиотеки) хранятся только защищёнными:
// Windows — DPAPI текущего пользователя, Android — Keystore (через SecretStore).

import 'dart:convert';
import 'dart:io';

import '../auth.dart';
import '../vps/windows_vault.dart';
import 'vps_session.dart';
import 'vps_vault.dart';

/// Защищённое хранилище маленьких секретов этого устройства
abstract class SecretStore {
  Future<Map<String, dynamic>?> read(String name);
  Future<void> write(String name, Map<String, dynamic> value);
  Future<void> delete(String name);

  /// Хранилище по умолчанию для платформы. Открытого запасного варианта нет намеренно.
  static SecretStore platform(Directory dir) {
    if (Platform.isWindows) return _WindowsSecrets(WindowsVault(dir));
    throw UnsupportedError('Защищённое хранилище для этой платформы задаётся при запуске');
  }
}

class _WindowsSecrets implements SecretStore {
  final WindowsVault v;
  _WindowsSecrets(this.v);
  @override
  Future<Map<String, dynamic>?> read(String name) => v.read(name);
  @override
  Future<void> write(String name, Map<String, dynamic> value) => v.write(name, value);
  @override
  Future<void> delete(String name) => v.delete(name);
}

/// Что лежит в QR-коде привязки: адрес сервера, одноразовый код входа и ключ библиотеки
class VpsPairing {
  final String server;
  final String code;
  final String key;
  const VpsPairing(this.server, this.code, this.key);

  static const _prefix = 'caveypair:';

  String encode() => _prefix + base64Url.encode(utf8.encode(jsonEncode({'s': server, 'c': code, 'k': key}))).replaceAll('=', '');

  static VpsPairing? decode(String text) {
    final t = text.trim();
    if (!t.startsWith(_prefix)) return null;
    try {
      var b = t.substring(_prefix.length);
      b += '=' * ((4 - b.length % 4) % 4);
      final j = jsonDecode(utf8.decode(base64Url.decode(b))) as Map;
      final p = VpsPairing('${j['s']}', '${j['c']}', '${j['k']}');
      if (p.server.isEmpty || p.code.length < 32 || p.key.length != 64) return null;
      return p;
    } catch (_) {
      return null;
    }
  }
}

class VpsAccountManager extends AccountManager {
  static const _secretName = 'vps-account';
  final SecretStore secrets;

  VpsSession? session;
  VpsVault? vault;

  /// Сервер отозвал вход (сменили пароль, отключили аккаунт)
  bool signedOut = false;

  /// Платформенный вход Google (Android): возвращает ID-токен. На ПК — браузер компьютера
  final Future<String> Function()? googleIdToken;

  VpsAccountManager(super.store, super.settings, this.secrets, {this.googleIdToken});

  bool get ready => session != null && vault != null;

  @override
  bool get configured => true;

  @override
  Future<void> load() async {
    final j = await secrets.read(_secretName);
    if (j == null) return;
    final key = '${j['key'] ?? ''}';
    final creds = j['creds'];
    if (key.length != 64 || creds is! Map) return;
    vault = await VpsVault.fromHex(key);
    _attach(await VpsSession.resume(VpsCredentials.fromJson(creds)));
  }

  void _attach(VpsSession s) {
    session = s;
    signedOut = false;
    s.onCredentials = (_) => _persist();
    s.onSignedOut = () {
      signedOut = true;
      for (final a in accounts) {
        a.needsSignIn = true;
      }
      notifyListeners();
    };
    accounts
      ..clear()
      ..add(Account(email: s.user.identity, name: s.user.name.isNotEmpty ? s.user.name : s.user.username, refreshToken: ''));
    settings.primaryEmail = s.user.identity;
  }

  Future<void> _persist() async {
    final s = session, v = vault;
    if (s == null || v == null) return;
    await secrets.write(_secretName, {'creds': s.credentials.toJson(), 'key': v.rootHex});
  }

  Future<void> _finish(VpsSession s, String keyHex) async {
    final v = await VpsVault.fromHex(keyHex);
    vault = v;
    _attach(s);
    await _persist();
    notifyListeners();
  }

  /// Вход логином и паролем. [keyHex] — ключ библиотеки (из QR, файла или другого устройства)
  Future<void> signInPassword(String server, String login, String password, String keyHex) async =>
      _finish(await VpsSession.loginPassword(server, login, password), keyHex);

  /// Вход через Google: [idToken] получен со scope openid email, доступа к Диску нет
  Future<void> signInGoogle(String server, String idToken, String keyHex) async =>
      _finish(await VpsSession.loginGoogle(server, idToken), keyHex);

  /// Вход через Google в браузере компьютера: Google подтверждает только почту (openid email),
  /// приложение получает ID-токен и передаёт его серверу Cavey
  Future<void> signInGoogleBrowser(String server, String keyHex) async {
    final platform = googleIdToken;
    if (platform != null) return signInGoogle(server, await platform(), keyHex);
    final tok = await browserGrant(scopeList: const ['openid', 'email'], offline: false);
    final id = '${tok['id_token'] ?? ''}';
    if (id.isEmpty) throw AuthException('Google не вернул подтверждение входа');
    await signInGoogle(server, id, keyHex);
  }

  /// Привязка по QR с уже вошедшего устройства: и вход, и ключ сразу
  Future<void> signInPairing(VpsPairing p) async => _finish(await VpsSession.loginPairing(p.server, p.code), p.key);

  /// QR для нового устройства (действует 10 минут, один раз)
  Future<VpsPairing> createPairing() async {
    final s = session, v = vault;
    if (s == null || v == null) throw AuthException('Сначала войдите на этом устройстве');
    return VpsPairing(s.base.toString(), await s.createPairing(), v.rootHex);
  }

  @override
  Future<Account> signIn({String? loginHint}) =>
      Future.error(AuthException('Вход на сервер Cavey — через экран входа (логин, Google или QR)'));

  @override
  Future<String> token(String email, {bool force = false}) {
    final s = session;
    if (s == null) return Future.error(AuthException('Войдите на сервер Cavey'));
    return s.token(force: force);
  }

  @override
  Future<void> remove(String email) async {
    await session?.logout();
    session = null;
    vault = null;
    accounts.clear();
    settings.primaryEmail = null;
    await secrets.delete(_secretName);
    notifyListeners();
  }
}
