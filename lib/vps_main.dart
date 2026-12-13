// Experimental Windows-only VPS UI. Existing Google mode is untouched.
// Uses the same PlayerController/AudioEngine and LibraryData reducer as Cavey.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard,ClipboardData;
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:path_provider/path_provider.dart';
import 'dart:typed_data' show Uint8List;
import 'package:google_fonts/google_fonts.dart';
import 'core/tags.dart';
import 'core/perf.dart';
import 'core/lyrics.dart';
import 'core/vps/vps_assets.dart';
import 'core/vps/vps_statistics.dart';
import 'core/vps/windows_upload_queue.dart';
import 'core/dl/service.dart';
import 'core/vps/vps_download_host.dart';
import 'core/vps/vps_jam.dart';
import 'core/vps/vps_presence.dart';
import 'ui/theme.dart';
import 'core/models.dart';
import 'core/player.dart';
import 'core/vps/api.dart';
import 'core/vps/e2ee.dart';
import 'core/vps/encrypted_library.dart';
import 'core/vps/journal.dart';
import 'core/vps/trusted_inventory.dart';
import 'core/vps/windows_player.dart';
import 'core/vps/windows_vault.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PerfLog.configureImageCache();
  if(!Platform.isWindows){
    runApp(const MaterialApp(home:Scaffold(body:Center(child:Text('VPS desktop preview requires Windows.')))));
    return;
  }
  MediaKit.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching=false;
  final support=await getApplicationSupportDirectory();
  final dir=Directory('${support.path}${Platform.pathSeparator}cavey_vps_windows');
  await dir.create(recursive:true);
  // Separate profile and single process writer; never open Google AppStore.
  final lock=await File('${dir.path}${Platform.pathSeparator}instance.lock').open(mode:FileMode.append);
  try{await lock.lock(FileLock.exclusive);}catch(_){await lock.close();return;}
  runApp(MaterialApp(title:'Cavey VPS Desktop',theme:buildTheme(),
    home:VpsDesktop(dir:dir,lock:lock)));
}

class VpsDesktop extends StatefulWidget {
  final Directory dir;
  final RandomAccessFile lock;
  const VpsDesktop({super.key,required this.dir,required this.lock});
  @override
  State<VpsDesktop> createState()=>_VpsDesktopState();
}
class _VpsDesktopState extends State<VpsDesktop> {
  late final WindowsVault _vault=WindowsVault(Directory('${widget.dir.path}${Platform.pathSeparator}vault'));
  final _server=TextEditingController(),_identifier=TextEditingController(),_password=TextEditingController(),
      _code=TextEditingController(),_search=TextEditingController();
  bool _remember=true,_busy=false,_closing=false;
  String? _error,_playlist,_group;
  String _section='tracks';
  CaveyVpsApi? _api;
  EncryptedLibrary? _encrypted;
  EncryptedJournal? _journal;
  WindowsPlayerCore? _core;
  Map<String,dynamic>? _base;
  Timer? _timer;
  String _identity='';
  String _message='';
  String? _profile,_refreshToken;
  bool _offline=false;
  VpsAssets? _assets;
  VpsStatistics? _stats;
  WindowsUploadQueue? _uploads;
  DownloadService? _downloads;
  VpsDownloadHost? _downloadHost;
  VpsJam? _jam;
  VpsPresence? _presence;
  String get _nickname=>_core?.library.data.edits['u:$_identity']?['nick']??_identity;
  bool get _following=>_jam?.following??false;
  void _jamChanged(){if(mounted&&!_closing)setState((){});}
  Map<String,dynamic>? _savedSession;
  bool _networkError(Object e)=>e is SocketException||e is TimeoutException;

  @override
  void initState(){super.initState();unawaited(_restore());}

