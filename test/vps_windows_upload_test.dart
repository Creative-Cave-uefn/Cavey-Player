import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:cave_player/core/vps/api.dart';
import 'package:cave_player/core/vps/e2ee.dart';
import 'package:cave_player/core/vps/encrypted_library.dart';
import 'package:cave_player/core/vps/trusted_inventory.dart';
import 'package:cave_player/core/vps/windows_upload_queue.dart';
import 'package:cave_player/core/vps/windows_vault.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String,dynamic> pin(String id,Uint8List ct,String kind)=>{'id':id,'size':ct.length,
  'sha256':sha256.convert(ct).toString(),'header':hexBytes(ct.sublist(0,v2HeaderSize)),'kind':kind};
Uint8List jsonBytes(Object v)=>Uint8List.fromList(utf8.encode(jsonEncode(v)));

void main(){
 test('Windows upload queue resumes exact ciphertext and authenticates published tags',()async{
  final dir=await Directory.systemTemp.createTemp('cavey-queue-test-');
  try{
   final root=randomBytes(32);
   final catalog=await sealBytes(root,'catalog',jsonBytes({'tracks':{},'sources':[]}));
   final archive=await sealBytes(root,'archive',jsonBytes({'version':1,'complete':true,'files':[]}));
   final idx=await sealBytes(root,'index',jsonBytes({'version':1,'libraryId':'catalog','archiveId':'archive',
    'trackIds':[],'objects':{'catalog':pin('catalog',catalog,'aux'),'archive':pin('archive',archive,'aux')}}));
   final joinCode='CAVEYJOIN1:${base64Url.encode(jsonBytes({'v':1,'root':hexBytes(root),'index':pin('index',idx,'aux')}))}';
   final objects={'catalog':catalog,'archive':archive,'index':idx};
   Map<String,dynamic>? upload;
   final bytes=BytesBuilder(copy:false);
   bool completed=false,dropReply=true;
   final client=MockClient((req)async{
    http.Response json(Object v,[int code=200])=>http.Response(jsonEncode(v),code);
    final path=req.url.path;
    if(path=='/v1/auth/login')return json({'accessToken':'a','refreshToken':'r','user':{'id':'u'}});
    if(path=='/v1/uploads'&&req.method=='POST'){
     upload=Map<String,dynamic>.from(jsonDecode(req.body) as Map);
     return json({'id':upload!['objectId'],'offset':0},201);
    }
    if(path.startsWith('/v1/uploads/')){
     if(req.method=='HEAD')return upload==null?http.Response('',404):http.Response('',204,headers:{
       'upload-length':'${upload!['size']}','upload-offset':'${bytes.length}','upload-complete':'$completed'});
     if(req.method=='PATCH'){
      expect(int.parse(req.headers['upload-offset']!),bytes.length);
      bytes.add(req.bodyBytes);
      if(dropReply){dropReply=false;throw const SocketException('lost reply');}
      return http.Response('',204,headers:{'upload-offset':'${bytes.length}'});
     }
     if(path.endsWith('/complete')){
      final ct=bytes.toBytes();
      expect(sha256.convert(ct).toString(),upload!['sha256']);
      objects[upload!['objectId'] as String]=ct;completed=true;
      return json({'id':upload!['objectId']},201);
     }
    }
    if(path=='/v1/library'){
     return json({'snapshot':{'e2eeIndexId':'index','e2eeCatalogId':'catalog','e2eeArchiveId':'archive',
       'tracks':{if(completed)upload!['objectId']:{'e2ee':true,'sz':v2ChunkSize+100,'m':upload!['sha256'],
          'e2eeTrack':upload!['metadata']['e2eeTrack']}}}});
    }
    final id=path.split('/')[3],ct=objects[id]!;
    final hash=sha256.convert(ct).toString(),audio=completed&&id==upload!['objectId'];
    if(path.endsWith('/info'))return json({'metadata':audio?upload!['metadata']:{'e2ee':true},
      'size':ct.length,'sha256':hash,'contentType':'application/octet-stream','kind':audio?'audio':'aux'});
    final range=RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(req.headers['range']!)!;
    final a=int.parse(range[1]!),b=int.parse(range[2]!);
    return http.Response.bytes(ct.sublist(a,b+1),206,headers:{'content-range':'bytes $a-$b/${ct.length}',
      'etag':'"sha256-$hash"'});
   });
   final api=CaveyVpsApi(Uri.parse('https://cavey.example.test'),client:client);
   await api.login('user','password');
   final lib=EncryptedLibrary(api,LibraryJoin.parse(joinCode));
   await lib.snapshot();
   final vault=WindowsVault(Directory('${dir.path}/vault'));
   final staging=Directory('${dir.path}/uploads');
   final file=File('${dir.path}/original.flac');
   final source=Uint8List.fromList(List.generate(v2ChunkSize+100,(i)=>i%256));
   await file.writeAsBytes(source);
   var queue=WindowsUploadQueue(staging,vault,'profile','user',lib);
   await queue.start();
   final digest=sha256.convert(source).toString();
   final first=queue.enqueue(file,{'t':'Private Title'},dedupeKey:digest);
   final second=queue.enqueue(file,{'t':'Private Title'},dedupeKey:digest);
   final id=await first;
   expect(await second,id);
   expect(queue.count,1);
   await file.delete(); // the source is no longer needed
   await expectLater(queue.flush(),throwsA(isA<SocketException>()));
   expect(queue.count,1);
   queue=WindowsUploadQueue(staging,vault,'profile','user',lib);
   await queue.start();
   await queue.flush();
   expect(queue.count,0);
   expect((await lib.snapshot())['tracks'][id]['t'],'Private Title');
   expect(await (await lib.reader(id)).all(),source);
   expect(await staging.list().toList(),isEmpty);
   api.dispose();lib.clear();
  }finally{await dir.delete(recursive:true);}
 },skip:!Platform.isWindows);
}
