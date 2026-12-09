import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'e2ee.dart';
import 'encrypted_library.dart';
import 'trusted_inventory.dart';

/// Immutable, authenticated ciphertext cache. No decrypted media on disk.
/// Cache is scoped to the Windows profile, origin, catalog and account.
class WindowsCipherCache {
  final Directory dir;
  final EncryptedLibrary library;
  final int limit;
  final _active=<String,Future<void>>{};
  bool _closed=false;
  final _inUse=<String>{};
  WindowsCipherCache(this.dir,this.library,this.limit);
  File _file(ObjectPin p)=>File('${dir.path}${Platform.pathSeparator}${p.sha}.ct');
  bool has(String id){
    final p=library.pinFor(id);
    return p!=null&&_file(p).existsSync();
  }
  Future<V2Reader?> open(String id)async{
    final p=library.pinFor(id);
    if(p==null)return null;
    final f=_file(p);
    if(!await f.exists())return null;
    if(await f.length()!=p.size){await f.delete();return null;}
    try{
      final r=await V2Reader.open(library.root,id,p.size,(a,b)async{
        final file=await f.open();
        try{
          await file.setPosition(a);
          final data=await file.read(b-a);
          if(data.length!=b-a)throw const FormatException('Truncated local ciphertext');
          if(a==0&&b==v2HeaderSize)p.checkHeader(data);
          return data;
        }finally{await file.close();}
      });
      // Authenticate the first record before treating the file as usable.
      await r.read(0,min(r.plainSize,v2ChunkSize)).drain<void>();
      await f.setLastModified(DateTime.now());
      _inUse.add(p.sha);
      return r;
    }catch(_){
      if(await f.exists())await f.delete();
      return null;
    }
  }
  Future<void> cache(String id){
    final p=library.pinFor(id);
    if(_closed||p==null||p.size>limit||limit<=0)return Future.value();
    final pending=_active[p.sha];
    if(pending!=null)return pending;
    // At most one background transfer; requests arriving while busy may retry.
    if(_active.isNotEmpty)return Future.value();
    final work=_download(p);
    _active[p.sha]=work;
    return work.whenComplete(()=>_active.remove(p.sha));
  }
  Future<void> _download(ObjectPin p)async{
    await dir.create(recursive:true);
    final target=_file(p);
    if(await target.exists()&&await target.length()==p.size)return;
    // Reserve room including in-progress bytes; evict only complete old cache.
    final files=<File>[];
    var used=0;
    await for(final e in dir.list(followLinks:false)){
      if(e is File&&RegExp(r'^[a-f0-9]{64}\.ct$').hasMatch(e.uri.pathSegments.last)){
        files.add(e);used+=await e.length();
      }else if(e is File&&e.path.endsWith('.partial')){await e.delete();}
    }
    files.sort((a,b)=>a.lastModifiedSync().compareTo(b.lastModifiedSync()));
    for(final f in files){
      if(used+p.size<=limit)break;
      if(_inUse.contains(f.uri.pathSegments.last.split('.').first))continue;
      try{final n=await f.length();await f.delete();used-=n;}catch(_){}
    }
    if(used+p.size>limit)return;
    final tmp=File('${target.path}.partial');
    final out=await tmp.open(mode:FileMode.write);
    try{
      for(var offset=0;offset<p.size;){
        if(_closed)throw StateError('Cache closed');
        final end=min(offset+1024*1024,p.size);
        final data=await library.api.range(p.id,offset,end,p.size,p.sha);
        if(offset==0)p.checkHeader(Uint8List.sublistView(data,0,v2HeaderSize));
        await out.writeFrom(data);offset=end;
      }
      await out.flush();
    }catch(_){await out.close();if(await tmp.exists())await tmp.delete();rethrow;}
    await out.close();
    try{
      if(_closed||await tmp.length()!=p.size||
        (await sha256.bind(tmp.openRead()).first).toString()!=p.sha) {
        throw const FormatException('Cache digest mismatch');
      }
      await tmp.rename(target.path);
    }finally{if(await tmp.exists())await tmp.delete();}
  }
  Future<void> close()async{
    _closed=true;
    _inUse.clear();
    await Future.wait(_active.values.map((f)=>f.catchError((Object _){})));
  }
}