  Future<void> _run(Future<void> Function() work)async{
    if(_busy||_closing)return;
    setState((){_busy=true;_error=null;});
    try{await work();}catch(e){
      if(mounted)setState(()=>_error=e is CaveyVpsException?'Сервер: ${e.code}':
        'Операция не выполнена. Проверьте подключение, код и целостность данных.');
    }finally{if(mounted)setState(()=>_busy=false);}
  }
  Future<void> _restore()=>_run(() async{
    final saved=await _vault.read('session');
    if(saved==null)return;
    _server.text=saved['origin'] as String;
    _identifier.text=saved['identifier'] as String;
    _savedSession=saved;
    await _connect(saved['code'] as String,refresh:saved['refresh'] as String);
  });
  Future<void> _login()=>_run(()async{
    final code=_code.text.trim();
    final pw=_password.text;
    _code.clear();_password.clear();
    _savedSession=null;
    if(!_remember)await _vault.delete('session');
    await _connect(code,password:pw);
  });
  Future<void> _connect(String code,{String? refresh,String? password})async{
    final origin=_server.text.trim(),identifier=_identifier.text.trim();
    final join=LibraryJoin.parse(code);
    CaveyVpsApi? api;
    EncryptedLibrary? encrypted;
    WindowsPlayerCore? core;
    VpsStatistics? statistics;
    try{
      final client=CaveyVpsApi(Uri.parse(origin));api=client;
      final library=EncryptedLibrary(client,join);encrypted=library;
      Map<String,dynamic>? previous=refresh!=null?_savedSession:null;
      String profileFor(String uid)=>sha256.convert(utf8.encode('${client.origin}|${join.index.id}|$uid')).toString();
      Future<void> save(CaveyVpsSession s)async{
        final uid=s.user['id'] as String;
        final identity=(s.user['email']??s.user['username']) as String;
        if(previous?['uid']!=null&&previous!['uid']!=uid)throw const FormatException('Account changed');
        final record=<String,dynamic>{'origin':origin,'identifier':identifier,'code':code,
          'refresh':s.refreshToken,'uid':uid,'identity':identity,'profile':profileFor(uid)};
        if(_remember)await _vault.write('session',record);
        previous=record;_savedSession=record;_refreshToken=s.refreshToken;
      }
      if(refresh!=null)client.onSession=save;
      late String profile,identity;
      late Map<String,dynamic> base;
      late EncryptedJournal journal;
      Future<EncryptedJournal> loadJournal(String p)async{
        final state=JournalState.fromJson(await _vault.read('journal-$p')??{'seq':0,'hash':genesisHash});
        return EncryptedJournal(client,join.root,join.index.id,state,(s)=>_vault.write('journal-$p',s.toJson()));
      }
      var offline=false;
      try{
        final session=refresh==null?await client.login(identifier,password!):await client.restore(refresh);
        final uid=session.user['id'] as String;
        identity=(session.user['email']??session.user['username']) as String;
        profile=profileFor(uid);
        final mode=await client.request('GET','/v1/security');
        if(mode['e2eeRequired']!=true)throw const FormatException('Encrypted mode required');
        // Load previous pins first; detect disappearance of newer media across restarts.
        final cached=await _vault.read('catalog-$profile');
        if(cached!=null)library.restoreOffline(cached);
        base=await library.snapshot();
        journal=await loadJournal(profile);
        await journal.pull();
        await _vault.write('catalog-$profile',library.offlineState(base));
        await save(client.session!);
        client.onSession=save;
      }catch(e){
        // No fallback on rejected credentials, certificate, AEAD or rollback errors.
        if(!_networkError(e)||refresh==null||previous==null||previous!['uid'] is! String)rethrow;
        final saved=previous!;
        profile=profileFor(saved['uid'] as String);
        if(saved['profile']!=profile||saved['identity'] is! String)rethrow;
        identity=saved['identity'] as String;
        final cached=await _vault.read('catalog-$profile');
        if(cached==null)rethrow;
        base=library.restoreOffline(cached);
        journal=await loadJournal(profile);
        if(journal.state.seq>0&&journal.state.verified==null)rethrow;
        offline=true;
        _refreshToken=saved['refresh'] as String;
        client.onSession=save;
      }
      library.installAssetPins(journal.assetPins);
      core=await WindowsPlayerCore.create(library,_vault,profile,widget.dir,journal.project(base));
      final assets=VpsAssets(library,core.playback.disk);
      statistics=VpsStatistics(identity,profile,_vault,assets,journal,core.player);
      await statistics.start();
      final uploads=WindowsUploadQueue(Directory('${widget.dir.path}${Platform.pathSeparator}uploads-$profile'),_vault,profile,identity,library,journal:journal);
      await uploads.start();
      if(!mounted||_closing){await statistics.close();await core.close();library.clear();client.dispose();return;}
      _api=client;_encrypted=library;_journal=journal;_core=core;_base=base;_identity=identity;
      _profile=profile;_assets=assets;_stats=statistics;_uploads=uploads;_offline=offline;
      final host=VpsDownloadHost(core.library,uploads,journal,identity,(){
        if(!mounted||_closing||_core==null||_base==null)return;
        _core!.update(journal.project(_base!));setState(()=>_message='Загрузчик: файл в защищённой очереди');
      });
      _jam=VpsJam(client,core.player,join.index.id,identity)..addListener(_jamChanged);
      _presence=VpsPresence(client,join.root,join.index.id,identity,core.player);
      _downloadHost=host;
      _downloads=DownloadService(core.library,Directory('${widget.dir.path}${Platform.pathSeparator}downloader-$profile'),alternateHost:host.call);
      _timer?.cancel();
      _timer=Timer.periodic(const Duration(seconds:12),(_){if(mounted&&!_busy&&!_closing)unawaited(_run(_sync));});
      setState(()=>_message=offline?'Офлайн · сохранённая библиотека':'Подключено');
    }catch(_){
      if(statistics!=null)await statistics.close();
      if(core!=null)await core.close();
      encrypted?.clear();join.clear();api?.dispose();rethrow;
    }
  }

