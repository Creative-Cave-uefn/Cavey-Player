// Аккаунт на сервере Cavey вместо Google-аккаунтов с доступом к Диску.
// Для остальной программы это тот же AccountManager с одним аккаунтом:
// почта (или логин) пользователя сервера, «основной» и с доступом ко всем папкам.
//
// Секреты (refresh-токен сервера и ключ библиотеки) хранятся только защищёнными:
// Windows — DPAPI текущего пользователя, Android — Keystore (через SecretStore).

import 'dart:convert';
import 'dart:io';

import '../auth.dart';
import '../store.dart';
import '../vps/windows_vault.dart';
import 'gdrive_session.dart';
import 'vps_session.dart';
import 'vps_vault.dart';

/// Сервер на VPS, с которого библиотека переехала на Google Диск
const _retiredServer = 'server.caveyplayer.pp.ua';

/// Выбирает хранилище при запуске: [built] — адрес, вшитый в сборку. Кто работал с сервером на VPS,
/// переходит на шлюз сам; чужой адрес, введённый вручную, не трогаем
void selectStorage(Settings settings, String built) {
  if (built.isEmpty) return;
  final moved = GdriveSession.isGateway(built) && Uri.tryParse(settings.vpsServer)?.host == _retiredServer;
  if (settings.vpsServer.isNotEmpty && !moved) return;
  settings
    ..backend = 'vps'
    ..vpsServer = built;
  if (moved) settings.view['storage.moved'] = '1';
}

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

/// Ссылка-приглашение: https://<сервер>/i/<код>#k=<ключ библиотеки>.
/// Часть после «#» браузер на сервер не отправляет, поэтому ключ серверу не виден.
class VpsInvite {
  final String server;
  final String token;
  final String key;
  const VpsInvite(this.server, this.token, this.key);

  String get link => GdriveSession.isGateway(server) ? '$server?i=$token#k=$key' : '$server/i/$token#k=$key';

  static VpsInvite? parse(String text) {
    var t = text.trim();
    try {
      // caveyplayer://invite?u=<ссылка> — так страница приглашения открывает приложение
      if (t.startsWith('caveyplayer://invite')) t = Uri.parse(t).queryParameters['u'] ?? '';
      final u = Uri.parse(t);
      final segs = u.pathSegments;
      final key = u.fragment.startsWith('k=') ? u.fragment.substring(2).toLowerCase() : '';
      final gateway = u.replace(query: '', fragment: '').toString().replaceAll(RegExp(r'[?#]+$'), '');
      if (GdriveSession.isGateway(gateway)) {
        final token = u.queryParameters['i'] ?? '';
        final hex = RegExp(r'^[0-9a-f]{64}$');
        return hex.hasMatch(token) && hex.hasMatch(key) ? VpsInvite(gateway, token, key) : null;
      }
      if (segs.length < 2 || segs[segs.length - 2] != 'i') return null;
      final token = segs.last.toLowerCase();
      final hex = RegExp(r'^[0-9a-f]{64}$');
      if (!hex.hasMatch(token) || !hex.hasMatch(key)) return null;
      final base = u.replace(pathSegments: segs.sublist(0, segs.length - 2), fragment: '', query: '').toString();
      final server = base.replaceAll(RegExp(r'[#?]+$'), '').replaceAll(RegExp(r'/+$'), '');
      VpsSession.normalizeServer(server);
      return VpsInvite(server, token, key);
    } catch (_) {
      return null;
    }
  }
}

/// Действующее приглашение (для списка у администратора; сам код сервер больше не показывает)
class VpsInviteInfo {
  final String id;
  final int usesLeft;
  final DateTime expires;
  final String email;
  VpsInviteInfo(this.id, this.usesLeft, this.expires, this.email);
}

/// Участник библиотеки (для списка у владельца и модераторов)
class VpsMember {
  final VpsUser user;
  final bool disabled;
  VpsMember(this.user, this.disabled);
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

