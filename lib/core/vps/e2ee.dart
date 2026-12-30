import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';

const v2HeaderSize = 36;
const v2ChunkSize = 256 * 1024;
const v2TagSize = 16;
const v2MaxSize = v2ChunkSize * 4294967296;
final _cipher = AesGcm.with256bits();
final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
final _random = Random.secure();

Uint8List randomBytes(int n) =>
    Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));
String hexBytes(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List rootFromHex(String value) {
  final s = value.trim();
  if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(s)) {
    throw const FormatException('Expected a 256-bit library key');
  }
  return Uint8List.fromList(List.generate(32, (i) => int.parse(s.substring(i * 2, i * 2 + 2), radix: 16)));
}

int storedSize(int n) => v2HeaderSize + n + ((n + v2ChunkSize - 1) ~/ v2ChunkSize) * v2TagSize;

class V2Header {
  final Uint8List raw;
  final int plainSize;
  V2Header._(this.raw, this.plainSize);
  factory V2Header.parse(Uint8List raw, int total) {
    if (raw.length != v2HeaderSize || ascii.decode(raw.sublist(0, 8), allowInvalid: true) != 'CAVEY02!') {
      throw const FormatException('Invalid ciphertext header');
    }
    final data = ByteData.sublistView(raw);
    final n = data.getUint64(12, Endian.big);
    if (data.getUint32(8, Endian.big) != v2ChunkSize ||
        n <= 0 || n > v2MaxSize || storedSize(n) != total) {
      throw const FormatException('Invalid ciphertext size');
    }
    return V2Header._(Uint8List.fromList(raw), n);
  }
  factory V2Header.create(int n) {
    if (n <= 0 || n > v2MaxSize) throw const FormatException('Invalid object size');
    final b = Uint8List(v2HeaderSize);
    b.setRange(0, 8, ascii.encode('CAVEY02!'));
    ByteData.sublistView(b)..setUint32(8, v2ChunkSize, Endian.big)..setUint64(12, n, Endian.big);
    b.setRange(20, 36, randomBytes(16));
    return V2Header._(b, n);
  }

  Future<SecretKey> key(Uint8List root, String id) {
    if (root.length != 32 || id.isEmpty || id.length > 300) {
      throw const FormatException('Invalid object key context');
    }
    return _hkdf.deriveKey(secretKey: SecretKey(root),
        nonce: raw.sublist(20), info: utf8.encode('cavey/v2/object/$id'));
  }
  Uint8List nonce(int i) {
    final b = Uint8List(12);
    ByteData.sublistView(b).setUint32(8, i, Endian.big);
    return b;
  }
  List<int> aad(int i, String id) => [...raw, ...utf8.encode(id), ...nonce(i).sublist(8)];
  int lengthAt(int i) => min(v2ChunkSize, plainSize - i * v2ChunkSize);
  int offsetAt(int i) => v2HeaderSize + i * (v2ChunkSize + v2TagSize);
  int get count => (plainSize + v2ChunkSize - 1) ~/ v2ChunkSize;
}

Future<Uint8List> _sealBlock(V2Header h, int i, String id, SecretKey key, List<int> plain) async {
  final box = await _cipher.encrypt(plain, secretKey: key, nonce: h.nonce(i), aad: h.aad(i, id));
  return Uint8List.fromList([...box.cipherText, ...box.mac.bytes]);
}
Future<Uint8List> _openBlock(V2Header h, int i, String id, SecretKey key, Uint8List ct) async {
  final n = h.lengthAt(i);
  if (ct.length != n + v2TagSize) throw const FormatException('Truncated ciphertext');
  final box = SecretBox(Uint8List.sublistView(ct, 0, n),
      nonce: h.nonce(i), mac: Mac(Uint8List.sublistView(ct, n)));
  return Uint8List.fromList(await _cipher.decrypt(box, secretKey: key, aad: h.aad(i, id)));
}

Future<Uint8List> sealBytes(Uint8List root, String id, Uint8List plain) async {
  final h = V2Header.create(plain.length);
  final key = await h.key(root, id);
  final b = BytesBuilder(copy: false)..add(h.raw);
  for (var i = 0; i < h.count; i++) {
    final start = i * v2ChunkSize;
    b.add(await _sealBlock(h, i, id, key, Uint8List.sublistView(plain, start, start + h.lengthAt(i))));
  }
  return b.takeBytes();
}

