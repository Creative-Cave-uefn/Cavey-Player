import 'dart:async';
import 'package:cave_player/core/audio_engine.dart';
import 'package:cave_player/core/models.dart';
import 'package:cave_player/core/quiz_clip_player.dart';
import 'package:flutter_test/flutter_test.dart';

class _State implements EngineState {
  @override Duration position=Duration.zero;
  @override Duration duration=const Duration(seconds:100);
  @override bool playing=false;
  @override double rate=1;
}
class _Streams implements EngineStreams {
  final positions=StreamController<Duration>.broadcast(sync:true);
  @override Stream<Duration> get position=>positions.stream;
  @override Stream<Duration> get duration=>const Stream.empty();
  @override Stream<bool> get playing=>const Stream.empty();
  @override Stream<bool> get buffering=>const Stream.empty();
  @override Stream<bool> get completed=>const Stream.empty();
  @override Stream<String> get error=>const Stream.empty();
}
class _Engine implements AudioEngine {
  @override final _State state=_State();
  @override final _Streams stream=_Streams();
  bool disposed=false;
  bool openedPaused=false;
  int playCalls=0;
  @override Future<void> open(EngineMedia media,{bool play=true}) async { openedPaused=!play; }
  @override Future<void> play() async { playCalls++;state.playing=true; }
  @override Future<void> pause() async {state.playing=false;}
  @override Future<void> playOrPause() async {state.playing=!state.playing;}
  @override Future<void> seek(Duration to) async {state.position=to;}
  @override Future<void> setVolume(double volume) async {}
  @override Future<void> stop() async {state.playing=false;}
  @override Future<void> dispose() async {disposed=true;await stream.positions.close();}
}
Track _track()=>Track(id:'id',source:'s',title:'t',artist:'a',album:'a',albumArtist:'a',
  no:null,year:'',pic:null,cover:null,modified:'',size:10,by:'owner',path:'');
void main(){
  test('clip opens paused, seeks, then stops at eight seconds and releases engine',()async{
    final e=_Engine();
    final player=QuizClipPlayer(resolve:(_)async=>const EngineMedia('test'),allowed:()=>true,
      volume:()=>50,createEngine:()=>e);
    await player.play(_track(),.5);
    expect(e.openedPaused,isTrue);
    expect(e.state.position,const Duration(seconds:46));
    expect(e.playCalls,1);
    expect(player.status,QuizClipStatus.playing);
    e.stream.positions.add(const Duration(seconds:54));
    await player.drained;
    expect(player.status,QuizClipStatus.finished);
    expect(e.disposed,isTrue);
    player.dispose();
    await player.drained;
  });
  test('closing during media resolution cannot start a stale clip',()async{
    final gate=Completer<EngineMedia>();
    var created=0;
    final entered=Completer<void>();
    final player=QuizClipPlayer(resolve:(_){entered.complete();return gate.future;},
      allowed:()=>true,volume:()=>50,createEngine:(){created++;return _Engine();});
    final pending=player.play(_track(),.5);
    await entered.future;
    player.dispose();
    gate.complete(const EngineMedia('test'));
    await pending;
    await player.drained;
    expect(created,0);
  });
  test('active competing audio prevents engine creation',()async{
    var created=0;
    final player=QuizClipPlayer(resolve:(_)async=>const EngineMedia('test'),
      allowed:()=>false,volume:()=>50,createEngine:(){created++;return _Engine();});
    await player.play(_track(),.5);
    expect(player.status,QuizClipStatus.failed);
    expect(created,0);
    player.dispose();
    await player.drained;
  });
}
