// Хранилище на Google Диске: вход, права, очередь загрузок, сбои связи, одновременные правки, переезд с VPS.
// Запуск: CAVEY_GATEWAY=1 flutter test test/gateway_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cave_player/core/cloud/gdrive_catalog.dart';
import 'package:cave_player/core/cloud/gdrive_session.dart';
import 'package:cave_player/core/cloud/vps_accounts.dart';
import 'package:cave_player/core/cloud/vps_drive.dart';
import 'package:cave_player/core/cloud/vps_session.dart';
import 'package:cave_player/core/drive.dart';
import 'package:cave_player/core/library.dart';
import 'package:cave_player/core/store.dart';
import 'package:cave_player/core/upload_queue.dart';
import 'package:crypto/crypto.dart';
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

class _Device {
  final Directory dir;
  final Settings settings;
  final _Secrets secrets;
  late final VpsAccountManager accounts;
  late final VpsDriveApi drive;
  late final LibraryController lib;
  _Device(this.dir, this.settings, this.secrets) {
    final store = AppStore.at(dir);
    accounts = VpsAccountManager(store, settings, secrets);
    drive = VpsDriveApi.forAccounts(accounts);
    lib = LibraryController(store, settings, accounts, drive);
  }
  static Future<_Device> open() async {
    final d = _Device(await Directory.systemTemp.createTemp('gateway-device'), Settings(), _Secrets());
    addTearDown(() async {
      d.lib.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      try {
        await d.dir.delete(recursive: true);
      } catch (_) {}
    });
    return d;
  }

  File song(String name, int size, int seed) {
    final r = Random(seed);
    return File('${dir.path}/$name')..writeAsBytesSync(Uint8List.fromList(List.generate(size, (_) => r.nextInt(256))));
  }
}

Matcher _status(int s) => throwsA(isA<DriveException>().having((e) => e.status, 'status', s));

