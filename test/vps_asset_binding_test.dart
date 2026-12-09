import 'dart:typed_data';
import 'package:cave_player/core/vps/api.dart';
import 'package:cave_player/core/vps/e2ee.dart';
import 'package:cave_player/core/vps/journal.dart';
import 'package:cave_player/core/vps/trusted_inventory.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main(){
 test('authenticated image binding survives local replay and duplicate enqueue',()async{
  final root=randomBytes(32),id=hexBytes(randomBytes(16));
  final ct=await sealBytes(root,id,Uint8List.fromList([1,2,3,4]));
  final pin=ObjectPin.fromJson({'id':id,'kind':'image','size':ct.length,
    'sha256':sha256.convert(ct).toString(),'header':hexBytes(ct.sublist(0,v2HeaderSize))});
  final api=CaveyVpsApi(Uri.parse('https://cavey.example.test'));
  final state=JournalState();
  final j=EncryptedJournal(api,root,'index',state,(_)async{});
  final op=<String,dynamic>{'op':'assetPin','pin':pin.toJson(),'target':'track','field':'cv'};
  await j.enqueue(op,operationId:id);
  await j.enqueue(op,operationId:id);
  expect(j.pendingCount,1);
  expect(j.assetPins.single.same(pin),isTrue);
  final base=<String,dynamic>{'tracks':{'track':{'t':'Title','s':'s'}}};
  expect(j.project(base).tracks['track']!.customCover,id);
  await expectLater(j.enqueue({...op,'target':'other'},operationId:id),throwsFormatException);
  await expectLater(j.enqueue({...op,'field':'av'},operationId:id),throwsFormatException);
  final restored=EncryptedJournal(api,root,'index',JournalState.fromJson(state.toJson()),(_)async{});
  expect(restored.assetPins.single.same(pin),isTrue);
  expect(restored.project(base).tracks['track']!.customCover,id);
  api.dispose();
 });
}
