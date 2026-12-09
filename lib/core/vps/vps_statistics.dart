import '../listen_ledger.dart';
import '../player.dart';
import '../social.dart' show Member, kListenVersion, listenStep;
import 'journal.dart';
import 'windows_vault.dart';
import 'vps_assets.dart';
import 'dart:convert';

/// Import old aggregates through the original Cavey merge rules. Do not sum
/// duplicate exports of one user/device. New increments are replayed once
/// from the authenticated operation journal.
class VpsStatistics {
  final String identity,profile;
  final WindowsVault vault;
  final VpsAssets assets;
  final EncryptedJournal journal;
  final PlayerController player;
  final Map<String,ListenCounts> _legacy={};
  final Map<String,List<int>> _unflushed={};
  String? _key,_track;
  Duration _pos=Duration.zero,_heard=Duration.zero;
  bool _counted=false,_closed=false;
  bool historyReady=false;
  VpsStatistics(this.identity,this.profile,this.vault,this.assets,this.journal,this.player);
  Future<void> start()async{
    final saved=await vault.read('history-$profile');
    if(saved!=null){
      for(final e in saved.entries){_legacy[e.key]=ListenCounts.fromJson(e.value);}
      historyReady=true;
    }
    player.position.addListener(_tick);
  }
  Future<void> importHistory()async{
    if(historyReady)return;
    final files=await assets.manifest();
    final snapshots=<Map<String,dynamic>>[];
    for(final e in files.entries){
      final name=e.value['name'];
      if(name is! String||!name.startsWith('user-')||!name.endsWith('.json'))continue;
      if(assets.library.pinFor(e.key)?.kind!='aux')continue;
      final j=jsonDecode(utf8.decode(await (await assets.reader(e.key)).all(maxBytes:32*1024*1024))) as Map;
      if(j['email'] is! String||j['email']=='')throw const FormatException('Invalid historical identity');
      if(((j['lv'] as num?)?.toInt()??0)<kListenVersion)continue;
      snapshots.add(Map<String,dynamic>.from(j));
    }
    // Merge device-aware copies first. Old aggregate-only copies are
    // conservative baselines, not additional plays.
    snapshots.sort((a,b)=>(b['dv'] is Map && (b['dv'] as Map).isNotEmpty?1:0)
      .compareTo(a['dv'] is Map && (a['dv'] as Map).isNotEmpty?1:0));
    final ledgers=<String,ListenLedger>{};
    for(final j in snapshots){
      final m=Member.fromJson(j);
      final ledger=ledgers.putIfAbsent(m.email,()=>ListenLedger('vps-import'));
      ledger.merge(ListenCounts(m.plays,m.time,m.totals,m.timeTotals),j['dv']);
    }
    final result=ledgers.map((email,ledger)=>MapEntry(email,ledger.total));
    await vault.write('history-$profile',result.map((email,c)=>MapEntry(email,c.toJson())));
    _legacy..clear()..addAll(result);historyReady=true;
  }
  void _tick(){
    if(_closed)return;
    final t=player.current,opened=player.openedAt;
    final pos=player.position.value;
    if(t==null||opened==null){_key=null;_pos=pos;return;}
    final key='${t.id}@${opened.microsecondsSinceEpoch}';
    if(_key!=key){_key=key;_track=t.id;_pos=pos;_heard=Duration.zero;_counted=false;return;}
    final step=listenStep(playing:player.playing,before:_pos,now:pos);_pos=pos;
    if(step<=Duration.zero)return;
    final day=DateTime.now().toIso8601String().substring(0,10);
    final entry=_unflushed.putIfAbsent('$day|${_track!}',()=>[0,0]);
    entry[1]+=step.inMilliseconds;_heard+=step;
    if(!_counted&&_heard>=const Duration(seconds:30)){entry[0]++;_counted=true;}
  }
  Future<void> _tail=Future.value();
  Future<void> flush(){
    final next=_tail.then((_)=>_flush());
    _tail=next.then<void>((_){},onError:(Object _,StackTrace __){});
    return next;
  }
  Future<void> _flush()async{
    // One delta per day/track. Move a copy into the durable journal before
    // subtracting it, so a failed local write does not lose counts.
    for(final key in _unflushed.keys.toList()){
      final live=_unflushed[key];if(live==null)continue;
      final plays=live[0],ms=live[1];if(plays==0&&ms==0)continue;
      final split=key.indexOf('|');
      await journal.enqueue({'op':'listenDelta','email':identity,'day':key.substring(0,split),
        'track':key.substring(split+1),'plays':plays,'ms':ms});
      live[0]-=plays;live[1]-=ms;
      if(live[0]==0&&live[1]==0)_unflushed.remove(key);
    }
  }
  Map<String,ListenCounts> totals(){
    final all=_legacy.map((k,v)=>MapEntry(k,v.copy()));
    for(final op in journal.operations){
      if(op['op']!='listenDelta')continue;
      final email=op['email'],day=op['day'],id=op['track'],plays=op['plays'],ms=op['ms'];
      if(email is! String||day is! String||id is! String||plays is! int||ms is! int||
          plays<0||ms<0||plays>1000000||ms>86400000||!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day))continue;
      final c=all.putIfAbsent(email,ListenCounts.new);
      c.add(ListenCounts({day:{id:plays}},{day:{id:ms}},{id:plays},{id:ms}));
    }
    for(final e in _unflushed.entries){
      final split=e.key.indexOf('|'),day=e.key.substring(0,e.key.indexOf('|')),id=e.key.substring(split+1);
      final c=all.putIfAbsent(identity,ListenCounts.new);
      c.add(ListenCounts({day:{id:e.value[0]}},{day:{id:e.value[1]}},{id:e.value[0]},{id:e.value[1]}));
    }
    return all;
  }
  Future<void> close()async{
    _closed=true;player.position.removeListener(_tick);await flush();
  }
}
