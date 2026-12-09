import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import '../dl/service.dart';
import '../library.dart';
import '../tags.dart';
import 'e2ee.dart';
import 'journal.dart';
import 'windows_upload_queue.dart';

/// Downloader protocol v3 adapter. Only local source files from the validated
/// work directory are staged. All library writes are encrypted journal ops.
class VpsDownloadHost {
  final LibraryController library;
  final WindowsUploadQueue queue;
  final EncryptedJournal journal;
  final String identity;
  final void Function() onChanged;
  VpsDownloadHost(this.library,this.queue,this.journal,this.identity,this.onChanged);
  final _jobs= <DownloadJob,Set<String>>{};
  final _metadata=<String,Map<String,String>>{};
  final _folders=<DownloadJob,Map<String,String>>{};
  Future<void> _tail=Future.value();
  Future<T> _serial<T>(Future<T> Function() f){
    final next=_tail.then((_)=>f());
    _tail=next.then<void>((_){},onError:(Object _,StackTrace __){});
    return next;
  }
  Future<void> drain()=>_tail;
  void clear(){_jobs.clear();_metadata.clear();_folders.clear();}
  static String _text(Object? v,[int max=300]){
    final s=(v??'').toString().trim();return s.length>max?s.substring(0,max):s;
  }
  static String _match(String s)=>s.trim().toLowerCase().replaceAll(RegExp(r'\s+'),' ');
  Future<Object?> call(DownloadJob job,Map call,
    Future<File> Function(Object? path,{bool image}) file,void Function(String) log)=>_serial(()async{
    if(job.cancelRequested)throw StateError('Download cancelled');
    final mine=_jobs.putIfAbsent(job,()=>{});
    final folders=_folders.putIfAbsent(job,()=>{});
    final method=call['m'];
    switch(method){
      case 'existing':
        final title=_match(_text(call['title'])),artist=_match(_text(call['artist']));
        if(title.isEmpty||artist.isEmpty)return null;
        final t=library.existing(_text(call['artist']),_text(call['title']),
          album:_text(call['album']),duration:(call['duration'] as num?)?.toDouble());
        if(t!=null){if(_metadata.containsKey(t.id)&&t.by==identity)mine.add(t.id);
          return {'id':t.id,'artist':t.artist,'title':t.title};}
        // Pending tracks already staged during this downloader job.
        for(final e in _metadata.entries){
          if(!queue.contains(e.key)&&!library.data.tracks.containsKey(e.key))continue;
          if(_match(e.value['t']??'')==title&&_match(e.value['a']??'')==artist&&
            (_text(call['album']).isEmpty||_match(e.value['al']??'')==_match(_text(call['album'])))){
            return {'id':e.key,'artist':e.value['a'],'title':e.value['t']};
          }
        }
        return null;
      case 'folder':
        final name=_text(call['name']).replaceAll(RegExp(r'[/\\]'),'_');
        final id='folder-${hexBytes(randomBytes(12))}';
        folders[id]=name;
        return id;
      case 'upload':
        final source=await file(call['file']);
        final raf=await source.open();
        late final TrackTags tags;
        try{tags=parseTags(await raf.read(1024*1024),source.uri.pathSegments.last);}finally{await raf.close();}
        final fields=<String,String>{
          't':tags.title,'a':tags.artist,'al':tags.album,'aa':tags.albumArtist,'y':tags.year,
          if(tags.track!=null)'n':'${tags.track}',if(tags.disc!=null)'dn':'${tags.disc}',
          if(tags.pic!=null)'pic':jsonEncode([tags.pic!.offset,tags.pic!.length,tags.pic!.mime]),
          'us':job.provider??library.settings.downloadProvider,
          'path':_text(call['path']??folders[call['folderId']]??job.path,1000),
        };
        final digest=(await sha256.bind(source.openRead()).first).toString();
        final id=await queue.enqueue(source,fields,dedupeKey:digest);
        if(mine.add(id))job.deferred++;
        _metadata[id]=fields;
        log('Cavey VPS: аудио зашифровано и поставлено в постоянную очередь.');
        onChanged();
        return id;
      case 'enrich':
        final id=_text(call['trackId']);
        if(!mine.contains(id))throw const FormatException('Cannot edit another job');
        final m=call['meta'];
        if(m is! Map)throw const FormatException('Invalid metadata');
        final fields=<String,String>{};
        for(final e in const {'title':'t','artist':'a','album':'al','albumArtist':'aa','year':'y'}.entries){
          final v=_text(m[e.key]);if(v.isNotEmpty)fields[e.value]=v;
        }
        for(final e in const {'track':'n','disc':'dn'}.entries){
          final n=int.tryParse(_text(m[e.key]).split('/').first);
          if(n!=null&&n>0&&n<1000)fields[e.value]='$n';
        }
        final duration=m['duration'];
        if(duration is num&&duration.isFinite&&duration>0&&duration<86400)fields['d']='${(duration*1000).round()}';
        if((job.intoAlbum??'').isNotEmpty)fields['al']=job.intoAlbum!;
        if((job.intoAlbumArtist??'').isNotEmpty)fields['aa']=job.intoAlbumArtist!;
        if(fields.isNotEmpty){
          await journal.enqueue({'op':'editTrack','id':id,'fields':fields});
          _metadata[id]={...?_metadata[id],...fields};
        }
        if(call['coverFile'] is String){
          try{final cover=await file(call['coverFile'],image:true);await queue.enqueueImage(cover,id,'cv');}
          catch(_){log('Не удалось подготовить отдельную обложку; аудио сохранено.');}
        }
        onChanged();return true;
      case 'playlist':
        if(!job.makePlaylist)return {'id':'','created':false,'added':0};
        final name=_text(call['name']);
        if(name.isEmpty)throw const FormatException('Playlist name required');
        final ids=<String>{};
        for(final raw in (call['ids'] as List? ?? const [])){
          final id=_text(raw);
          if(mine.contains(id)||queue.contains(id)||library.data.tracks.containsKey(id))ids.add(id);
        }
        if(ids.isEmpty)return {'id':'','created':false,'added':0};
        final existing=library.data.playlists.where((p)=>p.by==identity&&_match(p.name)==_match(name)).firstOrNull;
        final id=existing?.id??'pl${hexBytes(randomBytes(16))}';
        if(existing==null){
          await journal.enqueue({'op':'createPlaylist','playlist':{'id':id,'name':name,'by':identity,
            'at':DateTime.now().millisecondsSinceEpoch,'items':<String>[]}});
        }
        final fresh=ids.where((t)=>!(existing?.items.contains(t)??false)).toList();
        if(fresh.isNotEmpty)await journal.enqueue({'op':'addToPlaylist','id':id,'items':fresh,'at':DateTime.now().millisecondsSinceEpoch});
        job.playlistId=id;job.playlistName=name;onChanged();
        return {'id':id,'created':existing==null,'added':fresh.length};
      case 'playlistCover':
        final id=_text(call['id']);
        if(id.isEmpty||id!=job.playlistId)throw const FormatException('Cannot edit another playlist');
        try{await queue.enqueueImage(await file(call['file'],image:true),'pl:$id','cv');}
        catch(_){log('Не удалось подготовить обложку плейлиста.');}
        onChanged();return true;
      default:
        throw const FormatException('Unsupported VPS downloader operation');
    }
  });
}
