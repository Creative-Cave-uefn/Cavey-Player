// Ключи библиотеки на устройстве и шифрование всего, что уходит на сервер Cavey.
//
// Один случайный 256-битный ключ библиотеки (root) на всю компанию. Из него выводятся:
// - ключи содержимого файлов — формат v2 (lib/core/vps/e2ee.dart), привязан к ID файла;
// - ключ метаданных: имя, тип, md5, свойства Cavey, исходный владелец на Диске;
// - ключ тегов имён: HMAC от имени, чтобы сервер мог найти «library.json» или файл по имени,
//   не зная самого имени.
// Сервер получает только ID, тег, шифротекст метаданных и шифротекст содержимого.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../vps/e2ee.dart';

/// Формат метаданных: версия (1 байт) ‖ nonce (12) ‖ шифротекст ‖ тег (16). AAD — «cavey/meta/v1/» + ID файла.
const _metaVersion = 1;

class VpsVault {
  final Uint8List root;
  final SecretKey _metaKey;
  final SecretKey _tagKey;
  final _gcm = AesGcm.with256bits();

  VpsVault._(this.root, this._metaKey, this._tagKey);

  static Future<VpsVault> open(Uint8List root) async {
    if (root.length != 32) throw const FormatException('Ключ библиотеки должен быть 256-битным');
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    Future<SecretKey> derive(String info) =>
        // Соль — 32 нулевых байта: по RFC 5869 это то же, что пустая соль (так делает и Go).
        hkdf.deriveKey(secretKey: SecretKey(root), nonce: List<int>.filled(32, 0), info: utf8.encode(info));
    return VpsVault._(Uint8List.fromList(root), await derive('cavey/v2/meta'), await derive('cavey/v2/name-tag'));
  }

  static Future<VpsVault> fromHex(String hex) => open(rootFromHex(hex));

  String get rootHex => hexBytes(root);

  /// Тема ntfy для джема: от ключа, а не от ID папки — администратор сервера видит ID, но не ключ
  Future<String> ntfyTopic(String hubFolderId) async => 'cavey-${(await nameTag('ntfy/v2/$hubFolderId'))}';

  /// Сообщение джема: тот же формат, что у метаданных, привязан к теме
  Future<String> sealNtfy(String topic, Map<String, dynamic> message) => sealMeta('ntfy:$topic', message);

  Future<Map<String, dynamic>?> openNtfy(String topic, String body) async {
    try {
      return await openMeta('ntfy:$topic', body);
    } catch (_) {
      return null;
    }
  }

  /// Тег имени для поиска на сервере: первые 16 байт HMAC-SHA256, в hex
  Future<String> nameTag(String name) async {
    final mac = await Hmac.sha256().calculateMac(utf8.encode(name), secretKey: _tagKey);
    return hexBytes(mac.bytes.sublist(0, 16));
  }

  Future<String> sealMeta(String id, Map<String, dynamic> meta) async {
    final nonce = randomBytes(12);
    final box = await _gcm.encrypt(utf8.encode(jsonEncode(meta)),
        secretKey: _metaKey, nonce: nonce, aad: utf8.encode('cavey/meta/v1/$id'));
    return base64.encode([_metaVersion, ...nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  /// Расшифровывает метаданные файла [id]. Подмена чужими метаданными (от другого ID) не пройдёт проверку.
  Future<Map<String, dynamic>> openMeta(String id, String sealed) async {
    final raw = base64.decode(sealed);
    if (raw.length < 1 + 12 + 16 || raw[0] != _metaVersion) throw const FormatException('Неизвестный формат метаданных');
    final box = SecretBox(raw.sublist(13, raw.length - 16), nonce: raw.sublist(1, 13), mac: Mac(raw.sublist(raw.length - 16)));
    final clear = await _gcm.decrypt(box, secretKey: _metaKey, aad: utf8.encode('cavey/meta/v1/$id'));
    return (jsonDecode(utf8.decode(clear)) as Map).cast<String, dynamic>();
  }

  /// Шифрует содержимое файла [id]. Пустое содержимое не шифруется: на сервере у файла просто нет данных.
  Future<Uint8List> sealContent(String id, List<int> plain) async =>
      plain.isEmpty ? Uint8List(0) : sealBytes(root, id, Uint8List.fromList(plain));

  Future<Uint8List> openContent(String id, Uint8List cipher) async {
    if (cipher.isEmpty) return Uint8List(0);
    return (await V2Reader.bytes(root, id, cipher)).all(maxBytes: 1 << 31);
  }
}

/// Размер исходных данных по размеру шифротекста v2
int plainSizeOf(int stored) {
  if (stored <= 0) return 0;
  final chunks = ((stored - v2HeaderSize) + v2ChunkSize + v2TagSize - 1) ~/ (v2ChunkSize + v2TagSize);
  return stored - v2HeaderSize - chunks * v2TagSize;
}

/// Новый ID файла в стиле Диска: 33 символа URL-safe base64, с префиксом «v» (не пересечётся с ID Диска)
String newVpsFileId() {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  final r = Random.secure();
  return 'v${List.generate(32, (_) => alphabet[r.nextInt(64)]).join()}';
}
