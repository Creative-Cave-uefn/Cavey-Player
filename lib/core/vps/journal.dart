import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import '../models.dart';
import 'api.dart';
import 'e2ee.dart';
import 'trusted_inventory.dart';

const genesisHash = '0000000000000000000000000000000000000000000000000000000000000000';
final _hashRE=RegExp(r'^[0-9a-f]{64}$');
final _opRE=RegExp(r'^[0-9a-f]{32}$');

/// The caller persists this state locally before displaying acknowledged
/// edits or sending new ones. Only trusted-group operations are supported;
/// the shared key is not a per-user signature or ACL.
class JournalState {
  int seq;
  String hash;
  final List<Map<String,dynamic>> pending;
  List<Map<String,dynamic>>? verified;
  JournalState({this.seq=0,this.hash=genesisHash,List<Map<String,dynamic>>? pending,this.verified})
      : pending=pending??[];
  factory JournalState.fromJson(Map j) {
    final s=j['seq'],h=j['hash'];
    if(s is! int||s<0||h is! String||!_hashRE.hasMatch(h)||(s==0&&h!=genesisHash)) {
      throw const FormatException('Invalid checkpoint');
    }
    final p=<Map<String,dynamic>>[];
    final ids=<String>{};
    for(final raw in (j['pending'] as List? ?? const [])){
      final op=Map<String,dynamic>.from(raw as Map);
      if(op['oid'] is! String||!_opRE.hasMatch(op['oid'])||!ids.add(op['oid'])) {
        throw const FormatException('Invalid pending operation');
      }
      _validateOp(op);
      p.add(op);
    }
    final raw=j['verified'];
    List<Map<String,dynamic>>? verified;
    if(raw!=null){
      if(raw is! List||raw.length!=s||raw.length>100000)throw const FormatException('Invalid cached journal');
      verified=[for(final item in raw)Map<String,dynamic>.from(item as Map)];
      final seen=<String>{};
      for(final op in verified){
        if(op['oid'] is! String||!_opRE.hasMatch(op['oid'])||!seen.add(op['oid'])||!_allowed.contains(op['op'])){
          throw const FormatException('Invalid cached operation');
        }
        _validateOp(op);
      }
    }
    return JournalState(seq:s,hash:h,pending:p,verified:verified);
  }
  Map<String,dynamic> toJson()=>{'seq':seq,'hash':hash,'pending':pending,if(verified!=null)'verified':verified};
}

const _allowed = {'like','createPlaylist','renamePlaylist','deletePlaylist',
  'addToPlaylist','removeFromPlaylist','movePlaylistItem','editTrack','setMeta',
  'hideTrack','mergeTracks','unmergeTrack','renameSource','listenDelta','assetPin'};

/// New immutable image pins originate only in authenticated journal entries,
/// not in the server's object-info response.
class AssetBinding {
  final ObjectPin pin;
  final String target,field;
  AssetBinding._(this.pin,this.target,this.field);
  factory AssetBinding.fromOp(Map op){
    final p=ObjectPin.fromJson(op['pin'] as Map);
    final target=op['target'],field=op['field'];
    if(p.kind!='image'||p.plainSize<=0||p.plainSize>8*1024*1024||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(p.id)||op['oid']!=p.id||
        target is! String||target.isEmpty||target.length>1024||field is! String||
        !(target.startsWith('u:')?['av','bn'].contains(field):field=='cv')){
      throw const FormatException('Invalid authenticated image binding');
    }
    return AssetBinding._(p,target,field);
  }
  Map<String,dynamic> toOperation()=>{'op':'setMeta','oid':pin.id,
    'meta':{target:{field:pin.id}}};
}

void _validateOp(Map op){
  if(!_allowed.contains(op['op']))throw const FormatException('Unsupported operation');
  if(op['op']=='assetPin')AssetBinding.fromOp(op);
}

/// Full replay is deliberately bounded for the pilot; compaction and per-user
/// private scopes are subsequent work. An honest server serializes CAS writes;
/// AEAD authenticates every predecessor, sequence and operation.
class EncryptedJournal {
  final CaveyVpsApi api;
  final Uint8List root;
  final String indexId;
  final JournalState state;
  final Future<void> Function(JournalState) persist;
  final List<Map<String,dynamic>> _ops=[];
  final Map<String,Map<String,dynamic>> _seen={};
  int _seq=0;
  String _hash=genesisHash;
  Future<void> _tail=Future.value();
  EncryptedJournal(this.api,this.root,this.indexId,this.state,this.persist){
    // DPAPI-authenticated local state only. Legacy checkpoints replay from zero.
    final cached=state.verified;
    if(cached!=null){
      _ops.addAll(cached);
      for(final op in cached){_seen[op['oid'] as String]=op;}
      _seq=state.seq;_hash=state.hash;
    }
  }
  Iterable<Map<String,dynamic>> get operations sync*{
    yield* _ops;
    for(final op in state.pending){if(!_seen.containsKey(op['oid']))yield op;}
  }
  int get pendingCount=>state.pending.length;
  Future<T> _serial<T>(Future<T> Function() f){
    final next=_tail.then((_)=>f());
    _tail=next.then<void>((_){},onError:(Object _,StackTrace __){});
    return next;
  }
  String _domain(String id)=>'$indexId/journal/$id';
  // IDs plus canonical operation JSON are stable through process restarts.
  bool _same(Map a,Map b)=>jsonEncode(a)==jsonEncode(b);

