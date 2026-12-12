// Перенос целиком: выгрузка → cavey-seal → импорт на сервер → приложение читает тем же ключом.
// Запуск: tool/vps_import_e2e.sh

import 'dart:convert';
import 'dart:io';

import 'package:cave_player/core/auth.dart';
import 'package:cave_player/core/cloud/vps_drive.dart';
import 'package:cave_player/core/cloud/vps_session.dart';
import 'package:cave_player/core/cloud/vps_vault.dart';
import 'package:flutter_test/flutter_test.dart';

class _Accounts implements AccountManager {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final env = Platform.environment;
  final skip = env['CAVEY_TEST_KEY'] == null ? 'запускается из tool/vps_import_e2e.sh' : null;

  final phase = env['CAVEY_TEST_PHASE'] ?? '1';

  test('catch-up import updates changed files and adds new ones', () async {
    final session = await VpsSession.loginPassword(env['CAVEY_TEST_SERVER']!, 'e2e', env['CAVEY_TEST_PASSWORD']!);
    final drive = VpsDriveApi(_Accounts(), session, await VpsVault.fromHex(File(env['CAVEY_TEST_KEY']!).readAsStringSync().trim()));
    final lib = await drive.getFile('me', '1LibraryJson00');
    expect(lib['version'], '2');
    expect(utf8.decode(await drive.download('me', '1LibraryJson00')), '{"v":1,"tracks":{"a":{}},"x');
    final songs = await drive.listChildren('me', '1CaveData0000a');
    expect(songs.map((f) => f.name), containsAll(['Song.mp3', 'New.mp3', 'empty.json']));
    expect(await drive.download('me', '1NewSong0000aa'), List.filled(5000, 'n'.codeUnitAt(0)));
    expect((await drive.getFile('me', '1SongFile0000a'))['version'], '1'); // неизменённое не трогали
  }, skip: skip ?? (phase == '2' ? null : 'только во второй фазе'));

  test('imported Drive library reads back like Google Drive', () async {
    final session = await VpsSession.loginPassword(env['CAVEY_TEST_SERVER']!, 'e2e', env['CAVEY_TEST_PASSWORD']!);
    final drive = VpsDriveApi(_Accounts(), session, await VpsVault.fromHex(File(env['CAVEY_TEST_KEY']!).readAsStringSync().trim()));
    const hub = '1HubFolder0000';
    final root = await drive.getFile('me', hub);
    expect(root['name'], 'Cave Player');
    final kids = await drive.listChildren('me', hub);
    expect(kids.map((f) => f.name).toSet(), {'library.json', 'cave-data'});
    final lib = kids.firstWhere((f) => f.name == 'library.json');
    expect(lib.id, '1LibraryJson00'); // ID с Диска сохранены
    expect(utf8.decode(await drive.download('me', lib.id)), '{"v":1,"tracks":{}}');
    expect((await drive.findLibraries('me')).single['id'], '1LibraryJson00');
    final data = kids.firstWhere((f) => f.name == 'cave-data');
    final songs = await drive.listChildren('me', data.id);
    final song = songs.firstWhere((f) => f.name == 'Song.mp3');
    expect(song.mimeType, 'audio/mpeg');
    expect(song.ownerEmail, 'friend@example.com'); // исходный владелец с Диска
    expect(song.uploadSource, 'deezer');
    expect(song.modifiedTime, '2025-06-07T08:09:10.123Z');
    expect(song.size, 400000);
    expect(await drive.readRange('me', song.id, 399990, 399999), utf8.encode('flac' * 3).sublist(2, 12));
    final empty = songs.firstWhere((f) => f.name == 'empty.json');
    expect(empty.size, 0);
  }, skip: skip ?? (phase == '1' ? null : 'только в первой фазе'));
}
