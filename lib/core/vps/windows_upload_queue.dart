import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'api.dart';
import 'e2ee.dart';
import 'encrypted_library.dart';
import 'trusted_inventory.dart';
import 'windows_vault.dart';
import 'journal.dart';
import '../covers.dart';

/// Persistent Windows upload queue. Stage only ciphertext; DPAPI protects the
/// queue index. A restart resumes the same immutable object ID and bytes.
class WindowsUploadQueue {
  final Directory dir;
  final WindowsVault vault;
  final String profile,identity;
  final EncryptedLibrary library;
  final EncryptedJournal? journal;
  final _items=<Map<String,dynamic>>[];
  Future<void> _tail=Future.value();
  Future<T> _serial<T>(Future<T> Function() task){final next=_tail.then((_)=>task());
    _tail=next.then<void>((_){},onError:(Object _,StackTrace __){});return next;}
  Future<void> drain()=>_tail;
  List<String> get ids=>[for(final row in _items)(row['pin'] as Map)['id'] as String];
  bool contains(String id)=>ids.contains(id);
  WindowsUploadQueue(this.dir,this.vault,this.profile,this.identity,this.library,{this.journal});
  int get count=>_items.length;
  String get _name=>'uploads-$profile';
  File _file(String id)=>File('${dir.path}${Platform.pathSeparator}$id.ct');
  Future<void> start()async{
    await dir.create(recursive:true);
    final state=await vault.read(_name);
    for(final item in (state?['items'] as List? ?? const [])){
      final row=Map<String,dynamic>.from(item as Map);
      final pin=ObjectPin.fromJson(row['pin'] as Map);
      if(!['audio','image'].contains(pin.kind)||!RegExp(r'^[a-f0-9]{32}$').hasMatch(pin.id)||(pin.kind=='audio'&&row['meta'] is! String)||
         (pin.kind=='image'&&(journal==null||row['target'] is! String||row['field'] is! String))||
         _items.any((x)=>(x['pin'] as Map)['id']==pin.id))throw const FormatException('Invalid upload queue');
      if(pin.kind=='image')AssetBinding.fromOp({'oid':pin.id,'pin':pin.toJson(),'target':row['target'],'field':row['field']});
      _items.add(row);
    }
    final referenced=_items.map((e)=>(e['pin'] as Map)['id']).toSet();
    await for(final f in dir.list(followLinks:false)){
      if(f is! File)continue;
      final n=f.uri.pathSegments.last;
      if(RegExp(r'^[a-f0-9]{32}\.part$').hasMatch(n)||
          (RegExp(r'^[a-f0-9]{32}\.ct$').hasMatch(n)&&!referenced.contains(n.split('.').first))){
        await f.delete();
      }
    }
  }
  Future<void> _save()=>vault.write(_name,{'items':_items});
  Future<String> enqueue(File source,Map<String,String> tags,{String? dedupeKey})=>_serial(()async{
    if(dedupeKey!=null){for(final row in _items){if(row['dedupe']==dedupeKey)return (row['pin'] as Map)['id'] as String;}}
    if(_items.length>=100)throw StateError('Upload queue full');
    final n=await source.length();
    final reserved=_items.fold<int>(0,(sum,item)=>sum+((item['pin'] as Map)['size'] as int));
    if(n<=0||storedSize(n)>1024*1024*1024||reserved+storedSize(n)>4*1024*1024*1024)throw StateError('Upload staging limit');
    final id=hexBytes(randomBytes(16));
    final tmp=File('${dir.path}${Platform.pathSeparator}$id.part');
    final target=_file(id);
    try{
      await sealFile(library.root,id,source,tmp);
      final hash=(await sha256.bind(tmp.openRead()).first).toString();
      final f=await tmp.open();
      final Uint8List header;
      try{header=await f.read(v2HeaderSize);}finally{await f.close();}
      final pin=ObjectPin.fromJson({'id':id,'sha256':hash,'size':await tmp.length(),
        'header':hexBytes(header),'kind':'audio'});
      final now=DateTime.now().toUtc().toIso8601String();
      final meta=base64Encode(await sealBytes(library.root,'$id/meta',Uint8List.fromList(utf8.encode(jsonEncode({
        'audio':pin.toJson(),'tags':{...tags,'by':identity,'ca':now,'ua':now,'us':tags['us']??'manual'}
      })))));
      if(meta.length>87000)throw const FormatException('Metadata too large');
      await tmp.rename(target.path);
      _items.add({'pin':pin.toJson(),'meta':meta,if(dedupeKey!=null)'dedupe':dedupeKey});
      try{await _save();}catch(_){_items.removeLast();await target.delete();rethrow;}
      return id;
    }finally{if(await tmp.exists())await tmp.delete();}
  });
  Future<String> enqueueImage(File source,String target,String field)=>_serial(()async{
    if(journal==null)throw StateError('Image journal unavailable');
    if(_items.length>=100)throw StateError('Upload queue full');
    final n=await source.length();
    final reserved=_items.fold<int>(0,(sum,item)=>sum+((item['pin'] as Map)['size'] as int));
    if(n<=0||n>8*1024*1024||reserved+storedSize(n)>4*1024*1024*1024)throw StateError('Image staging limit');
    final input=await source.open();
    late final Uint8List clear;
    try{clear=await input.read(8*1024*1024+1);}finally{await input.close();}
    if(clear.length!=n||!CoverService.looksLikeImage(clear))throw const FormatException('Unsupported image');
    final id=hexBytes(randomBytes(16)),tmp=File('${dir.path}${Platform.pathSeparator}$id.part');
    final staged=_file(id);
    try{
      final ct=await sealBytes(library.root,id,clear);
      final pin=ObjectPin.fromJson({'id':id,'sha256':sha256.convert(ct).toString(),'size':ct.length,
        'header':hexBytes(ct.sublist(0,v2HeaderSize)),'kind':'image'});
      AssetBinding.fromOp({'oid':id,'pin':pin.toJson(),'target':target,'field':field});
      await tmp.writeAsBytes(ct,flush:true);await tmp.rename(staged.path);
      _items.add({'pin':pin.toJson(),'target':target,'field':field});
      try{await _save();}catch(_){_items.removeLast();await staged.delete();rethrow;}
      return id;
    }finally{
      clear.fillRange(0,clear.length,0);
      if(await tmp.exists())await tmp.delete();
    }
  });
  Future<void> flush()=>_serial(()async{
      while(_items.isNotEmpty){
        final row=_items.first,pin=ObjectPin.fromJson(_items.first['pin'] as Map);
        final id=pin.id,meta=row['meta'] as String?;
        final local=_file(id),api=library.api;
        if(!await local.exists()||await local.length()!=pin.size||
            (await sha256.bind(local.openRead()).first).toString()!=pin.sha)throw const FormatException('Upload staging damaged');
        var status=await api.binary('HEAD','/v1/uploads/$id');
        if(status.statusCode==404){
          try{
            await api.request('POST','/v1/uploads',body:{'objectId':id,'size':pin.size,'sha256':pin.sha,
              'kind':pin.kind,'contentType':'application/octet-stream','metadata':{'e2ee':true,if(meta!=null)'e2eeTrack':meta}});
          }on CaveyVpsException catch(e){if(e.status!=409)rethrow;}
          status=await api.binary('HEAD','/v1/uploads/$id');
        }
        if(status.statusCode!=204||int.tryParse(status.headers['upload-length']??'')!=pin.size){
          throw const FormatException('Upload session does not match staging');
        }
        var offset=int.parse(status.headers['upload-offset']!);
        if(offset<0||offset>pin.size)throw const FormatException('Invalid upload offset');
        if(status.headers['upload-complete']!='true'){
          final f=await local.open();
          try{
            while(offset<pin.size){
              await f.setPosition(offset);
              final block=await f.read(4*1024*1024);
              if(block.isEmpty)throw const FormatException('Staging truncated');
              final res=await api.binary('PATCH','/v1/uploads/$id',
                headers:{'Upload-Offset':'$offset','Content-Type':'application/octet-stream'},bytes:block);
              if(res.statusCode!=204||int.tryParse(res.headers['upload-offset']??'')!=offset+block.length){
                throw const CaveyVpsException(409,'upload_retry_required');
              }
              offset+=block.length;
            }
          }finally{await f.close();}
          await api.request('POST','/v1/uploads/$id/complete');
        }
        final info=await api.request('GET','/v1/media/$id/info');
        if(info['sha256']!=pin.sha||info['size']!=pin.size||info['kind']!=pin.kind||info['contentType']!='application/octet-stream'||
            (info['metadata'] as Map?)?['e2ee']!=true||(info['metadata'] as Map?)?['e2eeTrack']!=meta){
          throw const FormatException('Completed object differs from queue');
        }
        // Confirm publication in the authenticated catalog before removing the
        // only local staging copy; a missing/changed track stops the queue.
        if(pin.kind=='image'){
          // Journal is durable before deleting staging. The image ID is also
          // the op ID, so a crash after enqueue cannot reapply an older cover.
          final j=journal!;
          await j.enqueue({'op':'assetPin','pin':pin.toJson(),'target':row['target'],'field':row['field']},operationId:id);
          library.installAssetPins(j.assetPins);
        }else{
          final base=await library.snapshot();
          if(library.pinFor(id)?.same(pin)!=true)throw const FormatException('Uploaded track not visible');
          await vault.write('catalog-$profile',library.offlineState(base));
        }
        _items.removeAt(0);
        try{await _save();}catch(_){_items.insert(0,row);rethrow;}
        await local.delete();
      }
  });
}
