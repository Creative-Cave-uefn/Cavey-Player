import 'dart:convert';
import 'dart:io';
import 'package:cave_player/core/vps/api.dart';
import 'package:cave_player/core/vps/e2ee.dart';
import 'package:cave_player/core/vps/journal.dart';
import 'package:cave_player/core/vps/windows_vault.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main(){
 test('encrypted journal persists, replays conflicts and detects rollback',() async{
  final root=randomBytes(32);
  final rows=<Map<String,dynamic>>[];
  bool failAfterWrite=false,offline=false;
  http.Response response(Object data,[int status=200])=>http.Response(jsonEncode(data),status);
  final client=MockClient((req)async{
   if(req.url.path=='/v1/auth/login')return response({'accessToken':'a','refreshToken':'r','user':{'id':'u'}});
   if(offline)throw const SocketException('offline');
   if(req.method=='GET'){
    final after=int.parse(req.url.queryParameters['after']!);
    if(after>rows.length)return response({'error':'journal_cursor_ahead'},409);
    return response({'head':rows.length,'hash':rows.isEmpty?genesisHash:rows.last['hash'],
     'entries':rows.skip(after).take(32).toList()});
   }
   final j=jsonDecode(req.body) as Map;
   final head=rows.isEmpty?genesisHash:rows.last['hash'];
   if(j['base']!=rows.length||j['previous']!=head)return response({'error':'journal_conflict'},409);
   final row=<String,dynamic>{'seq':rows.length+1,'id':j['id'],'previous':head,
    'hash':sha256.convert(base64Decode(j['ciphertext'] as String)).toString(),'ciphertext':j['ciphertext']};
   rows.add(row);
   if(failAfterWrite){failAfterWrite=false;throw const SocketException('lost reply');}
   return response(row,201);
  });
  final api=CaveyVpsApi(Uri.parse('https://cavey.example.test'),client:client);
  await api.login('u','password');
  var persisted=<String,dynamic>{};
  final j=EncryptedJournal(api,root,'index',JournalState(),(s)async{
   persisted=Map<String,dynamic>.from(jsonDecode(jsonEncode(s.toJson())) as Map);
  });
  final base=<String,dynamic>{'tracks':{'t':{'t':'Track','s':'s'}}};
  await j.enqueue({'op':'like','id':'t','email':'user','on':true,'ts':1});
  expect((persisted['pending'] as List).length,1);
  expect(j.project(base).likes['t'],contains('user'));
  offline=true;
  await expectLater(j.flush(),throwsA(anything));
  expect(j.pendingCount,1);
  offline=false;failAfterWrite=true;
  await expectLater(j.flush(),throwsA(anything));
  expect(rows.length,1);expect(j.pendingCount,1);
  await j.flush();expect(j.pendingCount,0);expect(rows.length,1);
  expect(persisted['seq'],1);
  final restored=EncryptedJournal(api,root,'index',JournalState.fromJson(persisted),(_)async{});
  expect(restored.project(base).likes['t'],contains('user')); // no network yet
  await restored.pull();
  expect(restored.project(base).likes['t'],contains('user'));
  await restored.enqueue({'op':'listenDelta','email':'user','day':'2026-12-09','track':'t','plays':1,'ms':32000});
  expect(restored.operations.where((op)=>op['op']=='listenDelta').length,1);
  expect(restored.project(base).tracks['t']!.title,'Track');
  final different=EncryptedJournal(api,root,'index',JournalState(seq:1,hash:List.filled(64,'f').join()),(_)async{});
  await expectLater(different.pull(),throwsFormatException);
  rows.clear();
  await expectLater(restored.pull(),throwsFormatExceptionOrApi());
  api.dispose();
 });
 test('DPAPI encrypted vault round trip and replacement',()async{
  final dir=await Directory.systemTemp.createTemp('cavey-vault-test-');
  try{
   final vault=WindowsVault(dir);
   await vault.write('profile',{'secret':'test secret 1'});
   expect(await vault.read('profile'),{'secret':'test secret 1'});
   final raw=await File('${dir.path}${Platform.pathSeparator}profile.dpapi').readAsBytes();
   expect(utf8.decode(raw,allowMalformed:true),isNot(contains('test secret 1')));
   await vault.write('profile',{'secret':'test secret 2'});
   expect(await vault.read('profile'),{'secret':'test secret 2'});
   await vault.delete('profile');
   expect(await vault.read('profile'),isNull);
  }finally{await dir.delete(recursive:true);}
 },skip:!Platform.isWindows);
}
Matcher throwsFormatExceptionOrApi()=>throwsA(anyOf(isA<FormatException>(),isA<CaveyVpsException>()));
