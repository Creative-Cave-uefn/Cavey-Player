// Preview audio owns a native player only while a preview is requested.
// All opens, stops and disposal are serialized so a late open cannot revive
// a cancelled preview or interfere with the main audio engine.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' show Media, Player;

import 'log.dart';
import 'player.dart';
import 'web_info.dart';

class PreviewPlayer extends ChangeNotifier {
  final PlayerController main;
  Player? _p;
  final List<StreamSubscription<dynamic>> _subs = [];
  Future<void> _tail = Future<void>.value();
  int _generation = 0;
  int _activeGeneration = -1;
  bool _disposed = false;

  int? current;
  double progress = 0;
  double _volume = -1;

  PreviewPlayer(this.main) {
    main.addListener(_mainChanged);
  }

  void _mainChanged() {
    if (_disposed || current == null || _activeGeneration != _generation) return;
    if (main.playing) {
      unawaited(stop());
      return;
    }
    final p = _p;
    if (p != null && main.volume != _volume) {
      _volume = main.volume;
      final volume = _volume;
      unawaited(_serialize(() async {
        if (!_disposed && identical(_p,p) && current != null) {
          await p.setVolume(volume);
        }
      }));
    }
  }

  Future<void> _serialize(Future<void> Function() action) {
    final work = _tail.then((_) => action());
    _tail = work.catchError((Object error, StackTrace stack) {
      AppLog.warn('Предпрослушивание', error);
    });
    return _tail;
  }

  Player _ensure() {
    final existing = _p;
    if (existing != null) return existing;
    final p = _p = Player();
    final generation = _activeGeneration = _generation;
    _subs.add(p.stream.completed.listen((done) {
      if (done && identical(_p,p) && current != null && !_disposed && generation == _generation) {
        unawaited(stop());
      }
    }));
    _subs.add(p.stream.position.listen((pos) {
      if (_disposed || !identical(_p,p) || current == null || generation != _generation) return;
      final total = p.state.duration.inMilliseconds;
      final fraction = total > 0 ? (pos.inMilliseconds / total).clamp(0.0,1.0).toDouble() : 0.0;
      if ((fraction - progress).abs() > 0.01) {
        progress = fraction;
        notifyListeners();
      }
    }));
    return p;
  }

  Future<void> _release() async {
    final p = _p;
    _p = null;
    _activeGeneration = -1;
    final subscriptions = List<StreamSubscription<dynamic>>.of(_subs);
    _subs.clear();
    try {
      for (final s in subscriptions) { await s.cancel(); }
    } finally {
      if (p != null) await p.dispose();
    }
  }

  Future<void> toggle(WebTrack t) {
    if (_disposed) return Future<void>.value();
    if (current == t.id) return stop();
    if (t.preview.isEmpty) return Future<void>.value();
    final generation = ++_generation;
    // Publish the requested preview before queuing the open. A second click
    // can cancel even if the native player has not been constructed yet.
    current = t.id;
    progress = 0;
    notifyListeners();
    return _serialize(() async {
      if (_disposed || generation != _generation) return;
      try {
        await _release();
        if (main.playing) await main.pause();
        if (_disposed || generation != _generation) return;
        final p = _ensure();
        _volume = main.volume;
        await p.setVolume(_volume);
        if (_disposed || generation != _generation) return;
        await p.open(Media(t.preview));
        if (_disposed || generation != _generation) await _release();
      } catch (e) {
        AppLog.warn('Отрывок «${t.title}»', e);
        if (!_disposed && generation == _generation) {
          current = null;
          progress = 0;
          notifyListeners();
        }
        await _release();
      }
    });
  }

  Future<void> stop() {
    if (_disposed) return Future<void>.value();
    _generation++;
    if (current != null) {
      current = null;
      progress = 0;
      notifyListeners();
    }
    return _serialize(_release);
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    main.removeListener(_mainChanged);
    unawaited(_serialize(_release));
    super.dispose();
  }
}
