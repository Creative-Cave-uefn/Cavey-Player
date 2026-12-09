// Experimental Windows-only VPS UI. Existing Google mode is untouched.
// Uses the same PlayerController/AudioEngine and LibraryData reducer as Cavey.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:path_provider/path_provider.dart';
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
  if(!Platform.isWindows){
    runApp(const MaterialApp(home:Scaffold(body:Center(child:Text('VPS desktop preview requires Windows.')))));
    return;
  }
  MediaKit.ensureInitialized();
  final support=await getApplicationSupportDirectory();
  final dir=Directory('${support.path}${Platform.pathSeparator}cavey_vps_windows');
  await dir.create(recursive:true);
  // Separate profile and single process writer; never open Google AppStore.
  final lock=await File('${dir.path}${Platform.pathSeparator}instance.lock').open(mode:FileMode.append);
  try{await lock.lock(FileLock.exclusive);}catch(_){await lock.close();return;}
  runApp(MaterialApp(title:'Cavey VPS Desktop',theme:ThemeData.dark(useMaterial3:true),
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
  String? _error,_playlist;
  CaveyVpsApi? _api;
  EncryptedLibrary? _encrypted;
  EncryptedJournal? _journal;
  WindowsPlayerCore? _core;
  Map<String,dynamic>? _base;
  Timer? _timer;
  String _identity='';
  String _message='';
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
    await _connect(saved['code'] as String,refresh:saved['refresh'] as String);
  });
  Future<void> _login()=>_run(()async{
    final code=_code.text.trim();
    final pw=_password.text;
    _code.clear();_password.clear();
    if(!_remember)await _vault.delete('session');
    await _connect(code,password:pw);
  });
  Future<void> _connect(String code,{String? refresh,String? password})async{
    final origin=_server.text.trim(),identifier=_identifier.text.trim();
    final join=LibraryJoin.parse(code);
    CaveyVpsApi? api;
    EncryptedLibrary? encrypted;
    WindowsPlayerCore? core;
    try{
      final client=CaveyVpsApi(Uri.parse(origin));api=client;
      Future<void> save(CaveyVpsSession s)=>_vault.write('session',{
        'origin':origin,'identifier':identifier,'code':code,'refresh':s.refreshToken,
      });
      // During restoration, persist every rotation immediately. For first
      // login, only save after the independently pinned catalog validates.
      if(refresh!=null&&_remember)client.onSession=save;
      final session=refresh==null?await client.login(identifier,password!):await client.restore(refresh);
      final mode=await client.request('GET','/v1/security');
      if(mode['e2eeRequired']!=true)throw const FormatException('Encrypted mode required');
      final library=EncryptedLibrary(client,join);encrypted=library;
      final base=await library.snapshot();
      final uid=session.user['id'] as String;
      final identity=(session.user['email']??session.user['username']) as String;
      final profile=sha256.convert(utf8.encode('${client.origin}|${join.index.id}|$uid')).toString();
      final state=JournalState.fromJson(await _vault.read('journal-$profile')??{'seq':0,'hash':genesisHash});
      final journal=EncryptedJournal(client,join.root,join.index.id,state,
          (s)=>_vault.write('journal-$profile',s.toJson()));
      await journal.pull();
      core=await WindowsPlayerCore.create(library,_vault,profile,widget.dir,journal.project(base));
      if(_remember){
        await save(client.session!);
        client.onSession=save;
      }
      if(!mounted||_closing){await core.close();library.clear();client.dispose();return;}
      _api=client;_encrypted=library;_journal=journal;_core=core;_base=base;_identity=identity;
      _timer?.cancel();
      _timer=Timer.periodic(const Duration(seconds:12),(_){if(mounted&&!_busy&&!_closing)unawaited(_run(_sync));});
      setState(()=>_message='Подключено');
    }catch(_){
      if(core!=null)await core.close();
      encrypted?.clear();join.clear();
      api?.dispose();
      rethrow;
    }
  }

  Future<void> _sync()async{
    final j=_journal!,e=_encrypted!;
    await j.flush();
    final base=await e.snapshot();
    final projection=j.project(base);
    _base=base;_core!.update(projection);
    if(mounted)setState(()=>_message='Синхронизировано');
  }
  Future<void> _op(Map<String,dynamic> op)=>_run(()async{
    final j=_journal!;
    await j.enqueue(op);
    _core!.update(j.project(_base!));
    if(mounted)setState(()=>_message='Правка сохранена локально');
    await _sync();
  });
  Future<void> _upload()=>_run(()async{
    final selected=await openFile(acceptedTypeGroups:[const XTypeGroup(label:'Audio',extensions:['mp3','flac','m4a','wav','ogg','opus','aac'])]);
    if(selected==null)return;
    final dot=selected.name.lastIndexOf('.');
    await _encrypted!.uploadAudio(File(selected.path),{'t':dot>0?selected.name.substring(0,dot):selected.name});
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
      final name=await _ask('Название трека',t.title);
      if(name!=null&&name.isNotEmpty&&mounted)await _op({'op':'editTrack','id':t.id,'fields':{'t':name}});
    }else if(action=='cache'){
      await _run(()async{await _core!.playback.disk.cache(t.id);if(mounted)setState(()=>_message=_core!.playback.disk.has(t.id)?'Зашифрованный файл в кэше':'Кэш занят или недостаточно места');});
    }else if(action=='hide'){
      await _op({'op':'hideTrack','id':t.id,'on':true});
    }else if(action=='add'){
      final id=await showDialog<String>(context:context,builder:(ctx)=>SimpleDialog(title:const Text('Добавить в плейлист'),
        children:[for(final p in data.playlists.where((p)=>p.by==_identity))
          SimpleDialogOption(onPressed:()=>Navigator.pop(ctx,p.id),child:Text(p.name))]));
      if(id!=null&&mounted)await _op({'op':'addToPlaylist','id':id,'items':[t.id],'at':DateTime.now().millisecondsSinceEpoch});
    }else if(action=='remove'&&_playlist!=null){
      await _op({'op':'removeFromPlaylist','id':_playlist,'track':t.id});
    }
  }
  Future<void> _logout()=>_run(()async{
    _timer?.cancel();
    final api=_api,core=_core,encrypted=_encrypted;
    // Leave per-account durable journal/settings intact; never discard pending.
    try{
      api?.onSession=null;
      await _vault.delete('session');
      await core?.close();
      await api?.logout();
    }finally{
      api?.dispose();encrypted?.clear();_api=null;_encrypted=null;_core=null;_journal=null;_base=null;
      _playlist=null;_identity='';
      if(mounted)setState(()=>_message='');
    }
  });
  @override
  void dispose(){
    _closing=true;_timer?.cancel();
    final core=_core,api=_api,encrypted=_encrypted;
    api?.onSession=null;
    unawaited(()async{
      try{await core?.close();}finally{encrypted?.clear();api?.dispose();await widget.lock.close();}
    }());
    for(final c in [_server,_identifier,_password,_code,_search]){c.dispose();}
    super.dispose();
  }
  @override
  Widget build(BuildContext context){
    final core=_core;
    return Scaffold(
      appBar:AppBar(title:const Text('Cavey VPS · Windows preview'),actions:[
        if(core!=null)...[
          IconButton(onPressed:_busy?null:_upload,tooltip:'Загрузить с E2EE',icon:const Icon(Icons.upload_file)),
          IconButton(onPressed:_busy?null:()=>_run(_sync),tooltip:'Синхронизировать',icon:const Icon(Icons.refresh)),
          IconButton(onPressed:_busy?null:_logout,tooltip:'Выйти',icon:const Icon(Icons.logout)),
        ]
      ]),
      body:Column(children:[
        if(_busy)const LinearProgressIndicator(),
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
        if(core!=null)Padding(padding:const EdgeInsets.all(4),child:Text('$_message · В очереди синхронизации: ${_journal!.pendingCount}')),
      ]),
    );
  }
  Widget _libraryView(WindowsPlayerCore core){
    final d=core.library.data;
    final query=_search.text.toLowerCase();
    final selected=d.playlists.where((p)=>p.id==_playlist).firstOrNull;
    final source=_playlist=='likes'?core.library.allTracks.where((t)=>d.likes[t.id]?.contains(_identity)==true):
      selected!=null?selected.items.map((id)=>d.tracks[d.resolve(id)]).whereType<Track>():core.library.allTracks;
    final tracks=source.where((t)=>!d.hidden.contains(t.id)&&'${t.title} ${t.artist} ${t.album}'.toLowerCase().contains(query)).toList();
    return Row(children:[
      SizedBox(width:220,child:Column(children:[
        ListTile(title:const Text('Все треки'),selected:_playlist==null,onTap:()=>setState(()=>_playlist=null)),
        ListTile(title:const Text('Избранное'),selected:_playlist=='likes',onTap:()=>setState(()=>_playlist='likes')),
        ListTile(title:const Text('Плейлисты'),trailing:IconButton(onPressed:_busy?null:_newPlaylist,icon:const Icon(Icons.add))),
        Expanded(child:ListView(children:[for(final p in d.playlists.where((p)=>p.by==_identity||d.edits['pl:${p.id}']?['pub']=='1'))
          ListTile(title:Text(p.name),selected:_playlist==p.id,onTap:()=>setState(()=>_playlist=p.id))]))
      ])),
      const VerticalDivider(width:1),
      Expanded(child:Column(children:[
        Padding(padding:const EdgeInsets.all(10),child:TextField(controller:_search,onChanged:(_)=>setState((){}),
          decoration:const InputDecoration(prefixIcon:Icon(Icons.search),labelText:'Поиск'))),
        Expanded(child:ListView.builder(itemCount:tracks.length,itemBuilder:(_,i){
          final t=tracks[i];final liked=d.likes[t.id]?.contains(_identity)==true;
          return ListTile(title:Text(t.title),subtitle:Text(t.displayArtist),
            onTap:()=>core.player.playTracks(tracks,i,playlistId:selected?.id),
            trailing:Row(mainAxisSize:MainAxisSize.min,children:[
              IconButton(onPressed:_busy?null:()=>_op({'op':'like','id':t.id,'email':_identity,'on':!liked,'ts':DateTime.now().millisecondsSinceEpoch}),
                icon:Icon(liked?Icons.favorite:Icons.favorite_border)),
              PopupMenuButton<String>(enabled:!_busy,onSelected:(a)=>_trackMenu(t,a),itemBuilder:(_)=>[
                const PopupMenuItem(value:'add',child:Text('В плейлист')),
                const PopupMenuItem(value:'edit',child:Text('Изменить название')),
                const PopupMenuItem(value:'cache',child:Text('Сохранить зашифрованный файл')),
                const PopupMenuItem(value:'hide',child:Text('Скрыть')),
                if(selected?.by==_identity)const PopupMenuItem(value:'remove',child:Text('Убрать из плейлиста')),
              ])
            ]));
        })),
      ])),
    ]);
  }
  Widget _controls(PlayerController p){
    final max=p.duration.inMilliseconds;
    final pos=p.position.value.inMilliseconds.clamp(0,max);
    return Padding(padding:const EdgeInsets.symmetric(horizontal:16),child:Column(children:[
      Text(p.current?.title??'Ничего не воспроизводится'),
      Slider(value:pos.toDouble(),max:max>0?max.toDouble():1,onChanged:max>0?(v)=>p.seek(Duration(milliseconds:v.round())):null),
      Row(mainAxisAlignment:MainAxisAlignment.center,children:[
        IconButton(onPressed:p.toggleShuffle,icon:Icon(Icons.shuffle,color:p.shuffle?Theme.of(context).colorScheme.primary:null)),
        IconButton(onPressed:p.previous,icon:const Icon(Icons.skip_previous)),
        IconButton(onPressed:p.toggle,icon:Icon(p.playing?Icons.pause_circle:Icons.play_circle,size:36)),
        IconButton(onPressed:()=>p.next(),icon:const Icon(Icons.skip_next)),
        IconButton(onPressed:p.cycleRepeat,icon:Icon(p.repeat==RepeatSetting.one?Icons.repeat_one:Icons.repeat,
          color:p.repeat!=RepeatSetting.off?Theme.of(context).colorScheme.primary:null)),
        SizedBox(width:120,child:Slider(value:p.volume.clamp(0,100).toDouble(),max:100,onChanged:(v)=>p.setVolume(v,save:true))),
        SizedBox(width:135,child:DropdownButton<int>(value:p.settings.crossfadeSec,
          items:[for(var i=0;i<=10;i++)DropdownMenuItem(value:i,child:Text('Fade $i с'))],
          onChanged:(v){if(v!=null){p.settings.crossfadeSec=v;unawaited(p.lib.saveSettings());setState((){});}})),
      ]),
    ]));
  }
}