  Future<void> _pull() async {
    var cursor=_seq, chain=_hash;
    final added=<Map<String,dynamic>>[];
    final newSeen=<String,Map<String,dynamic>>{};
    if(cursor>100000) throw const FormatException('Journal compaction required');
    var pages=0;
    while(true){
      if(++pages>3200) throw const FormatException('Journal too large');
      final page=await api.request('GET','/v1/e2ee/journal',query:{'after':'$cursor'});
      final head=page['head'],headHash=page['hash'];
      if(head is! int||head<cursor||head<state.seq||head>100000||
          headHash is! String||!_hashRE.hasMatch(headHash)){
        throw const FormatException('Journal rollback or invalid head');
      }
      final rows=page['entries'] as List;
      if(rows.length>32||(cursor<head&&rows.isEmpty))throw const FormatException('Incomplete journal');
      for(final raw in rows){
        final j=raw as Map;
        final id=j['id'],seq=j['seq'],prev=j['previous'],hash=j['hash'],ct=j['ciphertext'];
        if(id is! String||!_opRE.hasMatch(id)||(_seen.containsKey(id)||newSeen.containsKey(id))||
            seq!=cursor+1||prev!=chain||hash is! String||!_hashRE.hasMatch(hash)||
            ct is! String||ct.length>90000||cursor>=head){
          throw const FormatException('Journal sequence mismatch');
        }
        final cipher=base64Decode(ct);
        if(sha256.convert(cipher).toString()!=hash)throw const FormatException('Journal hash mismatch');
        final clear=await (await V2Reader.bytes(root,_domain(id),cipher)).all(maxBytes:65536);
        final body=jsonDecode(utf8.decode(clear)) as Map;
        final op=Map<String,dynamic>.from(body['op'] as Map);
        if(body['v']!=1||body['seq']!=seq||body['previous']!=prev||
            op['oid']!=id||!_allowed.contains(op['op'])){
          throw const FormatException('Invalid authenticated operation');
        }
        _validateOp(op);
        if(seq==state.seq&&hash!=state.hash)throw const FormatException('Journal fork detected');
        // Validate own ambiguous retries before dropping durable pending.
        for(final pending in state.pending){
          if(pending['oid']==id&&!_same(pending,op))throw const FormatException('Pending operation differs');
        }
        added.add(op);newSeen[id]=op;cursor=seq as int;chain=hash;
      }
      if(cursor==head){
        if(chain!=headHash||(cursor==state.seq&&chain!=state.hash)){
          throw const FormatException('Journal head mismatch');
        }
        break;
      }
    }
    // A restart replays from zero and checks the old durable checkpoint en route.
    final previousSeq=state.seq,previousHash=state.hash,previousVerified=state.verified;
    final previousPending=List<Map<String,dynamic>>.of(state.pending);
    state.seq=cursor;state.hash=chain;state.verified=[..._ops,...added];
    state.pending.removeWhere((op)=>_seen.containsKey(op['oid'])||newSeen.containsKey(op['oid']));
    try{await persist(state);}catch(_){
      state.seq=previousSeq;state.hash=previousHash;state.verified=previousVerified;
      state.pending..clear()..addAll(previousPending);rethrow;
    }
    _seq=cursor;_hash=chain;_ops.addAll(added);_seen.addAll(newSeen);
  }

  Future<void> pull()=>_serial(_pull);
  Future<void> enqueue(Map<String,dynamic> operation,{String? operationId})=>_serial(() async{
    final op=Map<String,dynamic>.from(jsonDecode(jsonEncode(operation)) as Map);
    final id=operationId??hexBytes(randomBytes(16));
    if(!_opRE.hasMatch(id))throw const FormatException('Invalid operation ID');
    op['oid']=id;
    _validateOp(op);
    final existing=_seen[id]??state.pending.where((p)=>p['oid']==id).firstOrNull;
    if(existing!=null){
      if(!_same(existing,op))throw const FormatException('Operation ID reused');
      return;
    }
    if(state.pending.length>=1000)throw StateError('Pending queue full');
    if(utf8.encode(jsonEncode(op)).length>60000)throw const FormatException('Operation too large');
    state.pending.add(op);
    try{await persist(state);}catch(_){state.pending.removeLast();rethrow;}
  });

