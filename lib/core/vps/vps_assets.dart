import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import '../models.dart';
import '../covers.dart';
import '../lyrics.dart';
import '../lyric_sources.dart';
import 'e2ee.dart';
import 'encrypted_library.dart';
import 'windows_cipher_cache.dart';

/// Original names/parents are read only from the encrypted archived manifest.
/// No external metadata or lyric provider is contacted by this service.
class VpsAssets {
  final EncryptedLibrary library;
  final WindowsCipherCache disk;
  VpsAssets(this.library,this.disk);
  Future<Map<String,Map<String,dynamic>>>? _manifest;
  final _pending=<String,Future<Uint8List?>>{};
  final _imageCache=<String,Uint8List>{};
  int _imageBytes=0;
  int _generation=0;
  static const _imageBudget=24*1024*1024;
  Future<Uint8List?> _cachedImage(String key,Future<Uint8List?> Function() load) {
    final old=_imageCache.remove(key);
    if(old!=null){_imageCache[key]=old;return Future.value(old);}
    final pending=_pending[key];if(pending!=null)return pending;
    final generation=_generation;
    late final Future<Uint8List?> f;
    f=Future<Uint8List?>.sync(load).then((b){
      if(generation==_generation&&b!=null&&b.length<=_imageBudget){
        _imageBytes-=_imageCache.remove(key)?.length??0;
        _imageCache[key]=b;_imageBytes+=b.length;
        while(_imageBytes>_imageBudget||_imageCache.length>48){
          _imageBytes-=_imageCache.remove(_imageCache.keys.first)!.length;
        }
      }
      return b;
    }).whenComplete((){if(identical(_pending[key],f))_pending.remove(key);});
    _pending[key]=f;return f;
  }
  final _lyrics=<String,Future<Lyrics?>>{};
  Future<V2Reader> reader(String id)async=>await disk.open(id)??await library.reader(id);
  Future<Uint8List> range(String id,int start,int end)async{
    final r=await reader(id);
    if(start<0||end<=start||end>r.plainSize||end-start>20*1024*1024)throw const FormatException('Invalid asset range');
    final b=BytesBuilder(copy:false);
    await for(final part in r.read(start,end)){b.add(part);}
    return b.takeBytes();
  }
  Future<Map<String,Map<String,dynamic>>> manifest()async{
    final old=_manifest;if(old!=null)return old;
    final next=()async{
      final id=library.archiveId;
      if(id==null)throw StateError('Archive unavailable');
      final raw=jsonDecode(utf8.decode(await (await reader(id)).all(maxBytes:128*1024*1024))) as Map;
      if(raw['version']!=1||raw['complete']!=true)throw const FormatException('Invalid archived manifest');
      return <String,Map<String,dynamic>>{
        for(final e in raw['files'] as List)(e as Map)['id'] as String:Map<String,dynamic>.from(e['metadata'] as Map? ?? {}),
      };
    }();
    _manifest=next;
    try{return await next;}catch(_){if(identical(_manifest,next))_manifest=null;rethrow;}
  }
  Future<Uint8List?> image(String? id){
    if(id==null||id.isEmpty||library.pinFor(id)?.kind!='image')return Future.value(null);
    return _cachedImage('asset:$id',()async{
      final bytes=await (await reader(id)).all(maxBytes:8*1024*1024);
      return CoverService.looksLikeImage(bytes)?bytes:null;
    });
  }
  Future<Uint8List?> cover(Track track,{String? albumCover})async{
    for(final id in [track.customCover,albumCover,track.cover]){
      final b=await image(id);
      if(b!=null)return b;
    }
    final pic=track.pic;
    if(pic==null||pic.length<=0||pic.length>8*1024*1024)return null;
    return _cachedImage('embedded:${track.id}|${track.modified}|${pic.offset}|${pic.length}',()async{
      final b=await range(track.id,pic.offset,pic.offset+pic.length);
      return CoverService.looksLikeImage(b)?b:null;
    });
  }
  Future<Lyrics?> lyrics(Track t){
    final key='${t.id}|${t.modified}';
    final old=_lyrics[key];if(old!=null)return old;
    final f=()async{
      final files=await manifest();
      final meta=files[t.id];
      final name=meta?['name'] as String? ?? '';
      final dot=name.lastIndexOf('.');
      final base=dot>0?name.substring(0,dot):name;
      final parents=(meta?['parents'] as List? ?? const []).toSet();
      if(base.isNotEmpty&&parents.isNotEmpty){
        for(final ext in ['lrc','ass','txt']){
          for(final e in files.entries){
            if(e.value['name']!='$base.$ext'||!(e.value['parents'] as List? ?? const []).any(parents.contains))continue;
            if(library.pinFor(e.key)?.kind!='aux')continue;
            final text=utf8.decode(await (await reader(e.key)).all(maxBytes:2*1024*1024),allowMalformed:true);
            final source=ext=='ass'?SourceText(LyricKind.ass,text):
              ext=='txt'&&text.contains('#BPM')?SourceText(LyricKind.ultrastar,text):LyricFiles.classify(text);
            final ly=source?.parse();
            if(ly!=null)return ly;
          }
        }
      }
      final r=await reader(t.id);
      final b=await range(t.id,0,min(r.plainSize,1024*1024));
      return LyricFiles.embedded(b)?.parse();
    }();
    _lyrics[key]=f;while(_lyrics.length>16){_lyrics.remove(_lyrics.keys.first);}
    unawaitedFailure(f,()=>_lyrics.remove(key));return f;
  }
  void clear(){_generation++;_pending.clear();_imageCache.clear();_imageBytes=0;_lyrics.clear();_manifest=null;}
}
void unawaitedFailure<T>(Future<T> f,void Function() onFailure){
  f.then<void>((_){},onError:(Object _,StackTrace __){onFailure();});
}
