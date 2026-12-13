import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';

import 'audio_engine.dart';
import 'models.dart';

enum QuizClipStatus { idle, loading, playing, finished, failed }

/// A single temporary engine, serialised across attempts. It is not part of
/// PlayerController's queue and is destroyed between clips and on close.
class QuizClipPlayer extends ChangeNotifier {
  QuizClipPlayer({required this.resolve,required this.allowed,required this.volume,
    AudioEngine Function()? createEngine}) : _createEngine=createEngine??AudioEngine.create;
  final Future<EngineMedia> Function(Track) resolve;
  final bool Function() allowed;
  final double Function() volume;
  final AudioEngine Function() _createEngine;
  AudioEngine? _engine;
  final _subs=<StreamSubscription<dynamic>>[];
  Future<void> _tail=Future.value();
  Timer? _timer;
  int _epoch=0;
  bool _closed=false;
  double? _lastVolume;
  Future<void> get drained => _tail;
  QuizClipStatus status=QuizClipStatus.idle;
  static const length=Duration(seconds:8);

  void _emit(QuizClipStatus value) {
    if(_closed)return;
    status=value;
    notifyListeners();
  }

  bool _valid(int token)=>!_closed&&token==_epoch;
  Future<void> _enqueue(Future<void> Function() task) {
    final next=_tail.then((_)=>task());
    _tail=next.catchError((Object _,StackTrace __){});
    return _tail;
  }

  Future<void> _release() async {
    _timer?.cancel();
    _timer=null;
    final engine=_engine;
    _engine=null;
    _lastVolume=null;
    for(final sub in _subs) { try { await sub.cancel(); } catch (_) {} }
    _subs.clear();
    if(engine!=null) {
      try { await engine.stop(); } catch (_) {}
      try { await engine.dispose(); } catch (_) {}
    }
  }

  Future<void> play(Track track,double startFraction) {
    if(_closed)return Future.value();
    final token=++_epoch;
    _timer?.cancel();
    _emit(QuizClipStatus.loading);
    return _enqueue(() async {
      await _release();
      if(!_valid(token))return;
      if(!allowed()){_emit(QuizClipStatus.failed);return;}
      try {
        final media=await resolve(track).timeout(const Duration(seconds:35));
        if(!_valid(token)||!allowed()) {
          if(_valid(token))_emit(QuizClipStatus.failed);
          return;
        }
        final engine=_createEngine();
        _engine=engine;
        final v=volume().clamp(0.0,100.0).toDouble();
        _lastVolume=v;
        await engine.setVolume(v);
        if(!_valid(token)||!allowed()) {await _release();if(_valid(token))_emit(QuizClipStatus.failed);return;}
        // Never start playback until seek and all cancellation checks finish.
        await engine.open(media,play:false);
        if(!_valid(token)||!allowed()) {await _release();if(_valid(token))_emit(QuizClipStatus.failed);return;}
        var duration=engine.state.duration;
        for(var i=0;duration<=Duration.zero&&i<20&&_valid(token)&&allowed();i++) {
          await Future<void>.delayed(const Duration(milliseconds:200));
          duration=engine.state.duration;
        }
        if(duration<=Duration.zero && track.durationMs!=null) duration=Duration(milliseconds:track.durationMs!);
        if(!_valid(token)||!allowed()) {await _release();if(_valid(token))_emit(QuizClipStatus.failed);return;}
        if(duration<length) {await _release();if(_valid(token))_emit(QuizClipStatus.failed);return;}
        final maxStart=math.max(0,duration.inMilliseconds-length.inMilliseconds);
        final start=Duration(milliseconds:(maxStart*startFraction.clamp(0.0,1.0)).round());
        final end=start+length;
        await engine.seek(start);
        if(!_valid(token)||!allowed()) {await _release();if(_valid(token))_emit(QuizClipStatus.failed);return;}
        _subs.add(engine.stream.position.listen((pos){
          if(_valid(token)&&status==QuizClipStatus.playing&&pos>=end) unawaited(stop(finished:true));
        }));
        _subs.add(engine.stream.completed.listen((done){
          if(done&&_valid(token)&&status==QuizClipStatus.playing)unawaited(stop(finished:true));
        }));
        _subs.add(engine.stream.error.listen((_){
          if(_valid(token))unawaited(stop(failed:true));
        }));
        await engine.play();
        if(!_valid(token)||!allowed()) {await _release();if(_valid(token))_emit(QuizClipStatus.failed);return;}
        _emit(QuizClipStatus.playing);
        // Fallback prevents indefinite play if a position event is lost.
        _timer=Timer(const Duration(seconds:10),(){
          if(_valid(token))unawaited(stop(finished:true));
        });
      } catch (_) {
        await _release();
        if(_valid(token))_emit(QuizClipStatus.failed);
      }
    });
  }

  Future<void> stop({bool finished=false,bool failed=false}) {
    if(_closed)return Future.value();
    ++_epoch;
    _timer?.cancel();
    _emit(failed?QuizClipStatus.failed:finished?QuizClipStatus.finished:QuizClipStatus.idle);
    return _enqueue(_release);
  }

  void syncVolume() {
    final engine=_engine;
    if(engine==null || status!=QuizClipStatus.playing || _closed)return;
    final v=volume().clamp(0.0,100.0).toDouble();
    if(v==_lastVolume)return;
    _lastVolume=v;
    final token=_epoch;
    unawaited(_enqueue(() async {
      if(_valid(token)&&identical(_engine,engine))await engine.setVolume(v);
    }));
  }

  @override
  void dispose() {
    if(_closed)return;
    _closed=true;
    ++_epoch;
    _timer?.cancel();
    unawaited(_enqueue(_release));
    super.dispose();
  }
}
