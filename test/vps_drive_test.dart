// Сквозная проверка VpsDriveApi против настоящего сервера Cavey.
// Запуск (сервер поднимает tool/vps_drive_e2e.sh):
//   CAVEY_TEST_SERVER=http://127.0.0.1:PORT CAVEY_TEST_LOGIN=… CAVEY_TEST_PASSWORD=… flutter test test/vps_drive_test.dart
// Без переменных тест пропускается.

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cave_player/core/auth.dart';
import 'package:cave_player/core/cloud/gdrive_session.dart';
import 'package:cave_player/core/cloud/track_heads.dart';
import 'package:cave_player/core/cloud/vps_drive.dart';
import 'package:cave_player/core/cloud/vps_media_proxy.dart';
import 'package:cave_player/core/vps/e2ee.dart';
import 'package:cave_player/core/cloud/vps_session.dart';
import 'package:cave_player/core/cloud/vps_vault.dart';
import 'package:cave_player/core/drive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'gateway_support.dart';
import 'package:http/http.dart' as http;

class _Accounts implements AccountManager {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final server = testServer(18201);
  final login = Platform.environment['CAVEY_TEST_LOGIN'] ?? testLogin;
  final password = Platform.environment['CAVEY_TEST_PASSWORD'] ?? testPassword;
  final skip = server == null ? 'CAVEY_TEST_SERVER не задан' : null;

  test('meta, name tags and plain sizes', () async {
    final v = await VpsVault.open(Uint8List.fromList(List.filled(32, 7)));
    final sealed = await v.sealMeta('abcdefgh1', {'name': 'library.json', 'mimeType': 'application/json'});
    expect((await v.openMeta('abcdefgh1', sealed))['name'], 'library.json');
    // метаданные привязаны к ID: чужой файл не может подсунуть их себе
    await expectLater(v.openMeta('other-id-2', sealed), throwsA(anything));
    expect(await v.nameTag('library.json'), await v.nameTag('library.json'));
    expect(await v.nameTag('library.json'), isNot(await v.nameTag('Library.json')));
    for (final n in [1, 1000, 262144, 262145, 3 * 262144 + 5]) {
      final c = await v.sealContent('x1234567', List.filled(n, 1));
      expect(plainSizeOf(c.length), n);
    }
  });

  test('jam messages over ntfy are encrypted and bound to the topic', () async {
    final v = await VpsVault.open(Uint8List.fromList(List.filled(32, 7)));
    final topic = await v.ntfyTopic('1HubFolder');
    expect(topic, startsWith('cavey-'));
    expect(topic, isNot(contains('1HubFolder')));
    final sealed = await v.sealNtfy(topic, {'t': 'snap', 'from': 'a@b.c'});
    expect(sealed, isNot(contains('snap')));
    expect((await v.openNtfy(topic, sealed))?['t'], 'snap');
    expect(await v.openNtfy('cavey-other', sealed), isNull);
    expect(await v.openNtfy(topic, '{"t":"snap"}'), isNull); // открытое сообщение не принимается
    final stranger = await VpsVault.open(Uint8List.fromList(List.filled(32, 8)));
    expect(await stranger.ntfyTopic('1HubFolder'), isNot(topic));
  });

  // Общие векторы с server/vault/vault_test.go: Go (cavey-seal) и Dart (приложение) обязаны совпадать,
  // иначе перенесённые с Диска файлы не откроются.
  test('cross-language vectors with Go', () async {
    final v = await VpsVault.open(Uint8List.fromList(List.filled(32, 7)));
    expect(await v.nameTag('library.json'), '6e113fec639897c1f5b5462b5a7c5122');
    const goMeta = 'AZv5vGBAFOqTLthKVxZj3AKMPchUFl9R/3fnyWYocQ5nfWP4Doff8qY0WR5HuB1Uvzb2/w==';
    expect((await v.openMeta('abcdefgh1', goMeta))['name'], 'library.json');
    const goContent = 'Q0FWRVkwMiEABAAAAAAAAAAAABKwbX0pu75OS+0r3JVKLukAFx7Oaflf2k1CU3ivrWLaOlYh5XRvSW7xn7LpmH/ONS+SRQ==';
    expect(utf8.decode(await v.openContent('abcdefgh1', base64.decode(goContent))), 'hello from go seal');
  });

