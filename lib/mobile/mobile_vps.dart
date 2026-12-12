// Режим сервера Cavey на Android: защищённое хранилище (Android Keystore) и вход Google только для подтверждения почты.

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'dart:convert';

import 'package:google_sign_in/google_sign_in.dart';

import '../core/auth.dart';
import '../core/cloud/vps_accounts.dart';
import 'mobile_auth.dart';

/// Секреты в Android Keystore (ключ библиотеки и refresh-токен сервера)
class AndroidSecrets implements SecretStore {
  static const _s = FlutterSecureStorage();

  @override
  Future<Map<String, dynamic>?> read(String name) async {
    final v = await _s.read(key: name);
    if (v == null) return null;
    return Map<String, dynamic>.from(jsonDecode(v) as Map);
  }

  @override
  Future<void> write(String name, Map<String, dynamic> value) => _s.write(key: name, value: jsonEncode(value));

  @override
  Future<void> delete(String name) => _s.delete(key: name);
}

/// ID-токен Google: браузерный вход Android-клиента (aud = Android Client ID) или Google Play (aud = Web Client ID). Доступа к Диску не запрашивает
Future<String> mobileGoogleIdToken() async {
  if (mobileAndroidClientId.isNotEmpty) return mobileBrowserIdToken();
  if (mobileWebClientId.isEmpty) throw AuthException('Не задан GOOGLE_WEB_CLIENT_ID при сборке APK');
  final g = GoogleSignIn.instance;
  await g.initialize(serverClientId: mobileWebClientId);
  final user = await g.authenticate(scopeHint: const ['email']);
  final token = user.authentication.idToken;
  if (token == null || token.isEmpty) throw AuthException('Google не вернул подтверждение входа');
  return token;
}
