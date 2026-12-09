import 'dart:convert';
import 'dart:typed_data';
import '../player.dart';
import 'api.dart';
import 'e2ee.dart';

class VpsPresence {
  final CaveyVpsApi api;
  final Uint8List root;
  final String indexId,identity;
  final PlayerController player;
  VpsPresence(this.api,this.root,this.indexId,this.identity,this.player);
  final Map<String,Map<String,dynamic>> members={};
  String _domain(String uid)=>'$indexId/presence/$uid';
  Future<void> refresh({required String nickname,required bool publish})async{
    final user=api.session?.user['id'];
    if(user is! String)return;
    if(publish){
      final t=player.current;
      final now=DateTime.now().toUtc().millisecondsSinceEpoch;
      final clear={'v':1,'uid':user,'email':identity,'name':nickname,'at':now,
        if(t!=null&&player.playing)'track':t.id};
      final ct=base64Encode(await sealBytes(root,_domain(user),Uint8List.fromList(utf8.encode(jsonEncode(clear)))));
      try{await api.request('PUT','/v1/e2ee/presence',body:{'ciphertext':ct});}
      on CaveyVpsException catch(e){if(e.status!=429)rethrow;}
    }
    final res=await api.request('GET','/v1/e2ee/presence');
    final at=res['now'];
    if(at is! int)throw const FormatException('Invalid presence timestamp');
    final next=<String,Map<String,dynamic>>{};
    final entries=res['entries'] as List;
    if(entries.length>128)throw const FormatException('Too many presence entries');
    for(final raw in entries){
      try{
        final row=raw as Map,uid=row['userId'],cipher=row['ciphertext'],updated=row['updated'];
        if(uid is! String||!RegExp(r'^[a-f0-9]{32}$').hasMatch(uid)||
          cipher is! String||cipher.length>11000||updated is! int||at-updated<0||at-updated>45000)continue;
        final clear=await (await V2Reader.bytes(root,_domain(uid),base64Decode(cipher))).all(maxBytes:8192);
        final data=Map<String,dynamic>.from(jsonDecode(utf8.decode(clear)) as Map);
        if(data['v']!=1||data['uid']!=uid||data['email'] is! String||data['name'] is! String||
           (data['email'] as String).length>254||(data['name'] as String).length>300)continue;
        next[uid]=data;
      }catch(_){/* A bad peer status must not block other peers. */}
    }
    members..clear()..addAll(next);
  }
  void clear()=>members.clear();
}
