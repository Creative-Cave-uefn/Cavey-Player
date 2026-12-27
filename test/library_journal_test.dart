// Журнал правок: одновременные правки, вливание в снимок, перезапуск. Запуск: CAVEY_GATEWAY=1.
// CAVEY_REAL_DIR — папка с копиями library_cache.json и pending_ops.json: сверка на настоящей библиотеке.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cave_player/core/cloud/gdrive_session.dart';
import 'package:cave_player/core/cloud/vps_accounts.dart';
import 'package:cave_player/core/cloud/vps_drive.dart';
import 'package:cave_player/core/library.dart';
import 'package:cave_player/core/models.dart';
import 'package:cave_player/core/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'gateway_support.dart';

class _Secrets implements SecretStore {
  final m = <String, Map<String, dynamic>>{};
  @override
  Future<Map<String, dynamic>?> read(String name) async => m[name];
  @override
  Future<void> write(String name, Map<String, dynamic> value) async => m[name] = value;
  @override
  Future<void> delete(String name) async => m.remove(name);
}

Map<String, dynamic> _plain(LibraryData d) => (jsonDecode(jsonEncode(d.toJson())) as Map<String, dynamic>)..remove('appliedOps')..remove('absorbed');
Map<String, dynamic> _like(String id, String who, String oid) => {'op': 'like', 'id': id, 'email': who, 'on': true, 'oid': oid};

void main() {
  test('joined scans give the same library', () {
    Map<String, dynamic> up(String oid, Map t) => {'op': 'upsertTracks', 'oid': oid, 'tracks': t};
    final ops = [
      up('1', {'a': {'t': 'A'}, 'b': {'t': 'B'}}),
      up('2', {'a': {'t': 'A2'}}),
      {'op': 'members', 'oid': '3', 'm': {'x@y': 'X'}},
      up('4', {'c': {'t': 'C'}}),
    ];
    final one = LibraryData(), two = LibraryData();
    ops.forEach(one.apply);
    final joined = joinUpserts(ops);
    joined.forEach(two.apply);
    expect(joined, hasLength(3));
    expect(_plain(two), _plain(one));
  });

  final real = Platform.environment['CAVEY_REAL_DIR'];
  test('real library: nothing is lost by the new format', () {
    final raw = (jsonDecode(File('$real/library_cache.json').readAsStringSync()) as Map)['data'] as Map<String, dynamic>;
    final pending = (jsonDecode(File('$real/pending_ops.json').readAsStringSync()) as List).cast<Map<String, dynamic>>();
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(raw)));
    final d = replayJournal((bytes, const []));
    // Каждый раздел прежнего файла на месте и не изменился
    final out = jsonDecode(jsonEncode(d.toJson())) as Map;
    for (final k in raw.keys.where((k) => k != 'appliedOps')) {
      if (k == 'likes') {
        expect({for (final e in (out[k] as Map).entries) e.key: {...e.value as List}},
            {for (final e in (raw[k] as Map).entries) if ((e.value as List).isNotEmpty) e.key: {...e.value as List}});
      } else {
        expect(jsonEncode(out[k]) == jsonEncode(raw[k]), isTrue, reason: 'раздел $k изменился');
      }
    }
    // Неотправленные правки: прежний путь и журнал дают одно и то же
    final before = LibraryData.fromJson(raw)..appliedOps.clear();
    pending.forEach(before.apply);
    final clean = Uint8List.fromList(utf8.encode(jsonEncode({...raw}..remove('appliedOps'))));
    final joined = joinUpserts(pending);
    final after = replayJournal((clean, [('j', joined)]));
    expect(jsonEncode(_plain(after)) == jsonEncode(_plain(before)), isTrue);
    // ignore: avoid_print
    print('real: tracks ${after.tracks.length}, edits ${after.edits.length}, likes ${after.likes.length}, playlists ${after.playlists.length}; '
        'pending ${pending.length} -> ${joined.length}, ${jsonEncode(pending).length} -> ${jsonEncode(joined).length} bytes');
  }, skip: real == null ? 'CAVEY_REAL_DIR не задан' : null);

  final server = testServer(18204);
  final key = List.generate(64, (i) => '0123456789abcdef'[(i * 7) % 16]).join();
  group('gateway', () {
    setUpAll(() => prepareGateway(server, testPassword));

    Future<(LibraryController, VpsDriveApi, Directory)> device(String who) async {
      final dir = await Directory.systemTemp.createTemp('journal');
      final store = AppStore.at(dir), settings = Settings();
      final accounts = VpsAccountManager(store, settings, _Secrets());
      final drive = VpsDriveApi.forAccounts(accounts);
      final lib = LibraryController(store, settings, accounts, drive);
      await accounts.signInPassword(server!, who, testPassword, key);
      addTearDown(() async {
        lib.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      });
      return (lib, drive, dir);
    }

    test('two people edit at once, records fold into the snapshot, both agree', () async {
      final (a, drive, _) = await device('e2e');
      final (b, _, _) = await device('friend');
      await a.createHub('e2e@example.com');
      final hub = a.settings.hubId!, file = a.settings.libFileId!;
      final snapshot = (await drive.getFile('', file))['version'];
      await Future<void>.delayed(const Duration(milliseconds: 4500));
      await b.joinHub(hub);
      await b.flushNow();
      await Future<void>.delayed(const Duration(milliseconds: 4500));
      a.commit(_like('t1', 'a', 'a1'));
      b.commit(_like('t2', 'b', 'b1'));
      await Future.wait([a.flushNow(), b.flushNow()]);
      expect((await drive.getFile('', file))['version'], snapshot, reason: 'правка не должна переписывать снимок');
      await Future<void>.delayed(const Duration(milliseconds: 4500));
      await Future.wait([a.reload(), b.reload()]);
      expect(a.data.likes.keys.toSet(), {'t1', 't2'});
      expect(_plain(a.data), _plain(b.data));

      journalCompactAt = 3;
      addTearDown(() => journalCompactAt = 60);
      for (var i = 0; i < 3; i++) {
        a.commit(_like('x$i', 'a', 'x$i'));
        await a.flushNow();
      }
      await Future<void>.delayed(const Duration(milliseconds: 4500));
      a.commit(_like('last', 'a', 'last'));
      await a.flushNow();
      final folder = (await drive.listChildren('', hub, nameEquals: 'cave-journal')).single.id;
      for (var i = 0; i < 80; i++) {
        await a.reload();
        await b.reload();
        if ((await drive.getFile('', file))['version'] != snapshot && (await drive.listChildren('', folder)).length < 3) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      journalCompactAt = 60;
      expect((await drive.listChildren('', folder)).length, lessThan(3));
      expect(await drive.listChildren('', hub, nameEquals: 'library-before-journal.json'), hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 4500));
      await a.reload();
      await b.reload();
      expect(a.data.likes.keys.toSet(), {'t1', 't2', 'x0', 'x1', 'x2', 'last'});
      expect(_plain(b.data), _plain(a.data));

      // новое устройство видит то же самое
      final (c, _, _) = await device('friend');
      await c.joinHub(hub);
      expect(c.data.likes.keys.toSet(), a.data.likes.keys.toSet());
      await Future<void>.delayed(const Duration(seconds: 4)); // дать закончиться фоновой загрузке до dispose
    });
  }, skip: server == null || !GdriveSession.isGateway(server) ? 'CAVEY_GATEWAY не задан' : null);
}
