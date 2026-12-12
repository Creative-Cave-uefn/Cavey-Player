// Библиотека Cavey целиком поверх сервера Cavey: два человека, два устройства.
// Запуск: tool/vps_drive_e2e.sh test/vps_library_test.dart (поднимает сервер с двумя аккаунтами).

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cave_player/core/cloud/vps_accounts.dart';
import 'package:cave_player/core/cloud/vps_drive.dart';
import 'package:cave_player/core/library.dart';
import 'package:cave_player/core/store.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemorySecrets implements SecretStore {
  final m = <String, Map<String, dynamic>>{};
  @override
  Future<Map<String, dynamic>?> read(String name) async => m[name];
  @override
  Future<void> write(String name, Map<String, dynamic> value) async => m[name] = value;
  @override
  Future<void> delete(String name) async => m.remove(name);
}

class _Device {
  final Directory dir;
  final VpsAccountManager accounts;
  final LibraryController lib;
  _Device(this.dir, this.accounts, this.lib);

  static Future<_Device> open() async {
    final dir = await Directory.systemTemp.createTemp('vps-lib-device');
    final store = AppStore.at(dir);
    final settings = Settings();
    final accounts = VpsAccountManager(store, settings, _MemorySecrets());
    final lib = LibraryController(store, settings, accounts, VpsDriveApi.forAccounts(accounts));
    return _Device(dir, accounts, lib);
  }
}

void main() {
  final server = Platform.environment['CAVEY_TEST_SERVER'];
  final password = Platform.environment['CAVEY_TEST_PASSWORD'];
  final skip = server == null || password == null ? 'CAVEY_TEST_SERVER не задан' : null;
  final key = List.generate(64, (i) => '0123456789abcdef'[(i * 7) % 16]).join();

  test('owner creates a library, uploads, likes; a friend joins on another device and sees it', () async {
    final a = await _Device.open();
    final b = await _Device.open();
    addTearDown(() async {
      a.lib.dispose();
      b.lib.dispose();
      await a.dir.delete(recursive: true);
      await b.dir.delete(recursive: true);
    });

    await a.accounts.signInPassword(server!, 'e2e', password!, key);
    expect(a.accounts.primary?.email, 'e2e@example.com');
    await a.lib.start();
    await a.lib.createHub(a.lib.me!);
    expect(a.lib.hasHub, isTrue);

    final music = await Directory.systemTemp.createTemp('vps-lib-music');
    addTearDown(() => music.delete(recursive: true));
    final rnd = Random(3);
    final song = File('${music.path}/Artist - Song.mp3')
      ..writeAsBytesSync(Uint8List.fromList(List.generate(300000, (_) => rnd.nextInt(256))));
    final t = await a.lib.uploadOne(song, sourceId: a.lib.settings.hubId!, folderId: a.lib.settings.hubId!, defer: false);
    expect(t.by, 'e2e@example.com');
    expect(t.size, 300000);
    a.lib.toggleLike(t.id);
    final pl = a.lib.createPlaylist('Вместе', [t.id]);
    await a.lib.flushNow();

    // Друг входит на своём устройстве с тем же ключом библиотеки — библиотека находится сама
    await b.accounts.signInPassword(server, 'friend', password, key);
    await b.lib.start();
    expect(await b.lib.autoJoin(), isTrue);
    expect(b.lib.settings.hubId, a.lib.settings.hubId);
    await b.lib.reload();
    await b.lib.scanAll(quiet: true);
    final seen = b.lib.allTracks.where((x) => x.id == t.id).toList();
    expect(seen, hasLength(1));
    expect(b.lib.data.likes[t.id], contains('e2e@example.com'));
    expect(b.lib.data.playlists.any((p) => p.id == pl), isTrue);

    // Друг лайкает — владелец видит
    b.lib.toggleLike(t.id);
    await b.lib.flushNow();
    await a.lib.reload();
    expect(a.lib.data.likes[t.id], containsAll(['e2e@example.com', 'friend@example.com']));
  }, skip: skip);
}
