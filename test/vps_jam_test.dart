import 'dart:convert';
import 'dart:typed_data';
import 'package:cave_player/core/player.dart';
import 'package:cave_player/core/vps/api.dart';
import 'package:cave_player/core/vps/e2ee.dart';
import 'package:cave_player/core/vps/vps_jam.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Player implements PlayerController {
 @override List<String> queue=[];
 @override int get index=>-1;
 @override bool get playing=>false;
 @override final position=ValueNotifier(Duration.zero);
 @override int? jamXfSec;
 @override bool Function()? jamOnEnded;
 int paused=0;
 @override Future<void> pause()async{paused++;}
 @override dynamic noSuchMethod(Invocation i)=>super.noSuchMethod(i);
}

void main(){
 test('room code is library-scoped and room secret is independent',()async{
  final invite=VpsJamInvite(List.filled(32,'a').join(),'index',randomBytes(32));
  final copy=VpsJamInvite.parse(invite.code,'index');
  expect(copy.key,invite.key);
  expect(copy.room,invite.room);
  expect(()=>VpsJamInvite.parse(invite.code,'other'),throwsFormatException);
  final ct=await sealBytes(invite.key,invite.domain,Uint8List.fromList(utf8.encode('private state')));
  final reader=await V2Reader.bytes(copy.key,copy.domain,ct);
  expect(utf8.decode(await reader.all()),'private state');
  final other=await V2Reader.bytes(randomBytes(32),copy.domain,ct);
  await expectLater(other.all(),throwsA(anything));
  copy.clear();expect(copy.key.every((x)=>x==0),isTrue);
  invite.clear();
 });
 test('host creates opaque room; listener validates, leaves, and restores player hooks',()async{
  Map<String,dynamic>? state;
  String? room;
  final client=MockClient((req)async{
   http.Response response(Object v,[int code=200])=>http.Response(jsonEncode(v),code);
   if(req.url.path=='/v1/auth/login')return response({'accessToken':'a','refreshToken':'r','user':{'id':'u'}});
   final id=req.url.pathSegments.last;
   if(req.method=='POST'){
    final b=jsonDecode(req.body) as Map;
    expect(b.keys.toSet(),{'base','ciphertext'});expect(b['base'],0);
    room=id;
    final now=DateTime.now().millisecondsSinceEpoch;
    state={'id':id,'seq':1,'ciphertext':b['ciphertext'],'updated':now,'now':now};
    return response(state!,201);
   }
   if(req.method=='GET')return response(state!);
   if(req.method=='DELETE'){state=null;return http.Response('',204);}
   throw StateError('Unexpected request');
  });
  final api=CaveyVpsApi(Uri.parse('https://cavey.example.test'),client:client);
  await api.login('u','password');
  final hostPlayer=_Player(),guestPlayer=_Player()..jamXfSec=5;
  final host=VpsJam(api,hostPlayer,'index','owner@example.net');
  final guest=VpsJam(api,guestPlayer,'index','guest');
  final code=await host.create();
  expect(room,isNotNull);
  expect(state!['ciphertext'],isNot(contains('owner@example.net')));
  await guest.join(code);
  expect(guest.following,isTrue);expect(guest.hostName,'owner@example.net');
  expect(guestPlayer.jamXfSec,0);expect(guestPlayer.jamOnEnded!(),isTrue);
  await guest.leave();
  expect(guestPlayer.jamXfSec,5);expect(guestPlayer.jamOnEnded,isNull);
  await guest.close();await host.close();
  expect(state,isNull);api.dispose();
  hostPlayer.position.dispose();guestPlayer.position.dispose();
 });
}
