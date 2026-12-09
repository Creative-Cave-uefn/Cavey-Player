import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import '../jam.dart' show jamWindow, jamNeedsSeek;
import '../player.dart';
import 'api.dart';
import 'e2ee.dart';

final _roomRE=RegExp(r'^[a-f0-9]{32}$');

/// Independent room secret; neither the library root nor room key is sent to
/// the server. An invitation is a bearer secret, not a user-specific grant.
class VpsJamInvite {
  final String room,index;
  final Uint8List key;
  VpsJamInvite(this.room,this.index,this.key);
  String get code=>'CAVEYJAM1:${base64Url.encode(utf8.encode(jsonEncode({
    'room':room,'index':index,'key':hexBytes(key)})))}';
  factory VpsJamInvite.parse(String raw,String index){
    const prefix='CAVEYJAM1:';
    final s=raw.trim();
    if(!s.startsWith(prefix)||s.length>2048)throw const FormatException('Invalid Jam invitation');
    final j=jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(s.substring(prefix.length))))) as Map;
    if(j['index']!=index||j['room'] is! String||!_roomRE.hasMatch(j['room']))throw const FormatException('Wrong Jam library');
    return VpsJamInvite(j['room'] as String,index,rootFromHex(j['key'] as String));
  }
  String get domain=>'$index/jam/$room';
  void clear()=>key.fillRange(0,key.length,0);
}

class VpsJam extends ChangeNotifier {
  final CaveyVpsApi api;
  final PlayerController player;
  final String indexId,identity;
  VpsJam(this.api,this.player,this.indexId,this.identity);
  VpsJamInvite? _invite;
  bool host=false,_closed=false;
  int _seq=0;
  String? _lastCipher,_pendingCipher;
  Timer? _timer;
  Future<void>? _task;
  bool _saved=false;
  int? _oldXf;
  bool Function()? _oldEnded;
  String? error;
  String? hostName;
  bool get active=>_invite!=null;
  bool get following=>active&&!host;
  String? get code=>_invite?.code;