  /// Ключ библиотеки уже есть на этом устройстве: для повторного входа вводить его не нужно
  String? get savedKey => vault?.rootHex;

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
    var c = VpsCredentials.fromJson(creds);
    // Библиотека переехала с VPS: вход перенесён вместе с ней, меняется только адрес
    if (Uri.tryParse(c.server)?.host == _retiredServer && GdriveSession.isGateway(settings.vpsServer)) {
      c = VpsCredentials(settings.vpsServer, c.refreshToken, c.user);
    }
    _attach(await VpsSession.resume(c));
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

  /// Вход по ссылке-приглашению через Google: существующий аккаунт просто входит, новый создаётся
  Future<void> signInGoogleInvite(VpsInvite inv) async {
    final platform = googleIdToken;
    final String id;
    if (platform != null) {
      id = await platform();
    } else {
      final tok = await browserGrant(scopeList: const ['openid', 'email'], offline: false);
      id = '${tok['id_token'] ?? ''}';
      if (id.isEmpty) throw AuthException('Google не вернул подтверждение входа');
    }
    await _finish(await VpsSession.loginGoogle(inv.server, id, invite: inv.token), inv.key);
  }

  /// Регистрация логином и паролем по приглашению
  Future<void> registerInvite(VpsInvite inv, String username, String password, String name) async =>
      _finish(await VpsSession.register(inv.server, inv.token, username, password, name), inv.key);

  /// Новая ссылка-приглашение (только администратор): по умолчанию 20 входов, 14 дней
  Future<VpsInvite> createInvite({int uses = 20, int days = 14, String? email}) async {
    final s = session, v = vault;
    if (s == null || v == null) throw AuthException('Сначала войдите на этом устройстве');
    final j = await s.sendJson('POST', '/v1/invites', {'uses': uses, 'days': days, if (email != null) 'email': email});
    return VpsInvite(s.base.toString().replaceAll(RegExp(r'/+$'), ''), '${j['token']}', v.rootHex);
  }

  Future<List<VpsInviteInfo>> listInvites() async {
    final s = session;
    if (s == null) return const [];
    final j = await s.getJson('/v1/invites');
    return [
      for (final i in (j['invites'] as List? ?? const []))
        VpsInviteInfo('${(i as Map)['id']}', (i['usesLeft'] as num).toInt(),
            DateTime.fromMillisecondsSinceEpoch((i['expires'] as num).toInt() * 1000), '${i['email'] ?? ''}')
    ];
  }

  Future<void> revokeInvite(String id) async => session?.send('DELETE', '/v1/invites/$id');

  /// Пароль Cavey — для аккаунтов без Google. Созданные через Google входят только через него
  bool get canSetPassword => session is GdriveSession && (hasPassword || session!.user.email.isEmpty);
  bool get hasPassword => session?.user.password ?? false;
  Future<void> setPassword(String password, {String? old}) async {
    await (session! as GdriveSession).setPassword(password, old: old);
    notifyListeners();
  }

  /// Управление участниками и снос есть только у хранилища на Google Диске
  bool get canModerate => session is GdriveSession && session!.user.isAdmin;

  /// Можно ли менять этого участника: владельца и себя нельзя, модератора — только владельцу
  bool canChange(VpsUser u) {
    final me = session?.user;
    return me != null && me.isAdmin && u.role != 'owner' && u.id != me.id && (me.role == 'owner' || u.role != 'admin');
  }

  Future<List<VpsMember>> listMembers() async => [
        for (final m in (await session!.getJson('/v1/members'))['members'] as List)
          VpsMember(VpsUser.fromJson(m as Map), m['disabled'] == true)
      ];

  Future<void> setMember(String id, {bool? disabled, String? role}) => session!
      .sendJson('PATCH', '/v1/members/$id', {if (disabled != null) 'disabled': disabled, if (role != null) 'role': role});

  Future<void> removeMember(String id) => session!.send('DELETE', '/v1/members/$id');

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
