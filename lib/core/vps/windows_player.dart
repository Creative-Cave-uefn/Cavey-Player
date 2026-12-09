import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:http/http.dart' as http;
import '../audio_cache.dart';
import '../audio_engine.dart';
import '../auth.dart';
import '../drive.dart';
import '../library.dart';
import '../models.dart';
import '../player.dart';
import '../store.dart';
import 'e2ee.dart';
import 'windows_cipher_cache.dart';
import 'encrypted_library.dart';
import 'windows_vault.dart';

/// Legacy controller dependencies are explicitly network-denied. The Windows
/// VPS path never constructs a working Google client or scans Google storage.
class _NoNetwork extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      throw StateError('Legacy Drive network disabled in VPS mode');
}

class _ProjectionLibrary extends LibraryController {
  final WindowsVault vault;
  final String profile;
  _ProjectionLibrary(AppStore store,Settings settings,AccountManager accounts,
      DriveApi drive,this.vault,this.profile):super(store,settings,accounts,drive,mobileReadOnlyIndex:true);
  @override
  Future<void> saveSettings()=>vault.write('settings-$profile',settings.toJson());
  @override
  void commit(Map<String,dynamic> op,{String? label,int? token,Map<String,dynamic>? undo}) {
    throw StateError('Use encrypted journal for VPS writes');
  }
}

/// Existing analyzer expects plaintext filesystem paths. Keep it explicitly
/// disabled until a ciphertext-backed analyzer is implemented.
class _NoPlainCache extends AudioCache {
  _NoPlainCache(Directory dir,DriveApi drive,LibraryController lib,Settings settings):super(dir,drive,lib,settings);
  @override
  void enqueue(String id,{bool front=false}){}
  @override
  void touch(Track t){}
}

class WindowsPlayback {
  final EncryptedLibrary encrypted;
  final EncryptedMediaProxy proxy=EncryptedMediaProxy();
  final _readers=<String,Future<V2Reader>>{};
  bool _closed=false;
  final WindowsCipherCache disk;
  WindowsPlayback(this.encrypted,this.disk);
  Future<V2Reader> _reader(Track t){
    if(_closed)throw StateError('Playback closed');
    final key='${t.id}:${t.modified}';
    final existing=_readers.remove(key);
    if(existing!=null){_readers[key]=existing;return existing;}
    final future=(()async=>await disk.open(t.id)??await encrypted.reader(t.id))().then((r){
      if(r.plainSize!=t.size)throw const FormatException('Track size mismatch');
      r.cacheCiphertext=true;
      return r;
    });
    _readers[key]=future;
    unawaited(future.then<void>((_){},onError:(Object _,StackTrace __){if(identical(_readers[key],future))_readers.remove(key);}));
    while(_readers.length>6){_readers.remove(_readers.keys.first);}
    return future;
  }
  Future<EngineMedia> media(Track t)async{
    final r=await disk.open(t.id)??await _reader(t);
    r.cacheCiphertext=true;
    return EngineMedia((await proxy.register(r)).toString());
  }
  Future<void> prefetch(Track t)async{
    final r=await _reader(t);
    // Warm both ends for container metadata and first decode. No plaintext disk.
    await r.read(0,min(r.plainSize,v2ChunkSize)).drain<void>();
    if(r.plainSize>v2ChunkSize)await r.read(max(0,r.plainSize-v2ChunkSize),r.plainSize).drain<void>();
  }
  Future<void> close()async{
    _closed=true;
    await proxy.close();
    _readers.clear();
    await disk.close();
  }
}

class WindowsPlayerCore {
  final LibraryController library;
  final PlayerController player;
  final AudioCache cache;
  final AccountManager accounts;
  final WindowsPlayback playback;
  WindowsPlayerCore._(this.library,this.player,this.cache,this.accounts,this.playback);
  static Future<WindowsPlayerCore> create(EncryptedLibrary encrypted,WindowsVault vault,
      String profile,Directory dir,LibraryData projection)async{
    final settings=Settings.fromJson(await vault.read('settings-$profile'));
    final store=AppStore.at(dir);
    final accounts=AccountManager(store,settings);
    final drive=DriveApi(accounts,client:_NoNetwork());
    final lib=_ProjectionLibrary(store,settings,accounts,drive,vault,profile);
    lib.installExternalProjection(projection);
    final cache=_NoPlainCache(dir,drive,lib,settings);
    final disk=WindowsCipherCache(Directory('${dir.path}${Platform.pathSeparator}cache-$profile'),encrypted,
        settings.cacheLimitMb.clamp(0,32768).toInt()*1024*1024);
    final playback=WindowsPlayback(encrypted,disk);
    final player=PlayerController(lib,accounts,settings,cache,
        remoteMedia:playback.media,remotePrefetch:playback.prefetch,
        remoteCacheNext:(t)=>disk.cache(t.id));
    player.restoreSession();
    return WindowsPlayerCore._(lib,player,cache,accounts,playback);
  }
  void update(LibraryData data)=>library.installExternalProjection(data);
  Future<void> close()async{
    try{await player.flushSession();}finally{
      player.dispose();await playback.close();cache.dispose();library.dispose();accounts.dispose();
    }
  }
}