  Future<String> create()async{
    if(_closed||active)throw StateError('Jam already active');
    final invite=VpsJamInvite(hexBytes(randomBytes(16)),indexId,randomBytes(32));
    _invite=invite;host=true;_seq=0;_lastCipher=null;_pendingCipher=null;error=null;
    try{
      await _publish(create:true);
      hostName=identity;_start();
      return invite.code;
    }catch(_){_reset();rethrow;}
  }
  Future<void> join(String code)async{
    if(_closed||active)throw StateError('Jam already active');
    _invite=VpsJamInvite.parse(code,indexId);host=false;_seq=0;_lastCipher=null;error=null;
    _oldXf=player.jamXfSec;_oldEnded=player.jamOnEnded;_saved=true;
    // The host's position is authoritative; avoid independent early transitions.
    // AutoDJ settings and implementation are not modified.
    player.jamXfSec=0;player.jamOnEnded=()=>true;
    try{await _receive();_start();}
    catch(_){_reset();rethrow;}
  }
  void _start(){
    _timer=Timer.periodic(const Duration(milliseconds:1500),(_){
      if(_task!=null||_closed||!active)return;
      _task=_tick().whenComplete(()=>_task=null);
    });
    notifyListeners();
  }
  Future<void> _tick()async{
    try{
      if(host){await _publish();if(error!=null){error=null;notifyListeners();}}else{await _receive();}
    }on CaveyVpsException catch(e){
      if(e.status==404||e.status==403||e.status==401||e.status==409){
        if(following){try{await player.pause();}catch(_){}}
        _reset();error='Комната завершена или доступ отозван';notifyListeners();
      }else{error='Jam: ${e.code}';notifyListeners();}
    }on FormatException{
      if(following){try{await player.pause();}catch(_){}}
      _reset();error='Jam: нарушение целостности';notifyListeners();
    }catch(_){
      error='Jam: соединение потеряно';
      if(following){try{await player.pause();}catch(_){}}
      notifyListeners();
    }
  }
  Future<String> _seal(int seq)async{
    final (ids,idx)=jamWindow(player.queue,player.index);
    final data={'v':1,'seq':seq,'room':_invite!.room,'host':identity,
      'q':ids,'i':idx,'p':player.playing,'pos':player.position.value.inMilliseconds};
    return base64Encode(await sealBytes(_invite!.key,_invite!.domain,Uint8List.fromList(utf8.encode(jsonEncode(data)))));
  }
  Future<void> _publish({bool create=false})async{
    final invite=_invite!;
    final ct=_pendingCipher??=await _seal(_seq+1);
    // Retry the same ciphertext/base after a lost response. Server CAS makes
    // this idempotent and rejects a different write at the same sequence.
    final result=await api.request(create?'POST':'PUT','/v1/e2ee/jam/${invite.room}',
      body:{'base':_seq,'ciphertext':ct});
    if(result['id']!=invite.room||result['seq']!=_seq+1||result['ciphertext']!=ct){
      throw const FormatException('Invalid Jam acknowledgement');
    }
    _seq++;_lastCipher=ct;_pendingCipher=null;
  }
  Future<void> _receive()async{
    final invite=_invite!;
    final watch=Stopwatch()..start();
    final response=await api.request('GET','/v1/e2ee/jam/${invite.room}');
    watch.stop();
    final seq=response['seq'],ct=response['ciphertext'],now=response['now'],updated=response['updated'];
    if(response['id']!=invite.room||seq is! int||seq<1||seq<_seq||
      ct is! String||ct.length>88000||(seq==_seq&&ct!=_lastCipher)||
      now is! int||updated is! int||now<updated||now-updated>90000){
      throw const FormatException('Invalid or rolled-back Jam state');
    }
    final raw=await (await V2Reader.bytes(invite.key,invite.domain,base64Decode(ct))).all(maxBytes:65536);
    final j=jsonDecode(utf8.decode(raw)) as Map;
    final q=j['q'],i=j['i'],p=j['p'],pos=j['pos'],name=j['host'];
    if(j['v']!=1||j['seq']!=seq||j['room']!=invite.room||
       name is! String||name.length>254||q is! List||q.length>200||
       i is! int||p is! bool||pos is! int||pos<0||pos>86400000||
       (q.isEmpty?i!=-1:i<0||i>=q.length)||
       q.any((id)=>id is! String||!RegExp(r'^[A-Za-z0-9_-]{1,256}$').hasMatch(id))){
      throw const FormatException('Invalid authenticated Jam payload');
    }
    if(hostName!=null&&hostName!=name)throw const FormatException('Jam host changed');
    _seq=seq;_lastCipher=ct;hostName=name;
    if(q.isEmpty){await player.pause();error=null;notifyListeners();return;}
    final ids=List<String>.from(q),track=ids[i];
    if(!player.lib.data.tracks.containsKey(track)){
      await player.pause();error='Трек ещё не синхронизирован';notifyListeners();return;
    }
    // Server reports only transport age, never the clear position. Bounded
    // compensation avoids large seeks from a stale or delayed snapshot.
    final age=((now-updated)+(watch.elapsedMilliseconds~/2)).clamp(0,5000).toInt();
    final target=Duration(milliseconds:pos+(p?age:0));
    if(player.current?.id!=track||player.openedAt==null){
      await player.jamSet(ids,i,play:p,at:target);
    }else{
      if(!listEquals(player.queue,ids)||player.index!=i)player.jamSetQueueOnly(ids,i);
      if(jamNeedsSeek(player.position.value,target,tolerance:const Duration(milliseconds:1000)))await player.seek(target);
      if(p&&!player.playing)await player.play();
      if(!p&&player.playing)await player.pause();
    }
    error=null;notifyListeners();
  }
  void _reset(){
    _timer?.cancel();_timer=null;
    if(_saved){player.jamXfSec=_oldXf;player.jamOnEnded=_oldEnded;_saved=false;}
    _invite?.clear();_invite=null;_seq=0;_lastCipher=null;_pendingCipher=null;host=false;hostName=null;
  }
  Future<void> leave()async{
    _timer?.cancel();await _task;
    final invite=_invite;
    try{
      if(invite!=null&&host){try{await api.request('DELETE','/v1/e2ee/jam/${invite.room}');}catch(_){}}
      if(following){try{await player.pause();}catch(_){}}
    }finally{_reset();error=null;notifyListeners();}
  }
  Future<void> close()async{
    if(_closed)return;_closed=true;await leave();dispose();
  }
}