  Future<void> flush()=>_serial(() async{
    await _pull();
    var conflicts=0;
    while(state.pending.isNotEmpty){
      final op=state.pending.first;
      final id=op['oid'] as String;
      final body={'v':1,'seq':_seq+1,'previous':_hash,'op':op};
      final ct=await sealBytes(root,_domain(id),Uint8List.fromList(utf8.encode(jsonEncode(body))));
      try{
        await api.request('POST','/v1/e2ee/journal',body:{
          'id':id,'base':_seq,'previous':_hash,'ciphertext':base64Encode(ct),
        });
      } on CaveyVpsException catch(e){
        if(e.status!=409||++conflicts>5)rethrow;
        await _pull();continue;
      }
      // Never discard pending from an unverified POST response. Read it back.
      await _pull();
      if(!_seen.containsKey(id))throw const FormatException('Committed operation not visible');
      conflicts=0;
    }
  });
  Iterable<ObjectPin> get assetPins sync*{
    for(final op in operations){if(op['op']=='assetPin')yield AssetBinding.fromOp(op).pin;}
  }
  LibraryData project(Map<String,dynamic> base){
    // Use existing Cavey reducer; preserve old IDs and overlay operations.
    final result=LibraryData.fromJson(base);
    for(final op in operations){
      if(op['op']=='assetPin'){result.apply(AssetBinding.fromOp(op).toOperation());}
      else if(op['op']!='listenDelta'){result.apply(Map<String,dynamic>.from(op));}
    }
    return result;
  }
}
).hasMatch(p.id)||op['oid']!=p.id||
        target is! String||target.isEmpty||target.length>1024||field is! String||
        !(target.startsWith('u:')?['av','bn'].contains(field):field=='cv')){
      throw const FormatException('Invalid authenticated image binding');
    }
    return AssetBinding._(p,target,field);
  }
  Map<String,dynamic> toOperation()=>{'op':'setMeta','oid':pin.id,
    'meta':{target:{field:pin.id}}};
}

void _validateOp(Map op){
  if(!_allowed.contains(op['op']))throw const FormatException('Unsupported operation');
  if(op['op']=='assetPin')AssetBinding.fromOp(op);
}

/// Full replay is deliberately bounded for the pilot; compaction and per-user
/// private scopes are subsequent work. An honest server serializes CAS writes;
/// AEAD authenticates every predecessor, sequence and operation.
class EncryptedJournal {
  final CaveyVpsApi api;
  final Uint8List root;
  final String indexId;
  final JournalState state;
  final Future<void> Function(JournalState) persist;
  final List<Map<String,dynamic>> _ops=[];
  final Map<String,Map<String,dynamic>> _seen={};
  int _seq=0;
  String _hash=genesisHash;
  Future<void> _tail=Future.value();
  EncryptedJournal(this.api,this.root,this.indexId,this.state,this.persist){
    // DPAPI-authenticated local state only. Legacy checkpoints replay from zero.
    final cached=state.verified;
    if(cached!=null){
      _ops.addAll(cached);
      for(final op in cached){_seen[op['oid'] as String]=op;}
      _seq=state.seq;_hash=state.hash;
    }
  }
  Iterable<Map<String,dynamic>> get operations sync*{
    yield* _ops;
    for(final op in state.pending){if(!_seen.containsKey(op['oid']))yield op;}
  }
  int get pendingCount=>state.pending.length;
  Future<T> _serial<T>(Future<T> Function() f){
    final next=_tail.then((_)=>f());
    _tail=next.then<void>((_){},onError:(Object _,StackTrace __){});
    return next;
  }
  String _domain(String id)=>'$indexId/journal/$id';
  // IDs plus canonical operation JSON are stable through process restarts.
  bool _same(Map a,Map b)=>jsonEncode(a)==jsonEncode(b);