Future<void> sealFile(Uint8List root, String id, File source, File destination) async {
  final h = V2Header.create(await source.length());
  final key = await h.key(root, id);
  final input = await source.open();
  try {
    final output = await destination.open(mode: FileMode.writeOnly);
    try {
      await output.writeFrom(h.raw);
      for (var i = 0; i < h.count; i++) {
        final n = h.lengthAt(i);
        final data = await input.read(n);
        if (data.length != n) throw const FormatException('Source changed');
        await output.writeFrom(await _sealBlock(h, i, id, key, data));
      }
      if ((await input.read(1)).isNotEmpty) throw const FormatException('Source changed');
      await output.flush();
    } finally {
      await output.close();
    }
  } finally {
    await input.close();
  }
}

/// Обратно к [sealFile]: проверяет каждый кусок и пишет расшифрованный файл
Future<void> unsealFile(Uint8List root, String id, File source, File destination) async {
  final input = await source.open();
  final out = destination.openWrite();
  try {
    final reader = await V2Reader.open(root, id, await source.length(), (a, b) async {
      await input.setPosition(a);
      return input.read(b - a);
    });
    await for (final p in reader.read(0, reader.plainSize)) {
      out.add(p);
      await out.flush();
    }
  } finally {
    await out.close();
    await input.close();
  }
}

/// Шифр считает сам Dart: целый трек в главном изоляте на телефоне подвешивает интерфейс и сетевые таймеры
Future<void> sealFileInBackground(Uint8List root, String id, String source, String destination) =>
    Isolate.run(() => sealFile(root, id, File(source), File(destination)));
Future<void> unsealFileInBackground(Uint8List root, String id, String source, String destination) =>
    Isolate.run(() => unsealFile(root, id, File(source), File(destination)));

typedef CipherRange = Future<Uint8List> Function(int start, int end);
class V2Reader {
  final V2Header header;
  final String id;
  final SecretKey _key;
  final CipherRange _fetch;
  V2Reader._(this.header, this.id, this._key, this._fetch);
  int get plainSize => header.plainSize;
  final _cipherCache = <int,Uint8List>{};
  bool cacheCiphertext=false;
  /// Records already in memory: never merged into one request with those that are not
  int headChunks=0;
  /// Called when playback starts on a reader prepared in advance
  void Function()? onPlay;
  void clearCache()=>_cipherCache.clear();
  static Future<V2Reader> open(Uint8List root, String id, int total, CipherRange fetch) async {
    final h = V2Header.parse(await fetch(0, v2HeaderSize), total);
    return V2Reader._(h, id, await h.key(root, id), fetch);
  }
  static Future<V2Reader> bytes(Uint8List root, String id, Uint8List ct) =>
      open(root, id, ct.length, (a, b) async => Uint8List.sublistView(ct, a, b));

  /// At most four 256 KiB records per upstream request; authenticate each
  /// separately before exposing any of its plaintext.
  Stream<Uint8List> read(int start, int end) async* {
    if (start < 0 || end <= start || end > plainSize) throw RangeError('Invalid plaintext range');
    final last = (end - 1) ~/ v2ChunkSize;
    for (var i = start ~/ v2ChunkSize; i <= last; i++) {
      var ct=_cipherCache.remove(i);
      if(ct==null){
        var j=i;
        while(j<last&&j<i+3&&j+1!=headChunks&&!_cipherCache.containsKey(j+1)){j++;}
        final offset=header.offsetAt(i);
        final stop=header.offsetAt(j)+header.lengthAt(j)+v2TagSize;
        final data=await _fetch(offset,stop);
        if(data.length!=stop-offset)throw const FormatException('Incomplete ciphertext range');
        for(var k=i;k<=j;k++){
          final p=header.offsetAt(k)-offset;
          _cipherCache[k]=Uint8List.fromList(Uint8List.sublistView(data,p,p+header.lengthAt(k)+v2TagSize));
        }
        ct=_cipherCache.remove(i)!;
      }
      final clear=await _openBlock(header,i,id,_key,ct);
      if(cacheCiphertext)_cipherCache[i]=ct;
      else _cipherCache.remove(i);
      while(_cipherCache.length>8){_cipherCache.remove(_cipherCache.keys.first);}
      final base=i*v2ChunkSize;
      yield Uint8List.sublistView(clear,max(0,start-base),min(clear.length,end-base));
    }
  }
  Future<Uint8List> all({int maxBytes = 32 * 1024 * 1024}) async {
    if (plainSize > maxBytes) throw const FormatException('Object too large');
    final b = BytesBuilder(copy: false);
    await for (final p in read(0, plainSize)) { b.add(p); }
    return b.takeBytes();
  }
}
