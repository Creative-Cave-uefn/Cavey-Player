import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_player/core/vps/e2ee.dart';
void main(){
 test('Go/Python interoperability vector and object binding',() async {
  final key=rootFromHex('000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f');
  const hex='434156455930322100040000000000000000000f000102030405060708090a0b0c0d0e0fdeab09f7c392b66f39edcc63d7831b060bef850b4d176472af3cbaed4b0fa8';
  final ct=Uint8List.fromList(List.generate(hex.length~/2,(i)=>int.parse(hex.substring(i*2,i*2+2),radix:16)));
  final r=await V2Reader.bytes(key,'fixture',ct);
  expect(utf8.decode(await r.all()),'Cavey lossless!');
  final wrong=await V2Reader.bytes(key,'other',ct);
  await expectLater(wrong.all(),throwsA(anything));
  ct[v2HeaderSize]^=1;
  await expectLater(r.all(),throwsA(anything));
 });
 test('cross-record ranges are exact and randomized',() async {
  final key=randomBytes(32);
  final src=Uint8List.fromList(List.generate(v2ChunkSize+512,(i)=>i%256));
  final ct=await sealBytes(key,'track',src);
  expect(ct.length,storedSize(src.length));
  expect(await sealBytes(key,'track',src),isNot(ct));
  final r=await V2Reader.bytes(key,'track',ct);
  final pieces=await r.read(v2ChunkSize-8,v2ChunkSize+10).expand((b)=>b).toList();
  expect(pieces,src.sublist(v2ChunkSize-8,v2ChunkSize+10));
 });
}