void main() {
  final server = testServer(18203);
  final skip = server == null || !GdriveSession.isGateway(server) ? 'CAVEY_GATEWAY не задан' : null;
  final key = List.generate(64, (i) => '0123456789abcdef'[(i * 7) % 16]).join();

  setUpAll(() => prepareGateway(server, testPassword));

  Future<_Device> signedIn([String who = 'e2e']) async {
    final d = await _Device.open();
    await d.accounts.signInPassword(server!, who, testPassword, key);
    return d;
  }

  group('gateway', () {
    test('sign-in: wrong password, Google with invite, pairing, tampered and expired tokens', () async {
      await expectLater(VpsSession.loginPassword(server!, 'e2e', 'not the password'), _status(401));
      await expectLater(VpsSession.loginGoogle(server, 'x@y.z|other-app'), _status(401)); // токен чужого приложения
      await expectLater(VpsSession.loginGoogle(server, 'new@y.z|desktop'), _status(403)); // без приглашения
      final a = await signedIn();
      final inv = await a.accounts.createInvite(uses: 1);
      expect(VpsInvite.parse(inv.link)!.token, inv.token);
      expect(VpsInvite.parse('caveyplayer://invite?u=${Uri.encodeComponent(inv.link)}')!.key, key);
      final g = await VpsSession.loginGoogle(server, 'New@y.z|desktop', invite: inv.token);
      expect((g.user.username, g.user.role), ('new', 'member'));
      expect((await VpsSession.loginGoogle(server, 'new@y.z|android')).user.id, g.user.id); // дальше — без приглашения
      await expectLater(VpsSession.loginGoogle(server, 'third@y.z|desktop', invite: inv.token), _status(403)); // использовано
      await expectLater(g.sendJson('POST', '/v1/invites', {'uses': 1}), _status(403)); // приглашает только администратор
      final code = await g.createPairing();
      expect((await VpsSession.loginPairing(server, code)).user.id, g.user.id);
      await expectLater(VpsSession.loginPairing(server, code), _status(401)); // один раз

      final forged = '${base64Url.encode(utf8.encode('{"u":"id-e2e","x":9999999999}')).replaceAll('=', '')}.${'0' * 64}';
      final r = await gatewayTest(server, {'run': "doPost({postData:{contents:JSON.stringify({a:'about',t:__a[0]})}})", 'args': [forged]});
      expect(jsonDecode('${r['result']}')['status'], 401);
    });

    test('own password: a Google account gets one, changing it needs the old one and signs others out', () async {
      final a = await signedIn();
      final inv = await a.accounts.createInvite(uses: 1);
      final s = await VpsSession.loginGoogle(server!, 'solo@y.z|desktop', invite: inv.token) as GdriveSession;
      expect(s.user.password, isFalse);
      await expectLater(s.setPassword('short'), _status(400));
      await s.setPassword('first password 1');
      expect(s.user.password, isTrue);
      final other = await VpsSession.loginPassword(server, 'solo', 'first password 1');
      expect((other.user.id, other.user.identity), (s.user.id, 'solo@y.z')); // тот же аккаунт, лайки на месте
      await expectLater(s.setPassword('second password 2'), _status(403));
      await expectLater(s.setPassword('second password 2', old: 'wrong password 0'), _status(403));
      await s.setPassword('second password 2', old: 'first password 1');
      await expectLater(other.token(force: true), _status(401));
      expect(await s.token(force: true), isNotEmpty);
      await expectLater(VpsSession.loginPassword(server, 'solo', 'first password 1'), _status(401));
      expect((await VpsSession.loginPassword(server, 'solo', 'second password 2')).user.id, s.user.id);
    });

    test('refresh survives a lost answer; a disabled account stops at once', () async {
      final s = await VpsSession.loginPassword(server!, 'friend', testPassword);
      final saved = s.credentials;
      await s.token(force: true);
      final again = await VpsSession.resume(saved); // ответ потерялся: на устройстве остался прежний токен
      expect(await again.token(), isNotEmpty);
      // Просроченные входы убираются сами, действующие остаются
      await gatewayTest(server, {'run': "CacheService.getScriptCache().put('swept','1',-1);put_('S_old',{u:'id-friend',x:1});put_('S_live',{u:'id-friend',x:now_()+999})"});
      await again.token(force: true);
      expect((await gatewayTest(server, {'run': "[get_('S_old')===null,get_('S_live')!==null].join()"}))['result'], 'true,true');
      await gatewayTest(server, {'run': "(function(){var u=get_('U_id-friend');u.disabled=true;put_('U_id-friend',u);})()"});
      await expectLater(s.getJson('/v1/about'), _status(401));
      await gatewayTest(server, {'run': "(function(){var u=get_('U_id-friend');u.disabled=false;put_('U_id-friend',u);})()"});
    });

    test('members cannot trash or delete files of others, or touch files outside the store', () async {
      final a = await signedIn(), b = await signedIn('friend');
      final hub = await a.drive.createFolder('', 'rights');
      final f = (await a.drive.createFile('', hub, 'a.json', '{}'))['id'] as String;
      await indexed();
      await expectLater(b.drive.trash('', f), _status(403));
      await expectLater(b.drive.deleteFile('', f), _status(403));
      final r = await gatewayTest(server!, {
        'run': "(function(){var x=Drive.Files.create({name:'private',parents:['elsewhere'],properties:{c:'abcdefgh1'}},null,{});"
            "try{load_({gid:x.id,id:'abcdefgh1'});return 'open'}catch(e){return e.code}})()"
      });
      expect(r['result'], 'not_found');
    });

    test('a lost answer does not create a second file', () async {
      final a = await signedIn();
      final hub = await a.drive.createFolder('', 'lost');
      await gatewayTest(server!, {'dropCreate': 1});
      await a.drive.createFile('', hub, 'once.json', '{"n":1}');
      await gatewayTest(server, {'dropChunk': 1});
      final up = await a.drive.uploadNew(hub, a.song('big.flac', 9 * 1024 * 1024, 1));
      expect(up.size, 9 * 1024 * 1024);
      final b = await signedIn('friend');
      await Future<void>.delayed(const Duration(seconds: 1)); // поиск Google отстаёт
      expect((await b.drive.listChildren('', hub)).map((f) => f.name).toList()..sort(), ['big.flac', 'once.json']);
    });

    test('concurrent edits: a stale writer is refused, inline and through an upload', () async {
      final a = await signedIn(), b = await signedIn('friend');
      final hub = await a.drive.createFolder('', 'race');
      for (final size in [10, 2 * 1024 * 1024]) {
        final pad = '"${List.generate(size, (i) => i % 7).join()}"';
        final f = (await a.drive.createFile('', hub, 'doc$size.json', pad))['id'] as String;
        await indexed();
        final v = '${(await b.drive.getFile('', f))['version']}';
        await a.drive.updateFileWithVersion('', f, '$pad ', expectVersion: v);
        await expectLater(b.drive.updateFileWithVersion('', f, '$pad  ', expectVersion: v), _status(409));
        expect((await b.drive.download('', f)).length, pad.length + 1);
      }
    });

    test('catalogue: only changes are fetched, deletions arrive, it survives a restart', () async {
      final a = await signedIn(), b = await signedIn('friend');
      final hub = await a.drive.createFolder('', 'feed');
      await Future<void>.delayed(const Duration(milliseconds: 900));
      await b.drive.listChildren('', hub);
      final cursor = await b.drive.startPageToken('');
      final f = (await a.drive.createFile('', hub, 'x.json', '{}'))['id'] as String;
      await Future<void>.delayed(const Duration(milliseconds: 4200));
      final ch = await b.drive.changesSince('', cursor);
      expect(ch.ids, contains(f));
      expect(ch.parents, contains(hub));
      await a.drive.deleteFile('', f);
      await Future<void>.delayed(const Duration(milliseconds: 4200));
      expect(await b.drive.listChildren('', hub), isEmpty);
      await expectLater(b.drive.changesSince('', '23220'), throwsFormatException); // метка с VPS → полная проверка

      final file = File('${a.dir.path}/files.json');
      final src = (a.accounts.session as GdriveSession).catalog;
      final copy = GdriveCatalog(file)..reset(src.store);
      src.byId.values.toList().forEach((e) => copy.put(GEntry.fromJson(e.toJson())));
      await copy.save();
      final back = GdriveCatalog(file);
      await back.load();
      expect(back.byId.length, copy.byId.length);
      expect((back.epoch, back.seq, back.live(f)), (copy.epoch, copy.seq, null));
    });

    test('upload queue: full storage defers, old entries upload once after the move', () async {
      final a = await signedIn();
      await a.lib.start();
      await a.lib.createHub(a.lib.me!);
      final hub = a.settings.hubId!;
      await gatewayTest(server!, {'limitFree': 0});
      final song = a.song('Queue - Song.mp3', 300000, 5);
      await expectLater(a.lib.uploadOne(song, sourceId: hub, folderId: hub), throwsA(isA<UploadDeferred>()));
      expect(a.lib.uploadQueue.items.single.stuck, isFalse);
      // запись старой версии: без постоянного ID и помеченная «не повторять»
      final q = File('${a.dir.path}/pending_uploads.json');
      final raw = jsonDecode(q.readAsStringSync()) as List;
      (raw.single as Map)
        ..remove('fid')
        ..['stuck'] = true;
      a.lib.uploadQueue.items.clear();
      q.writeAsStringSync(jsonEncode(raw));
      a.settings
        ..backend = 'vps'
        ..vpsServer = 'https://server.caveyplayer.pp.ua';
      selectStorage(a.settings, 'https://script.google.com/macros/s/abc/exec');
      expect(a.settings.vpsServer, 'https://script.google.com/macros/s/abc/exec');
      expect(a.settings.view['storage.moved'], '1');
      await gatewayTest(server, {'limitFree': 1000000000});

      await indexed();
      final again = _Device(a.dir, a.settings, a.secrets); // «перезапуск» приложения
      addTearDown(again.lib.dispose);
      a.settings.vpsServer = server;
      await again.accounts.load();
      await again.lib.start();
      for (var i = 0; i < 100 && again.lib.uploadQueue.items.isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect([for (final p in again.lib.uploadQueue.items) '${p.attempts} ${p.stuck} ${p.lastError}'], isEmpty);
      await Future<void>.delayed(const Duration(seconds: 5));
      final there = await again.drive.listChildren('', hub);
      expect(there.where((f) => f.name.endsWith('Queue - Song.mp3')), hasLength(1));

      // та же запись ещё раз (программу закрыли до удаления из очереди) — второй копии нет
      final f = there.firstWhere((f) => f.name.endsWith('.mp3'));
      final same = await again.drive.uploadNew(hub, song, id: f.id);
      expect(same.modifiedTime, f.modifiedTime);
    });

    test('move from VPS: users and sessions carry over without a new sign-in', () async {
      const refresh = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      await gatewayTest(server!, {'prop': 'IMPORT_KEY', 'value': 'k'});
      final r = await gatewayTest(server, {
        'run': "OPEN_.importUsers({key:'k',users:[{id:'old1',username:'old',email:'old@x.y',role:'member'}],"
            "sessions:[{hash:__a[0],user:'old1',until:9999999999}]})",
        'args': ['${sha256.convert(utf8.encode(refresh))}'],
      });
      expect(r['result'], {'users': 1, 'sessions': 1});
      final d = await _Device.open();
      d.settings.vpsServer = server;
      d.secrets.m['vps-account'] = {
        'creds': {'server': 'https://server.caveyplayer.pp.ua', 'refreshToken': refresh, 'user': {'id': 'old1', 'username': 'old', 'role': 'member'}},
        'key': key,
      };
      await d.accounts.load();
      expect(d.accounts.ready, isTrue);
      await d.drive.createFolder('', 'works');
      expect(d.accounts.session!.base.toString(), server);
    });

    test('move from VPS: an invited member who never gave Drive access keeps the same account', () async {
      const refresh = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      await gatewayTest(server!, {
        'run': "put_('IMPORT_KEY','k');OPEN_.importUsers({key:P_().getProperty('IMPORT_KEY'),"
            "users:[{id:'inv1',username:'invited39573',email:'invited39573@g.com',name:'',role:'member'}],"
            "sessions:[{hash:__a[0],user:'inv1',until:now_()+9999}]});importStop()",
        'args': ['${sha256.convert(utf8.encode(refresh))}'],
      });
      // Прежний вход продолжает действовать
      final s = await VpsSession.resume(VpsCredentials.fromJson({
        'server': server, 'refreshToken': refresh, 'user': {'id': 'inv1', 'username': 'invited39573', 'email': 'invited39573@g.com', 'role': 'member'}}));
      expect(await s.token(force: true), isNotEmpty);
      expect((await s.getJson('/v1/about')), isNotEmpty);
      // Новый вход: только подтверждение почты, без приглашения и без доступа к Диску
      final again = await VpsSession.loginGoogle(server, 'invited39573@g.com|desktop');
      expect((again.user.id, again.user.identity, again.user.role), ('inv1', 'invited39573@g.com', 'member'));
    });

    test('moderation: only owner and moderators, nobody touches the owner', () async {
      final pw = await passwordProof('mod', testPassword);
      await gatewayTest(server!, {
        'run': "saveUser_({id:'id-mod',username:'mod',role:'admin',pw:pwHash_('id-mod',__a[0])});"
            "saveUser_({id:'id-mod2',username:'mod2',role:'admin'});saveUser_({id:'id-x',username:'x',role:'member'})",
        'args': [pw],
      });
      final owner = (await signedIn()).accounts, mod = (await signedIn('mod')).accounts, friend = (await signedIn('friend')).accounts;
      await expectLater(friend.listMembers(), _status(403));
      await expectLater(friend.setMember('id-x', disabled: true), _status(403));
      await expectLater(friend.removeMember('id-x'), _status(403));
      await expectLater((friend.session! as GdriveSession).wipe(), _status(403));
      expect((await mod.listMembers()).length, greaterThan(3));
      for (final id in ['id-e2e', 'id-mod', 'id-mod2']) {
        await expectLater(mod.setMember(id, disabled: true), _status(403));
        await expectLater(mod.removeMember(id), _status(403));
      }
      await expectLater(mod.setMember('id-x', role: 'admin'), _status(403));
      await expectLater(owner.setMember('id-e2e', role: 'member'), _status(403));
      await expectLater(owner.setMember('id-x', role: 'owner'), _status(403));
      await mod.setMember('id-friend', disabled: true);
      await expectLater(friend.session!.sendJson('POST', '/v1/pairings', const {}), _status(401));
      await owner.setMember('id-friend', disabled: false);
      await signedIn('friend');
      await mod.removeMember('id-x');
      await owner.setMember('id-mod', role: 'member');
      await expectLater(mod.listMembers(), _status(403));
    });

    test('move from VPS: the moderator list decides who moderates', () async {
      await gatewayTest(server!, {'prop': 'IMPORT_KEY', 'value': 'k'});
      final r = await gatewayTest(server, {
        'run': "OPEN_.importUsers({key:'k',users:[{id:'m1',username:'mod',role:'member'},{id:'m2',username:'other',role:'admin'}],sessions:[]});"
            "[get_('U_m1').role,get_('U_m2').role]"
      });
      expect(r['result'], ['admin', 'member']);
      await gatewayTest(server, {'run': "importStop();P_().deleteProperty('U_m1');P_().deleteProperty('U_m2')"});
    });

    test('wipe: everyone starts empty, old data is not uploaded back, the owner can undo', () async {
      final a = await signedIn(), b = await signedIn('friend');
      await a.lib.createHub('e2e@example.com');
      a.settings.view['storage.id'] = (await a.drive.storeId())!;
      final oldHub = a.settings.hubId!;
      await indexed();
      await b.lib.start();
      await b.lib.joinHub(oldHub);
      b.settings.view['storage.id'] = (await b.drive.storeId())!;
      await a.lib.wipeLibrary((a.accounts.session! as GdriveSession).wipe);
      expect(a.settings.hubId, isNot(oldHub));
      expect((await a.drive.listChildren('', a.settings.hubId!)).map((f) => f.name), contains('library.json'));
      await indexed();
      // у друга лежит неотправленная правка к старой библиотеке; программу перезапустили
      await b.accounts.session!.token(force: true);
      await AppStore.at(b.dir).writeJson('pending_ops.json', [
        {'op': 'members', 'oid': 'stale', 'm': {'ghost@x.y': 'Ghost'}}
      ]);
      await b.lib.start();
      for (var i = 0; i < 60 && b.settings.hubId != a.settings.hubId; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(b.settings.hubId, a.settings.hubId);
      expect(b.lib.data.members.containsKey('ghost@x.y'), isFalse);
      await gatewayTest(server!, {'run': 'wipeUndo()'});
      await a.accounts.session!.token(force: true);
      expect((await a.drive.getFile('', oldHub))['id'], oldHub);
    });

    test('old library is trashed only when every file exists in the new store', () async {
      final r = await gatewayTest(server!, {
        'run': '''(function(){
          var root=Drive.Files.create({name:'Cave Player',parents:['my-drive'],mimeType:'application/vnd.google-apps.folder'},null,{}).id;
          var a=Drive.Files.create({name:'song.mp3',parents:[root]},null,{}).id;
          P_().setProperty('OLD_ROOT_ID',root); Drive.Files.get(root).trashed; return [root,a];})()'''
      });
      final [root, song] = (r['result'] as List).cast<String>();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final blocked = await gatewayTest(server, {'run': "(function(){oldLibraryCheck();try{oldLibraryTrash();return 'gone'}catch(e){return String(e)}})()"});
      expect(blocked['result'], contains('Не перенесено файлов: 1'));
      await gatewayTest(server, {'run': "Drive.Files.create(meta_(__a[0],'','${'a' * 32}','x','','',''),null,{})", 'args': [song]});
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await gatewayTest(server, {'run': 'oldLibraryCheck();oldLibraryTrash()'});
      expect((await gatewayTest(server, {'run': 'Drive.Files.get(__a[0]).trashed', 'args': [root]}))['result'], isTrue);
    });
  }, skip: skip);

  test('catalogue ranges cover all time without gaps', () {
    final now = DateTime.utc(2026, 12, 27);
    for (final m in [<int>[], List.generate(9000, (i) => DateTime.utc(2026, 11, 1).millisecondsSinceEpoch + (i ~/ 3000) * 1000)]) {
      final cuts = catalogCuts(m, now);
      expect(cuts, isNotEmpty);
      expect(cuts.toSet().length, cuts.length);
      expect([...cuts]..sort(), cuts);
    }
  });
}