  group('against a live server', () {
    late VpsDriveApi drive;
    late VpsVault vault;
    const me = 'me@example.com';

    setUpAll(() async {
      await prepareGateway(server, password);
      final session = await VpsSession.loginPassword(server!, login, password);
      vault = await VpsVault.open(Uint8List.fromList(List.generate(32, (i) => i * 3)));
      drive = VpsDriveApi(_Accounts(), session, vault);
    });

    test('folders, json files, lookup by name, update with version', () async {
      final cursor = await drive.startPageToken(me);
      final hub = await drive.createFolder(me, 'Cave Player');
      final data = await drive.createFolder(me, 'cave-data', parent: hub);
      final created = await drive.createFile(me, hub, 'library.json', '{"v":1,"tracks":{}}');
      final libId = created['id'] as String;
      expect(created['modifiedTime'], isNotEmpty);

      final children = await drive.listChildren(me, hub);
      expect(children.map((f) => f.name).toSet(), {'cave-data', 'library.json'});
      expect(children.firstWhere((f) => f.id == data).isFolder, isTrue);
      final lib = children.firstWhere((f) => f.id == libId);
      expect(lib.mimeType, 'application/json');
      expect(lib.size, utf8.encode('{"v":1,"tracks":{}}').length);
      expect(lib.md5, hasLength(32));
      expect(lib.ownerEmail, isNotEmpty);

      final named = await drive.listChildren(me, hub, nameEquals: 'library.json');
      expect(named.single.id, libId);
      expect(await drive.listChildren(me, hub, nameEquals: 'nope.json'), isEmpty);
      expect((await drive.findLibraries(me)).any((m) => m['id'] == libId), isTrue);

      final (modified, version) = await drive.updateFileWithVersion(me, libId, '{"v":1,"tracks":{"a":{}}}');
      final numbered = !GdriveSession.isGateway(server!); // на Диске версия — время изменения
      if (numbered) expect(version, '2');
      expect(modified, isNotEmpty);
      expect(utf8.decode(await drive.download(me, libId)), '{"v":1,"tracks":{"a":{}}}');
      final meta = await drive.getFile(me, libId, fields: 'id,name,parents,version');
      expect(meta['name'], 'library.json');
      expect(meta['parents'], [hub]);
      expect(meta['version'], version);

      final changes = await drive.changesSince(me, cursor);
      expect(changes.ids, containsAll([hub, data, libId]));
      expect(changes.affects({libId}, {hub}), isTrue);
    });

    test('large upload in chunks, range reads, download to file, replace keeps id', () async {
      final hub = await drive.createFolder(me, 'music');
      final dir = await Directory.systemTemp.createTemp('vps-drive-test');
      addTearDown(() => dir.delete(recursive: true));
      final rnd = Random(42);
      final audio = Uint8List.fromList(List.generate(9 * 1024 * 1024 + 777, (_) => rnd.nextInt(256)));
      final src = File('${dir.path}/song.flac')..writeAsBytesSync(audio);
      var last = 0.0;
      final up = await drive.uploadNew(hub, src,
          properties: {'cave_uploader': me, 'cave_source': 'manual'}, onProgress: (p) => last = p);
      expect(last, 1.0);
      expect(up.name, 'song.flac');
      expect(up.mimeType, 'audio/flac');
      expect(up.size, audio.length);
      expect(up.uploaderEmail, me);
      expect(up.uploadSource, 'manual');

      // диапазоны поперёк границ кусков по 256 КиБ и за концом файла
      for (final (a, b) in [(0, 9), (262140, 262150), (5000000, 5600000), (audio.length - 10, audio.length + 100)]) {
        final got = await drive.readRange(me, up.id, a, b);
        expect(got, audio.sublist(a, min(b + 1, audio.length)), reason: 'range $a-$b');
      }

      final target = File('${dir.path}/cached.flac');
      await drive.downloadToFile(me, up.id, target);
      expect(target.readAsBytesSync(), audio);

      final replacement = File('${dir.path}/better.mp3')..writeAsBytesSync(audio.sublist(0, 400000));
      final replaced = await drive.replaceFileMedia(me, up.id, replacement, mime: 'audio/mpeg');
      expect(replaced.id, up.id);
      expect(replaced.name, 'song.flac'); // имя и свойства сохраняются
      expect(replaced.uploadSource, 'manual');
      expect(replaced.size, 400000);
      expect(await drive.download(me, up.id), audio.sublist(0, 400000));

      await drive.trash(me, up.id);
      expect(await drive.listChildren(me, hub), isEmpty);
      await drive.deleteFile(me, up.id);
      await expectLater(drive.getFile(me, up.id), throwsA(isA<DriveException>().having((e) => e.notFound, 'notFound', true)));
      final quota = await drive.storageQuota(me);
      expect(quota.used, greaterThan(0));
    });

    test('playback proxy serves decrypted bytes with seeking', () async {
      final hub = await drive.createFolder(me, 'proxy');
      final dir = await Directory.systemTemp.createTemp('vps-proxy-test');
      addTearDown(() => dir.delete(recursive: true));
      final rnd = Random(7);
      final audio = Uint8List.fromList(List.generate(700000, (_) => rnd.nextInt(256)));
      final up = await drive.uploadNew(hub, File('${dir.path}/a.mp3')..writeAsBytesSync(audio));
      final proxy = VpsMediaProxy(drive);
      addTearDown(proxy.close);
      final url = await proxy.urlFor(up.id);
      expect(url.host, '127.0.0.1');
      final whole = await http.get(url);
      expect(whole.statusCode, 200);
      expect(whole.bodyBytes, audio);
      final mid = await http.get(url, headers: {'Range': 'bytes=262000-300000'});
      expect(mid.statusCode, 206);
      expect(mid.headers['content-range'], 'bytes 262000-300000/${audio.length}');
      expect(mid.bodyBytes, audio.sublist(262000, 300001));
      final tail = await http.get(url, headers: {'Range': 'bytes=-1000'});
      expect(tail.bodyBytes, audio.sublist(audio.length - 1000));
      // ровно с конца — последний байт (так mpv узнаёт размер после переподключения), дальше конца — 416
      expect((await http.get(url, headers: {'Range': 'bytes=${audio.length}-'})).bodyBytes, audio.sublist(audio.length - 1));
      expect((await http.get(url, headers: {'Range': 'bytes=${audio.length + 1}-'})).statusCode, 416);
      // без секрета в адресе чужой процесс ничего не получит
      expect((await http.get(url.replace(path: '/wrong/${up.id}'))).statusCode, 404);
    });

    test('warm open: head and tail are served locally, middle from the server', () async {
      final hub = await drive.createFolder(me, 'warm');
      final dir = await Directory.systemTemp.createTemp('vps-warm-test');
      addTearDown(() => dir.delete(recursive: true));
      final rnd = Random(11);
      for (final size in [3 * 1024 * 1024 + 12345, 100, v2ChunkSize, v2ChunkSize + 1, v2ChunkSize * 2 + 7]) {
        final audio = Uint8List.fromList(List.generate(size, (_) => rnd.nextInt(256)));
        final up = await drive.uploadNew(hub, File('${dir.path}/w$size.mp3')..writeAsBytesSync(audio));
        final r = await drive.openReader(up.id, warm: true);
        expect(r.plainSize, size);
        Future<List<int>> read(int a, int b) async => [for (final p in await r.read(a, b).toList()) ...p];
        expect(await read(0, min(size, 65536)), audio.sublist(0, min(size, 65536)));
        expect(await read(max(0, size - 128), size), audio.sublist(max(0, size - 128)));
        if (size > 2 * 1024 * 1024) expect(await read(2000000, 2100000), audio.sublist(2000000, 2100000));
        expect(await read(0, size), audio);
      }
    });

    test('saved beginning: plays without waiting, big cover included, stale one is dropped', () async {
      final hub = await drive.createFolder(me, 'heads');
      final dir = await Directory.systemTemp.createTemp('heads-test');
      final heads = VpsDriveApi.heads = TrackHeads(Directory('${dir.path}/h')..createSync(), 50 * 1024 * 1024);
      addTearDown(() async {
        VpsDriveApi.heads = null;
        await dir.delete(recursive: true);
      });
      final rnd = Random(5);
      const cover = 700 * 1024;
      for (final size in [100, v2ChunkSize + 1, 5 * 1024 * 1024 + 99]) {
        final audio = Uint8List.fromList(List.generate(size, (_) => rnd.nextInt(256)));
        if (size > cover) audio.setAll(0, [0x49, 0x44, 0x33, 3, 0, 0, cover >> 21 & 127, cover >> 14 & 127, cover >> 7 & 127, cover & 127]);
        final up = await drive.uploadNew(hub, File('${dir.path}/h$size.mp3')..writeAsBytesSync(audio));
        await drive.listChildren(me, hub);
        await drive.openReader(up.id, warm: true, quiet: true, keep: true);
        final known = drive.session.known(up.id);
        if (known == null) continue; // прежний сервер версий без запроса не сообщает
        final kept = (await heads.read(up.id, known.$1, known.$2))!;
        if (size > cover) expect(kept.head.length, greaterThan(cover + 90 * 1024));
        // Конец файла тоже на месте, если он не попал в начало
        expect(kept.tail, kept.head.length >= known.$1 ? isEmpty : isNotEmpty, reason: '$size: ${kept.head.length} из ${known.$1}');
        final r = await drive.openReader(up.id, warm: true, quiet: true);
        r.onPlay?.call();
        expect([for (final p in await r.read(0, size).toList()) ...p], audio);
        expect([for (final p in await r.read(max(0, size - 128), size).toList()) ...p], audio.sublist(max(0, size - 128)));
        expect(await heads.read(up.id, known.$1, known.$2 + 1), isNull);
        expect(await heads.has(up.id), isFalse);
      }
      final small = TrackHeads(Directory('${dir.path}/s')..createSync(), 1000);
      for (var i = 0; i < 5; i++) {
        await small.write('t$i', 1, 1, Uint8List(300), Uint8List(0));
      }
      expect([for (var i = 0; i < 5; i++) await small.has('t$i')], [false, false, true, true, true]);
    });

    test('where the sound starts', () {
      expect(bytesToSound(Uint8List.fromList([0x49, 0x44, 0x33, 3, 0, 0, 0, 0, 2, 1, 0])), 10 + 257 + 96 * 1024);
      final flac = Uint8List(100)..setAll(0, [0x66, 0x4C, 0x61, 0x43, 0, 0, 0, 34]);
      flac.setAll(42, [0x86, 0x10, 0, 0]);
      expect(bytesToSound(flac), 46 + 0x100000 + 384 * 1024);
    });

    test('another library key cannot read the files', () async {
      final hub = await drive.createFolder(me, 'secret');
      final f = await drive.createFile(me, hub, 'a.json', '{"x":1}');
      final stranger = VpsDriveApi(_Accounts(), drive.session, await VpsVault.open(Uint8List.fromList(List.filled(32, 9))));
      await expectLater(stranger.getFile(me, f['id'] as String), throwsA(isA<DriveException>()));
    });
  }, skip: skip);
}