  Future<void> _sync()async{
    final j=_journal!,e=_encrypted!;
    await _stats?.flush();
    try{
      if(_api!.session==null){
        final token=_refreshToken;
        if(token==null)throw const CaveyVpsException(401,'login_required');
        await _api!.restore(token);
      }
      final mode=await _api!.request('GET','/v1/security');
      if(mode['e2eeRequired']!=true)throw const FormatException('Encrypted mode required');
      await j.flush();
      Object? uploadError;
      try{await _uploads?.flush();}catch(e){if(_networkError(e))rethrow;uploadError=e;}
      await j.flush();
      e.installAssetPins(j.assetPins);
      final base=await e.snapshot();
      await _vault.write('catalog-${_profile!}',e.offlineState(base));
      _base=base;_core!.update(j.project(base));
      _offline=false;
      try{
        await _presence?.refresh(nickname:_nickname,publish:_core!.library.settings.viewOf('vps.presence','0')=='1');
      }catch(_){_presence?.clear();}
      if(mounted)setState(()=>_message=uploadError==null?'Синхронизировано':'Библиотека синхронизирована · очередь загрузок требует повторной попытки');
    }catch(error){
      if(_networkError(error)){
        _offline=true;_presence?.clear();
        if(mounted)setState(()=>_message='Офлайн · изменения сохранены локально');
        return;
      }
      rethrow;
    }
  }
  Future<void> _op(Map<String,dynamic> op)=>_run(()async{
    final j=_journal!;
    await j.enqueue(op);
    _core!.update(j.project(_base!));
    if(mounted)setState(()=>_message='Правка сохранена локально');
    await _sync();
  });
  Future<void> _upload()=>_run(()async{
    final selected=await openFiles(acceptedTypeGroups:[const XTypeGroup(label:'Audio',extensions:['mp3','flac','m4a','wav','ogg','opus','aac','wma','ape','wv','aiff'])]);
    var done=0;
    for(final item in selected){
      final file=File(item.path),input=await file.open();
      final Uint8List head;
      try{head=await input.read(1024*1024);}finally{await input.close();}
      final tags=parseTags(head,item.name);
      await _uploads!.enqueue(file,{'t':tags.title,'a':tags.artist,'al':tags.album,
        'aa':tags.albumArtist,'y':tags.year,if(tags.track!=null)'n':'${tags.track}',
        if(tags.disc!=null)'dn':'${tags.disc}',
        if(tags.pic!=null)'pic':jsonEncode([tags.pic!.offset,tags.pic!.length,tags.pic!.mime])});
      done++;
      if(mounted)setState(()=>_message='Подготовлено $done из ${selected.length}');
    }
    await _sync();
  });
  Future<String?> _ask(String title,String initial)async{
    final c=TextEditingController(text:initial);
    try{return await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(title),content:TextField(controller:c,autofocus:true,onSubmitted:(v)=>Navigator.pop(ctx,v.trim())),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Отмена')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,c.text.trim()),child:const Text('Сохранить'))]));
    }finally{c.dispose();}
  }
  Future<void> _newPlaylist()async{
    final name=await _ask('Новый плейлист','');
    if(name==null||name.isEmpty||!mounted)return;
    final id='pl${hexBytes(randomBytes(16))}';
    await _op({'op':'createPlaylist','playlist':{'id':id,'name':name,'by':_identity,
      'at':DateTime.now().millisecondsSinceEpoch,'items':<String>[]}});
  }
  Future<void> _trackMenu(Track t,String action)async{
    final data=_core!.library.data;
    if(action=='edit'){
      final fields={'t':TextEditingController(text:t.title),'a':TextEditingController(text:t.artist),
        'al':TextEditingController(text:t.album),'aa':TextEditingController(text:t.albumArtist),'y':TextEditingController(text:t.year)};
      Map<String,String>? result;
      try{
        result=await showDialog<Map<String,String>>(context:context,builder:(ctx)=>AlertDialog(
          title:const Text('Метаданные'),content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,
            children:[for(final k in fields.keys)TextField(controller:fields[k],decoration:InputDecoration(labelText:const {'t':'Название','a':'Исполнитель','al':'Альбом','aa':'Исполнитель альбома','y':'Год'}[k]))])),
          actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Отмена')),
            FilledButton(onPressed:()=>Navigator.pop(ctx,fields.map((k,v)=>MapEntry(k,v.text.trim()))),child:const Text('Сохранить'))]));
      }finally{for(final c in fields.values){c.dispose();}}
      if(result!=null&&result['t']!.isNotEmpty&&mounted)await _op({'op':'editTrack','id':t.id,'fields':result});
    }else if(action=='cover'){
      await _pickImage(t.id,'cv');
    }else if(action=='cache'){
      await _run(()async{await _core!.playback.disk.cache(t.id);if(mounted)setState(()=>_message=_core!.playback.disk.has(t.id)?'Зашифрованный файл в кэше':'Кэш занят или недостаточно места');});
    }else if(action=='hide'){
      await _op({'op':'hideTrack','id':t.id,'on':!data.hidden.contains(t.id)});
    }else if(action=='add'){
      final id=await showDialog<String>(context:context,builder:(ctx)=>SimpleDialog(title:const Text('Добавить в плейлист'),
        children:[for(final p in data.playlists.where((p)=>p.by==_identity))
          SimpleDialogOption(onPressed:()=>Navigator.pop(ctx,p.id),child:Text(p.name))]));
      if(id!=null&&mounted)await _op({'op':'addToPlaylist','id':id,'items':[t.id],'at':DateTime.now().millisecondsSinceEpoch});
    }else if(action=='remove'&&_playlist!=null){
      await _op({'op':'removeFromPlaylist','id':_playlist,'track':t.id});
    }
  }
  Future<void> _pickImage(String target,String field)=>_run(()async{
    final selected=await openFile(acceptedTypeGroups:[const XTypeGroup(label:'Изображение',extensions:['png','jpg','jpeg','webp'])]);
    if(selected==null)return;
    await _uploads!.enqueueImage(File(selected.path),target,field);
    await _sync();
  });
  Widget _image(String? id,{double size=44,IconData fallback=Icons.person_outline})=>
    FutureBuilder<Uint8List?>(future:_assets!.image(id),builder:(_,s){
      final b=s.data;
      return SizedBox(width:size,height:size,child:b==null?Icon(fallback):
        Image.memory(b,fit:BoxFit.cover,cacheWidth:160,errorBuilder:(_,__,___)=>Icon(fallback)));
    });
  Future<void> _stopJam()async{
    final jam=_jam;_jam=null;
    jam?.removeListener(_jamChanged);
    try{await jam?.close();}finally{_presence?.clear();_presence=null;}
  }
  Future<void> _showJam()async{
    final jam=_jam;if(jam==null)return;
    if(jam.active){
      final choice=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
        title:Text(jam.host?'Jam · организатор':'Jam · слушатель'),
        content:Text('Организатор: ${jam.hostName??"—"}\nКод комнаты содержит секретный ключ. Передавайте только участникам.'),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Закрыть')),
          TextButton(onPressed:()=>Navigator.pop(ctx,'copy'),child:const Text('Копировать приглашение')),
          FilledButton(onPressed:()=>Navigator.pop(ctx,'leave'),child:Text(jam.host?'Завершить':'Выйти'))]));
      if(!mounted)return;
      if(choice=='copy'&&jam.code!=null){await Clipboard.setData(ClipboardData(text:jam.code!));}
      if(choice=='leave')await _run(jam.leave);
      return;
    }
    final choice=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(title:const Text('Совместное прослушивание'),
      content:const Text('Один организатор управляет очередью и позицией. Музыка воспроизводится каждым клиентом отдельно, без Google Drive и ntfy.'),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Отмена')),
        TextButton(onPressed:()=>Navigator.pop(ctx,'join'),child:const Text('Подключиться')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,'create'),child:const Text('Создать комнату'))]));
    if(!mounted)return;
    if(choice=='create'){
      await _run(()async{await jam.create();});
      if(mounted&&jam.active)await _showJam();
    }else if(choice=='join'){
      final c=TextEditingController();
      try{
        final code=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(title:const Text('Код CAVEYJAM1'),
          content:TextField(controller:c,obscureText:true,enableSuggestions:false,autocorrect:false),
          actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Отмена')),
            FilledButton(onPressed:()=>Navigator.pop(ctx,c.text.trim()),child:const Text('Войти'))]));
        if(code!=null&&mounted)await _run(()=>jam.join(code));
      }finally{c.dispose();}
    }
  }
  Future<void> _showCompany()async{
    final core=_core,peer=_presence;if(core==null||peer==null)return;
    final publish=core.library.settings.viewOf('vps.presence','0')=='1';
    final action=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Компания'),
      content:SizedBox(width:560,child:ListView(shrinkWrap:true,children:[
        ListTile(leading:_image(core.library.data.edits['u:$_identity']?['av']),title:Text(_nickname),subtitle:Text(_identity),trailing:TextButton(onPressed:()=>Navigator.pop(ctx,'nick'),child:const Text('Изменить'))),
        ListTile(title:const Text('Аватар'),onTap:()=>Navigator.pop(ctx,'avatar')),
        ListTile(title:const Text('Баннер'),onTap:()=>Navigator.pop(ctx,'banner'),leading:_image(core.library.data.edits['u:$_identity']?['bn'],fallback:Icons.image_outlined)),
        SwitchListTile(value:publish,title:const Text('Показывать, что я слушаю'),subtitle:const Text('Только доверенной группе. Статус истекает через 45 секунд.'),
          onChanged:(_)=>Navigator.pop(ctx,'presence')),
        const Divider(),
        if(peer.members.isEmpty)const Text('Нет полученных активных статусов.'),
        for(final e in peer.members.values)if(e['email']!=_identity)
          ListTile(leading:_image(core.library.data.edits['u:${e['email']}']?['av']),title:Text('${e['name']}'),
            subtitle:Text(core.library.data.tracks[e['track']]?.title??'В сети')),
      ])),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Закрыть'))]));
    if(!mounted)return;
    if(action=='nick'){
      final name=await _ask('Имя профиля',_nickname);
      if(name!=null&&name.isNotEmpty&&name.length<=100&&mounted)await _op({'op':'setMeta','meta':{'u:$_identity':{'nick':name}}});
    }else if(action=='avatar'){
      await _pickImage('u:$_identity','av');
    }else if(action=='banner'){
      await _pickImage('u:$_identity','bn');
    }else if(action=='presence'){
      await _run(()async{
        core.library.settings.view['vps.presence']=publish?'0':'1';
        await core.library.saveSettings();
        await _sync();
      });
    }
  }
  Future<void> _stopDownloads()async{
    final downloads=_downloads;
    _downloads=null;
    try{await downloads?.shutdown();await _downloadHost?.drain();await _uploads?.drain();}
    finally{downloads?.dispose();_downloadHost?.clear();_downloadHost=null;}
  }
  Future<void> _showDownloads()async{
    final downloads=_downloads;
    if(downloads==null||!mounted)return;
    final input=TextEditingController();
    String provider=_core!.library.settings.downloadProvider;
    const providers={'youtube':'YouTube','deezer':'Deezer','sockseek':'Soulseek','bandcamp':'Bandcamp','full':'Авто'};
    if(!providers.containsKey(provider))provider='youtube';
    bool makePlaylist=true;
    try{
      await showDialog<void>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,refresh)=>AlertDialog(
        title:const Text('Cavey Downloader'),
        content:SizedBox(width:660,height:500,child:Column(children:[
          const Text('Загрузка выполняется на ПК. Используйте только источники и материалы, на которые у вас есть права. На VPS отправляются зашифрованные файлы.'),
          const SizedBox(height:8),
          TextField(controller:input,decoration:const InputDecoration(labelText:'Ссылка или запрос')),
          Row(children:[
            DropdownButton<String>(value:provider,items:[for(final e in providers.entries)DropdownMenuItem(value:e.key,child:Text(e.value))],
              onChanged:(v){if(v!=null)refresh(()=>provider=v);}),
            const SizedBox(width:12),
            Expanded(child:CheckboxListTile(value:makePlaylist,title:const Text('Создать плейлист'),
              onChanged:(v)=>refresh(()=>makePlaylist=v??true))),
            FilledButton(onPressed:(){
              final job=downloads.enqueue(input.text,'vps',makePlaylist:makePlaylist,provider:provider);
              if(job!=null)input.clear();
            },child:const Text('Добавить')),
          ]),
          const Divider(),
          Expanded(child:ListenableBuilder(listenable:downloads,builder:(_,__)=>ListView.builder(
            itemCount:downloads.jobs.length,itemBuilder:(_,i){
              final job=downloads.jobs[i];
              return ExpansionTile(title:Text(job.title,maxLines:2,overflow:TextOverflow.ellipsis),
                subtitle:Text('${job.state.name} · ${job.done}/${job.total} · ожидают VPS: ${job.deferred}'),
                trailing:Row(mainAxisSize:MainAxisSize.min,children:[
                  if(job.state==JobState.running||job.state==JobState.queued)
                    IconButton(onPressed:()=>downloads.cancel(job),icon:const Icon(Icons.stop_circle_outlined),tooltip:'Отменить'),
                  if(job.state==JobState.failed||job.state==JobState.cancelled)
                    IconButton(onPressed:()=>downloads.restart(job),icon:const Icon(Icons.refresh),tooltip:'Повторить'),
                ]),
                children:[for(final line in job.log.reversed.take(12))ListTile(dense:true,title:Text(line,maxLines:3,overflow:TextOverflow.ellipsis))]);
            }))),
        ])),
        actions:[TextButton(onPressed:downloads.clearFinished,child:const Text('Очистить завершённые')),
          TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Закрыть'))])));
    }finally{input.dispose();}
  }
  Future<void> _logout()=>_run(()async{
    _timer?.cancel();
    final api=_api,core=_core,encrypted=_encrypted;
    // Leave per-account durable journal/settings intact; never discard pending.
    try{
      api?.onSession=null;
      await _vault.delete('session');
      await _stopDownloads();
      await _stopJam();
      await _stats?.close();
      await core?.close();
      await api?.logout();
    }finally{
      api?.dispose();encrypted?.clear();_api=null;_encrypted=null;_core=null;_journal=null;_base=null;
      _playlist=null;_group=null;_section='tracks';_identity='';_stats=null;_uploads=null;_assets?.clear();_assets=null;_profile=null;
      _savedSession=null;_refreshToken=null;_offline=false;
      if(mounted)setState(()=>_message='');
    }
  });
  @override
  void dispose(){
    _closing=true;_timer?.cancel();
    final core=_core,api=_api,encrypted=_encrypted;
    api?.onSession=null;
    unawaited(()async{
      try{await _stopDownloads();await _stopJam();await _stats?.close();await core?.close();}finally{encrypted?.clear();api?.dispose();await widget.lock.close();}
    }());
    for(final c in [_server,_identifier,_password,_code,_search]){c.dispose();}
    super.dispose();
  }
  Future<void> _playlistMenu(Playlist p,String action)async{
    if(p.by!=_identity)return;
    if(action=='cover'){
      await _pickImage('pl:${p.id}','cv');
    }else if(action=='rename'){
      final name=await _ask('Название плейлиста',p.name);
      if(name!=null&&name.isNotEmpty&&mounted)await _op({'op':'renamePlaylist','id':p.id,'name':name});
    }else if(action=='public'){
      final on=_core!.library.data.edits['pl:${p.id}']?['pub']!='1';
      await _op({'op':'setMeta','meta':{'pl:${p.id}':{'pub':on?'1':''}}});
    }else if(action=='delete'){
      final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:Text('Удалить «${p.name}»?'),
        content:const Text('Треки останутся в библиотеке.'),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Отмена')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Удалить'))]));
      if(yes==true&&mounted){if(_playlist==p.id)setState(()=>_playlist=null);await _op({'op':'deletePlaylist','id':p.id});}
    }
  }
  void _select(String section,{String? playlist,String? group})=>setState((){_section=section;_playlist=playlist;_group=group;});
  Future<void> _showStorage()=>_run(()async{
    Map<String,dynamic>? status;
    if(!_offline)status=await _api!.request('GET','/v1/storage');
    if(!mounted)return;
    String gib(Object? v)=>v is num?'${(v/1073741824).toStringAsFixed(2)} GiB':'—';
    await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Хранилище Cavey'),
      content:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
        if(status!=null)...[
          Text('Опубликовано: ${gib(status['usedBytes'])}'),
          Text('Зарезервировано: ${gib(status['reservedBytes'])}'),
          Text('Квота: ${status['limitBytes']==0?'Без ограничения':gib(status['limitBytes'])}'),
          const Text('Квота учитывает зашифрованные объекты, а не физически свободное место VPS.'),
        ]else const Text('Сервер недоступен.'),
        const Divider(),
        Text('Локальные задания: ${_uploads?.count??0}'),
        Text('Неотправленные правки: ${_journal?.pendingCount??0}'),
        const Text('Очистка серверных объектов не выполняется автоматически.'),
      ]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Закрыть'))]));
  });
  Future<void> _showStats()=>_run(()async{
    final stats=_stats!;
    if(!stats.historyReady&&!_offline)await stats.importHistory();
    final total=stats.totals();
    if(!mounted)return;
    await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Статистика прослушиваний'),
      content:SizedBox(width:560,child:ListView(shrinkWrap:true,children:[
        if(!stats.historyReady)const Text('История переноса ещё не загружена.'),
        for(final e in total.entries)ListTile(title:Text(e.key),
          subtitle:Text('${e.value.playTotals.values.fold<int>(0,(a,b)=>a+b)} прослушиваний · ${Duration(milliseconds:e.value.timeTotals.values.fold<int>(0,(a,b)=>a+b)).inMinutes} мин.')),
      ])),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Закрыть'))]));
  });
  Future<void> _showLyrics()async{
    final p=_core!.player,t=p.current;
    if(t==null)return;
    final future=_assets!.lyrics(t);
    await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(title:Text(t.title),
      content:SizedBox(width:580,height:440,child:FutureBuilder<Lyrics?>(future:future,builder:(_,snap){
        if(snap.connectionState!=ConnectionState.done)return const Center(child:CircularProgressIndicator());
        final ly=snap.data;
        if(ly==null)return const Center(child:Text('Локальные тексты не найдены или недоступны.'));
        return ValueListenableBuilder<Duration>(valueListenable:p.position,builder:(_,pos,__) {
          final active=ly.synced?ly.indexAt(pos):-1;
          return ListView.builder(itemCount:ly.lines.length,itemBuilder:(_,i)=>ListTile(
            title:Text(ly.lines[i].text,style:TextStyle(color:i==active?Theme.of(ctx).colorScheme.primary:null)),
            onTap:_following||ly.lines[i].at==null?null:()=>p.seek(ly.lines[i].at!)));
        });
      })),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Закрыть'))]));
  }
  Widget _art(Track t)=>FutureBuilder<Uint8List?>(future:_assets!.cover(t,albumCover:_core!.library.albumCover(t.albumKey)),builder:(_,s){
    final b=s.data;
    return SizedBox(width:44,height:44,child:b==null?const Icon(Icons.album):
      Image.memory(b,fit:BoxFit.cover,cacheWidth:96,errorBuilder:(_,__,___)=>const Icon(Icons.album)));
  });
  @override
  Widget build(BuildContext context){
    final core=_core;
    return Scaffold(
      appBar:AppBar(title:const Text('Cavey VPS · Windows preview'),actions:[
        if(core!=null)...[
          IconButton(onPressed:_busy||_offline?null:_showJam,tooltip:'Jam',icon:Icon(Icons.groups,color:_jam?.active==true?Theme.of(context).colorScheme.primary:null)),
          IconButton(onPressed:_busy?null:_showCompany,tooltip:'Компания',icon:const Icon(Icons.people_outline)),
          IconButton(onPressed:_busy?null:_showDownloads,tooltip:'Cavey Downloader',icon:const Icon(Icons.download)),
          IconButton(onPressed:_busy?null:_showStorage,tooltip:'Хранилище',icon:const Icon(Icons.storage)),
          IconButton(onPressed:_busy?null:_showStats,tooltip:'Статистика',icon:const Icon(Icons.bar_chart)),
          IconButton(onPressed:_busy?null:_showLyrics,tooltip:'Текст песни',icon:const Icon(Icons.lyrics)),
          IconButton(onPressed:_busy?null:_upload,tooltip:'Загрузить с E2EE',icon:const Icon(Icons.upload_file)),
          IconButton(onPressed:_busy?null:()=>_run(_sync),tooltip:'Синхронизировать',icon:const Icon(Icons.refresh)),
          IconButton(onPressed:_busy?null:_logout,tooltip:'Выйти',icon:const Icon(Icons.logout)),
        ]
      ]),
      body:Column(children:[
        if(_busy)const LinearProgressIndicator(),
        if(_jam?.active==true||_jam?.error!=null)ListTile(dense:true,leading:const Icon(Icons.groups),
          title:Text(_jam?.error??(_following?'Jam · слушатель':'Jam · организатор')),
          trailing:TextButton(onPressed:_busy?null:()=>_run(_jam!.leave),child:const Text('Выйти'))),
        if(_error!=null)Padding(padding:const EdgeInsets.all(8),child:Text(_error!,style:TextStyle(color:Theme.of(context).colorScheme.error))),
        if(core==null)Expanded(child:Center(child:SingleChildScrollView(child:SizedBox(width:460,child:Padding(
          padding:const EdgeInsets.all(24),child:Column(children:[
            const Text('Закрытая зашифрованная библиотека. Google-режим не изменяется.'),
            TextField(controller:_server,decoration:const InputDecoration(labelText:'HTTPS адрес VPS')),
            TextField(controller:_identifier,decoration:const InputDecoration(labelText:'Email или логин')),
            TextField(controller:_password,obscureText:true,enableSuggestions:false,autocorrect:false,
              decoration:const InputDecoration(labelText:'Пароль')),
            TextField(controller:_code,obscureText:true,enableSuggestions:false,autocorrect:false,
              decoration:const InputDecoration(labelText:'Код CAVEYJOIN1'),onSubmitted:(_)=>_login()),
            CheckboxListTile(value:_remember,onChanged:_busy?null:(v)=>setState(()=>_remember=v??false),
              title:const Text('Запомнить вход через Windows DPAPI')),
            FilledButton(onPressed:_busy?null:_login,child:const Text('Войти'))
          ]))))))else Expanded(child:ListenableBuilder(listenable:core.library,builder:(_,__)=>_libraryView(core))),
        if(core!=null)ListenableBuilder(listenable:Listenable.merge([core.player,core.player.position]),
          builder:(_,__)=>_controls(core.player)),
        if(core!=null)Padding(padding:const EdgeInsets.all(4),child:Text('$_message · Правки: ${_journal!.pendingCount} · Загрузки: ${_uploads?.count??0}')),
      ]),
    );
  }
  Widget _libraryView(WindowsPlayerCore core){
    final d=core.library.data;
    final query=_search.text.toLowerCase();
    final selected=d.playlists.where((p)=>p.id==_playlist).firstOrNull;
    final source=_section=='hidden'?d.tracks.values.where((t)=>d.hidden.contains(t.id)):
      _section=='cached'?core.library.allTracks.where((t)=>core.playback.disk.has(t.id)):
      _section=='album'&&_group!=null?core.library.albums.where((a)=>a.key==_group).expand((a)=>a.tracks):
      _section=='artist'&&_group!=null?core.library.allTracks.where((t)=>t.artists.any((a)=>a.toLowerCase()==_group)):
      _playlist=='likes'?core.library.allTracks.where((t)=>d.likes[t.id]?.contains(_identity)==true):
      selected!=null?selected.items.map((id)=>d.tracks[d.resolve(id)]).whereType<Track>():core.library.allTracks;
    final tracks=source.where((t)=>(_section=='hidden'||!d.hidden.contains(t.id))&&'${t.title} ${t.artist} ${t.album}'.toLowerCase().contains(query)).toList();
    return Row(children:[
      SizedBox(width:220,child:Column(children:[
        ListTile(title:const Text('Все треки'),selected:_section=='tracks'&&_playlist==null,onTap:()=>_select('tracks')),
        ListTile(title:const Text('Избранное'),selected:_playlist=='likes',onTap:()=>_select('tracks',playlist:'likes')),
        ListTile(title:const Text('Альбомы'),selected:_section=='album',onTap:()=>_select('album')),
        ListTile(title:const Text('Исполнители'),selected:_section=='artist',onTap:()=>_select('artist')),
        ListTile(title:const Text('Загруженные'),selected:_section=='cached',onTap:()=>_select('cached')),
        ListTile(title:const Text('Скрытые'),selected:_section=='hidden',onTap:()=>_select('hidden')),
        ListTile(title:const Text('Плейлисты'),trailing:IconButton(onPressed:_busy?null:_newPlaylist,icon:const Icon(Icons.add))),
        Expanded(child:ListView(children:[for(final p in d.playlists.where((p)=>p.by==_identity||d.edits['pl:${p.id}']?['pub']=='1'))
          ListTile(leading:_image(d.edits['pl:${p.id}']?['cv'],fallback:Icons.queue_music),title:Text(p.name),selected:_playlist==p.id,onTap:()=>_select('tracks',playlist:p.id),
            trailing:p.by==_identity?PopupMenuButton<String>(enabled:!_busy,onSelected:(a)=>_playlistMenu(p,a),itemBuilder:(_)=>[
              const PopupMenuItem(value:'rename',child:Text('Переименовать')),
              const PopupMenuItem(value:'cover',child:Text('Обложка')),
              PopupMenuItem(value:'public',child:Text(d.edits['pl:${p.id}']?['pub']=='1'?'Скрыть из общего списка':'Показать в общем списке')),
              const PopupMenuItem(value:'delete',child:Text('Удалить'))]):null)]))
      ])),
      const VerticalDivider(width:1),
      Expanded(child:Column(children:[
        Padding(padding:const EdgeInsets.all(10),child:TextField(controller:_search,onChanged:(_)=>setState((){}),
          decoration:const InputDecoration(prefixIcon:Icon(Icons.search),labelText:'Поиск'))),
        if((_section=='album'||_section=='artist')&&_group==null)
          Expanded(child:ListView(children:[
            if(_section=='album')for(final a in core.library.albums.where((a)=>'${a.title} ${a.artist}'.toLowerCase().contains(query)))
              ListTile(leading:_art(a.coverTrack),title:Text(a.title),subtitle:Text('${a.artist} · ${a.tracks.length} треков'),onTap:()=>_select('album',group:a.key)),
            if(_section=='artist')for(final a in core.library.artists.where((a)=>a.name.toLowerCase().contains(query)))
              ListTile(title:Text(a.name),subtitle:Text('${a.tracks.length} треков'),onTap:()=>_select('artist',group:a.name.toLowerCase())),
          ]))
        else ...[
        if(_group!=null)Align(alignment:Alignment.centerLeft,child:TextButton.icon(onPressed:()=>_select(_section),icon:const Icon(Icons.arrow_back),label:const Text('Назад'))),
        Expanded(child:ListView.builder(itemCount:tracks.length,itemBuilder:(_,i){
          final t=tracks[i];final liked=d.likes[t.id]?.contains(_identity)==true;
          return ListTile(leading:_art(t),title:Text(t.title),subtitle:Text('${t.displayArtist} · ${t.displayAlbum}'),
            onTap:_following?null:()=>core.player.playTracks(tracks,i,playlistId:selected?.id),
            trailing:Row(mainAxisSize:MainAxisSize.min,children:[
              IconButton(onPressed:_busy?null:()=>_op({'op':'like','id':t.id,'email':_identity,'on':!liked,'ts':DateTime.now().millisecondsSinceEpoch}),
                icon:Icon(liked?Icons.favorite:Icons.favorite_border)),
              PopupMenuButton<String>(enabled:!_busy,onSelected:(a)=>_trackMenu(t,a),itemBuilder:(_)=>[
                const PopupMenuItem(value:'add',child:Text('В плейлист')),
                const PopupMenuItem(value:'edit',child:Text('Изменить метаданные')),
                const PopupMenuItem(value:'cover',child:Text('Изменить обложку')),
                const PopupMenuItem(value:'cache',child:Text('Сохранить зашифрованный файл')),
                PopupMenuItem(value:'hide',child:Text(d.hidden.contains(t.id)?'Вернуть':'Скрыть')),
                if(selected?.by==_identity)const PopupMenuItem(value:'remove',child:Text('Убрать из плейлиста')),
              ])
            ]));
        })),
        ],
      ])),
    ]);
  }
  Widget _controls(PlayerController p){
    final max=p.duration.inMilliseconds;
    final pos=p.position.value.inMilliseconds.clamp(0,max);
    return Padding(padding:const EdgeInsets.symmetric(horizontal:16),child:Column(children:[
      Text(p.current?.title??'Ничего не воспроизводится'),
      Slider(value:pos.toDouble(),max:max>0?max.toDouble():1,onChanged:max>0&&!_following?(v)=>p.seek(Duration(milliseconds:v.round())):null),
      Row(mainAxisAlignment:MainAxisAlignment.center,children:[
        IconButton(onPressed:_following?null:p.toggleShuffle,icon:Icon(Icons.shuffle,color:p.shuffle?Theme.of(context).colorScheme.primary:null)),
        IconButton(onPressed:_following?null:p.previous,icon:const Icon(Icons.skip_previous)),
        IconButton(onPressed:_following?null:p.toggle,icon:Icon(p.playing?Icons.pause_circle:Icons.play_circle,size:36)),
        IconButton(onPressed:_following?null:()=>p.next(),icon:const Icon(Icons.skip_next)),
        IconButton(onPressed:_following?null:p.cycleRepeat,icon:Icon(p.repeat==RepeatSetting.one?Icons.repeat_one:Icons.repeat,
          color:p.repeat!=RepeatSetting.off?Theme.of(context).colorScheme.primary:null)),
        SizedBox(width:120,child:Slider(value:p.volume.clamp(0,100).toDouble(),max:100,onChanged:(v)=>p.setVolume(v,save:true))),
        SizedBox(width:135,child:DropdownButton<int>(value:p.settings.crossfadeSec,
          items:[for(var i=0;i<=10;i++)DropdownMenuItem(value:i,child:Text('Fade $i с'))],
          onChanged:(v){if(v!=null){p.settings.crossfadeSec=v;unawaited(p.lib.saveSettings());setState((){});}})),
      ]),
    ]));
  }
}
