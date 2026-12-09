import 'dart:convert';
import 'dart:typed_data';

import 'package:cave_player/core/vps/api.dart';
import 'package:cave_player/core/vps/e2ee.dart';
import 'package:cave_player/core/vps/encrypted_library.dart';
import 'package:cave_player/core/vps/trusted_inventory.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String,dynamic> pin(String id, Uint8List ct, String kind) => {
  'id':id,'sha256':sha256.convert(ct).toString(),'size':ct.length,
  'header':hexBytes(ct.sublist(0,v2HeaderSize)),'kind':kind,
};
Uint8List bytes(Object v) => Uint8List.fromList(utf8.encode(jsonEncode(v)));
String joinCode(Uint8List root, Map<String,dynamic> index) =>
    'CAVEYJOIN1:${base64Url.encode(bytes({'v':1,'root':hexBytes(root),'index':index}))}';

void main() {
  test('trusted join rejects malformed pins and substituted header', () async {
    final root = randomBytes(32);
    final ct = await sealBytes(root,'index',bytes({'test':1}));
    final p = pin('index',ct,'aux');
    final join = LibraryJoin.parse(joinCode(root,p));
    expect(join.root,root);
    expect(join.index.plainSize,bytes({'test':1}).length);
    expect(() => join.index.checkHeader(ct.sublist(0,v2HeaderSize)),returnsNormally);
    final changed = Uint8List.fromList(ct.sublist(0,v2HeaderSize))..[20] ^= 1;
    expect(() => join.index.checkHeader(changed),throwsFormatException);
    expect(() => LibraryJoin.parse(joinCode(root,{...p,'id':'../x'})),throwsFormatException);
    expect(() => LibraryJoin.parse(hexBytes(root)),throwsFormatException);
    join.clear();
    expect(join.root.every((x)=>x==0),isTrue);
  });

  test('pinned catalog, audio version and in-session removal are enforced', () async {
    final root = randomBytes(32);
    final audio = Uint8List.fromList([1,2,3,4]);
    final catalog = await sealBytes(root,'catalog',bytes({
      'tracks':{'legacy':{'t':'Original','sz':audio.length}},'sources':[]}));
    final archived = await sealBytes(root,'archive',bytes({'old':true}));
    final sealedAudio = await sealBytes(root,'legacy',audio);
    final idx = await sealBytes(root,'index',bytes({
      'version':1,'libraryId':'catalog','archiveId':'archive','trackIds':['legacy'],
      'objects':{'catalog':pin('catalog',catalog,'aux'),
        'archive':pin('archive',archived,'aux'),'legacy':pin('legacy',sealedAudio,'audio')}
    }));
    final fresh = await sealBytes(root,'fresh',audio);
    final freshPin = pin('fresh',fresh,'audio');
    final meta = base64Encode(await sealBytes(root,'fresh/meta',bytes({
      'audio':freshPin,'tags':{'t':'New','by':'a@example.test'}
    })));
    final objects = {'catalog':catalog,'archive':archived,'legacy':sealedAudio,
      'index':idx,'fresh':fresh};
    final snapshot = <String,dynamic>{
      'e2eeIndexId':'index','e2eeCatalogId':'catalog','e2eeArchiveId':'archive',
      'tracks':<String,dynamic>{
        'legacy':{'e2ee':true,'sz':audio.length,'m':sha256.convert(sealedAudio).toString()},
        'fresh':{'e2ee':true,'sz':audio.length,'m':freshPin['sha256'],'e2eeTrack':meta},
      }
    };
    bool lieAboutHeader=false;
    final client = MockClient((req) async {
      final path=req.url.path;
      if(path=='/v1/auth/login') {
        return http.Response(jsonEncode({'accessToken':'token','refreshToken':'refresh','user':{'id':'u'}}),200);
      }
      if(path=='/v1/library') return http.Response(jsonEncode({'snapshot':snapshot}),200);
      final id=path.split('/')[3];
      final ct=objects[id]!;
      final hash=sha256.convert(ct).toString();
      final kind=id=='legacy'||id=='fresh'?'audio':'aux';
      if(path.endsWith('/info')) {
        return http.Response(jsonEncode({'metadata':{'e2ee':true},'size':ct.length,
          'sha256':hash,'contentType':'application/octet-stream','kind':kind}),200);
      }
      final range=RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(req.headers['range']!)!;
      final a=int.parse(range[1]!),b=int.parse(range[2]!);
      final part=Uint8List.fromList(ct.sublist(a,b+1));
      if(lieAboutHeader&&id=='legacy'&&a==0) part[20]^=1;
      return http.Response.bytes(part,206,headers:{'content-range':'bytes $a-$b/${ct.length}',
        'etag':'"sha256-$hash"'});
    });
    final api=CaveyVpsApi(Uri.parse('https://cavey.example.test'),client:client);
    await api.login('user','password');
    final lib=EncryptedLibrary(api,LibraryJoin.parse(joinCode(root,pin('index',idx,'aux'))));
    final data=await lib.snapshot();
    expect(data['tracks']['legacy']['t'],'Original');
    expect(data['tracks']['fresh']['t'],'New');
    expect(await (await lib.reader('legacy')).all(),audio);
    final offline=Map<String,dynamic>.from(jsonDecode(jsonEncode(lib.offlineState(data))) as Map);
    final restarted=EncryptedLibrary(api,LibraryJoin.parse(joinCode(root,pin('index',idx,'aux'))));
    expect(restarted.restoreOffline(offline)['tracks']['fresh']['t'],'New');
    expect(restarted.pinFor('fresh')!.sha,freshPin['sha256']);
    final broken=Map<String,dynamic>.from(jsonDecode(jsonEncode(offline)) as Map);
    (broken['base']['tracks'] as Map).remove('fresh');
    expect(()=>restarted.restoreOffline(broken),throwsFormatException);
    lieAboutHeader=true;
    await expectLater(lib.reader('legacy'),throwsFormatException);
    lieAboutHeader=false;
    snapshot['e2eeCatalogId']='archive';
    await expectLater(lib.snapshot(),throwsFormatException);
    snapshot['e2eeCatalogId']='catalog';
    (snapshot['tracks'] as Map).remove('fresh');
    await expectLater(lib.snapshot(),throwsFormatException);
    await expectLater(restarted.snapshot(),throwsFormatException);
    restarted.clear();lib.clear();
    api.dispose();
  });
}