  Future<void> _pull() async {
    var cursor=_seq, chain=_hash;
    final added=<Map<String,dynamic>>[];
    final newSeen=<String,Map<String,dynamic>>{};
    if(cursor>100000) throw const FormatException('Journal compaction required');
    var pages=0;
    while(true){
      if(++pages>3200) throw const FormatException('Journal too large');
      final page=await api.request('GET','/v1/e2ee/journal',query:{'after':'$cursor'});
      final head=page['head'],headHash=page['hash'];
      if(head is! int||head<cursor||head<state.seq||head>100000||
          headHash is! String||!_hashRE.hasMatch(headHash)){
        throw const FormatException('Journal rollback or invalid head');
      }
      final rows=page['entries'] as List;
      if(rows.length>32||(cursor<head&&rows.isEmpty))throw const FormatException('Incomplete journal');
      for(final raw in rows){
        final j=raw as Map;
        final id=j['id'],seq=j['seq'],prev=j['previous'],hash=j['hash'],ct=j['ciphertext'];
        if(id is! String||!_opRE.hasMatch(id)||(_seen.containsKey(id)||newSeen.containsKey(id))||
            seq!=cursor+1||prev!=chain||hash is! String||!_hashRE.hasMatch(hash)||
            ct is! String||ct.length>90000||cursor>=head){
          throw const FormatException('Journal sequence mismatch');
        }
        final cipher=base64Decode(ct);
        if(sha256.convert(cipher).toString()!=hash)throw const FormatException('Journal hash mismatch');
        final clear=await (await V2Reader.bytes(root,_domain(id),cipher)).all(maxBytes:65536);
        final body=jsonDecode(utf8.decode(clear)) as Map;
        final op=Map<String,dynamic>.from(body['op'] as Map);
        if(body['v']!=1||body['seq']!=seq||body['previous']!=prev||
            op['oid']!=id||!_allowed.contains(op['op'])){
          throw const FormatException('Invalid authenticated operation');
        }
        if(seq==state.seq&&hash!=state.hash)throw const FormatException('Journal fork detected');
        // Validate own ambiguous retries before dropping durable pending.
        for(final pending in state.pending){
          if(pending['oid']==id&&!_same(pending,op))throw const FormatException('Pending operation differs');
        }
        added.add(op);newSeen[id]=op;cursor=seq as int;chain=hash;
      }
      if(cursor==head){
        if(chain!=headHash||(cursor==state.seq&&chain!=state.hash)){
          throw const FormatException('Journal head mismatch');
        }
        break;
      }
    }
    // A restart replays from zero and checks the old durable checkpoint en route.
    final previousSeq=state.seq,previousHash=state.hash,previousVerified=state.verified;
    final previousPending=List<Map<String,dynamic>>.of(state.pending);
    state.seq=cursor;state.hash=chain;state.verified=[..._ops,...added];
    state.pending.removeWhere((op)=>_seen.containsKey(op['oid'])||newSeen.containsKey(op['oid']));
    try{await persist(state);}catch(_){
      state.seq=previousSeq;state.hash=previousHash;state.verified=previousVerified;
      state.pending..clear()..addAll(previousPending);rethrow;
    }
    _seq=cursor;_hash=chain;_ops.addAll(added);_seen.addAll(newSeen);
  }

  Future<void> pull()=>_serial(_pull);
  Future<void> enqueue(Map<String,dynamic> operation)=>_serial(() async{
    if(!_allowed.contains(operation['op']))throw const FormatException('Unsupported operation');
    if(state.pending.length>=1000)throw StateError('Pending queue full');
    final op=Map<String,dynamic>.from(jsonDecode(jsonEncode(operation)) as Map);
    op['oid']=hexBytes(randomBytes(16));
    if(utf8.encode(jsonEncode(op)).length>60000)throw const FormatException('Operation too large');
    state.pending.add(op);
    try{await persist(state);}catch(_){state.pending.removeLast();rethrow;}
  });

  Future<void> flush()=>_serial(() async{
    await _pull();
    var conflicts=0;
    while(state.pending.isNotEmpty){
      final op=state.pending.first;
      final id=op['oid'] as String;
      final body={'v':1,'seq':_seq+1,'previous':_hash,'op':op};
      final ct=await sealBytes(root,_domain(id),Uint8List.fromList(utf8.encode(jsonEncode(body))));
      try{
        await api.request('POST','/v1/e2ee/journal',body:{
          'id':id,'base':_seq,'previous':_hash,'ciphertext':base64Encode(ct),
        });
      } on CaveyVpsException catch(e){
        if(e.status!=409||++conflicts>5)rethrow;
        await _pull();continue;
      }
      // Never discard pending from an unverified POST response. Read it back.
      await _pull();
      if(!_seen.containsKey(id))throw const FormatException('Committed operation not visible');
      conflicts=0;
    }
  });
  LibraryData project(Map<String,dynamic> base){
    // Use existing Cavey reducer; preserve old IDs and overlay operations.
    final result=LibraryData.fromJson(base);
    for(final op in operations){if(op['op']!='listenDelta')result.apply(Map<String,dynamic>.from(op));}
    return result;
  }
}
