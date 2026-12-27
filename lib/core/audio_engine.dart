import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' show AudioDevice, MPVLogLevel, Media, NativePlayer, Player, PlayerConfiguration;

import 'log.dart';

/// Что открыть: файл или адрес (с заголовками, например токеном Диска)
class EngineMedia {
  const EngineMedia(this.uri, {this.headers});
  final String uri;
  final Map<String, String>? headers;
}

/// Мгновенное состояние проигрывателя
abstract class EngineState {
  Duration get position;
  Duration get duration;
  bool get playing;
  double get rate;
}

/// События проигрывателя
abstract class EngineStreams {
  Stream<Duration> get position;
  Stream<Duration> get duration;
  Stream<bool> get playing;
  Stream<bool> get buffering;
  Stream<bool> get completed;
  Stream<String> get error;
}

/// Звуковой движок плеера: mpv (media_kit) на всех платформах. На Android есть запасной ExoPlayer
/// (нативный Media3, см. CaveyAudio.kt): на этом телефоне аппаратного декодирования нет, и его
/// программный декодер в отдельном процессе обходится дороже mpv
abstract class AudioEngine {
  // По умолчанию mpv и на Android: при тех же действиях он нагружает процессор заметно меньше ExoPlayer
  // (замеры автотестом: в покое 24% ядра против 34%). ExoPlayer — запасной: CAVEY_ENGINE=exo
  static AudioEngine create() => testEngine?.call() ?? _create();

  /// Подмена движка в тестах: libmpv там нет
  static AudioEngine Function()? testEngine;

  static AudioEngine _create() => Platform.isAndroid && _engine == 'exo' ? ExoEngine() : MpvEngine();

  /// Сборка с --dart-define=CAVEY_ENGINE=exo — ExoPlayer на Android (для сравнения движков)
  static const _engine = String.fromEnvironment('CAVEY_ENGINE');

  EngineState get state;
  EngineStreams get stream;
  Future<void> open(EngineMedia media, {bool play = true});
  Future<void> play();
  Future<void> pause();
  Future<void> playOrPause();
  Future<void> seek(Duration to);

  /// Громкость 0..100, как у mpv
  Future<void> setVolume(double volume);
  Future<void> stop();
  Future<void> dispose();
}

/// Колонки и наушники этого компьютера. Выбор общий для всех проигрывателей: при плавном переходе звучат два сразу
class AudioOutputs {
  AudioOutputs._();

  /// (имя для mpv, подпись); имя 'auto' — устройство по умолчанию в Windows
  static final ValueNotifier<List<(String, String)>> list = ValueNotifier(const []);
  static final ValueNotifier<String> selected = ValueNotifier('auto');
  static final Map<Player, StreamSubscription<dynamic>> _players = {};

  static void _attach(Player p) {
    _players[p] = p.stream.audioDevices.listen((d) {
      list.value = [for (final x in d) if (x.name != 'auto') (x.name, x.description.trim().isEmpty ? x.name : x.description.trim())];
      unawaited(_apply(p));
    });
    unawaited(_apply(p));
  }

  static void _detach(Player p) => _players.remove(p)?.cancel();

  /// Выбранные наушники отключили — играем через устройство по умолчанию, вернули — снова через них
  static Future<void> _apply(Player p) async {
    final want = list.value.any((d) => d.$1 == selected.value) ? selected.value : 'auto';
    if (p.state.audioDevice.name == want) return;
    try {
      await p.setAudioDevice(AudioDevice(want, ''));
    } catch (e) {
      AppLog.warn('Не удалось сменить устройство вывода', e);
    }
  }

  static Future<void> select(String name) async {
    selected.value = name;
    await Future.wait([for (final p in _players.keys.toList()) _apply(p)]);
  }
}

// ───────────────────────────── mpv ─────────────────────────────

class MpvEngine implements AudioEngine {
  MpvEngine() {
    var logged = 0;
    var window = DateTime.now();
    _p.stream.log.listen((l) {
      // Сбойный файл может сыпать одинаковыми предупреждениями: не больше 20 строк в минуту
      final now = DateTime.now();
      if (now.difference(window) > const Duration(minutes: 1)) {
        window = now;
        logged = 0;
      }
      if (++logged <= 20) AppLog.info('mpv ${l.level} [${l.prefix}] ${l.text.trim()}');
    });
    unawaited(_tuneNetwork());
    if (!Platform.isAndroid) AudioOutputs._attach(_p);
    if (Platform.isAndroid) unawaited(_tuneAndroidAudio());
  }

  /// media_kit ставит mpv таймаут сети 5 с. Трек с Cavey VPS открывается через локальный прокси, которому
  /// нужно несколько запросов к серверу (размер, заголовок, первые куски): при пинге ~200 мс и занятой линии
  /// это больше 5 с, и mpv бросал трек с «Failed to open». 30 с хватает с запасом
  Future<void> _tuneNetwork() async {
    try {
      await (_p.platform as NativePlayer).setProperty('network-timeout', '30');
    } catch (e) {
      AppLog.warn('Таймаут сети mpv', e);
    }
  }

  final Player _p = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn));
  late final EngineState _state = _MpvState(_p);
  late final EngineStreams _streams = _MpvStreams(_p);

  /// media_kit на Android включает вывод OpenSL ES с буфером около 30 мс: при любой нагрузке на телефон
  /// звуку не хватает данных, и он трещит. Родной для Android вывод AudioTrack (в mpv он есть,
  /// OpenSL ES остаётся запасным), а запас декодированного звука — полсекунды вместо 0,2
  Future<void> _tuneAndroidAudio() async {
    try {
      final n = _p.platform as NativePlayer;
      await n.setProperty('ao', 'audiotrack,opensles');
      await n.setProperty('audio-buffer', '0.5');
      // media_kit просит кэш на диске, но не говорит где: на Android mpv на каждом треке писал
      // «Failed to create file cache». Буфер в памяти (32 МБ) треку хватает с запасом
      await n.setProperty('cache-on-disk', 'no');
    } catch (e) {
      AppLog.warn('Настройки звука mpv', e);
    }
  }

  @override
  EngineState get state => _state;
  @override
  EngineStreams get stream => _streams;
  @override
  Future<void> open(EngineMedia media, {bool play = true}) =>
      _p.open(Media(media.uri, httpHeaders: media.headers), play: play);
  @override
  Future<void> play() => _p.play();
  @override
  Future<void> pause() => _p.pause();
  @override
  Future<void> playOrPause() => _p.playOrPause();
  @override
  Future<void> seek(Duration to) => _p.seek(to);
  @override
  Future<void> setVolume(double volume) => _p.setVolume(volume);
  @override
  Future<void> stop() => _p.stop();
  @override
  Future<void> dispose() {
    AudioOutputs._detach(_p);
    return _p.dispose();
  }
}

class _MpvState implements EngineState {
  _MpvState(this._p);
  final Player _p;
  @override
  Duration get position => _p.state.position;
  @override
  Duration get duration => _p.state.duration;
  @override
  bool get playing => _p.state.playing;
  @override
  double get rate => _p.state.rate;
}

class _MpvStreams implements EngineStreams {
  _MpvStreams(this._p);
  final Player _p;
  @override
  Stream<Duration> get position => _p.stream.position;
  @override
  Stream<Duration> get duration => _p.stream.duration;
  @override
  Stream<bool> get playing => _p.stream.playing;
  @override
  Stream<bool> get buffering => _p.stream.buffering;
  @override
  Stream<bool> get completed => _p.stream.completed;
  @override
  Stream<String> get error => _p.stream.error;
}

// ───────────────────────────── ExoPlayer ─────────────────────────────

/// Проигрыватель Media3 ExoPlayer в нативном коде (CaveyAudio.kt). Из Android приходят только смены
/// состояния; позицию между ними досчитываем по часам — без потока событий 5–10 раз в секунду
class ExoEngine implements AudioEngine {
  ExoEngine() : _id = ++_lastId {
    _all[_id] = this;
    _events ??= const EventChannel('cavey/audio/events').receiveBroadcastStream().listen(_dispatch);
    unawaited(_call('create'));
  }

  static const _channel = MethodChannel('cavey/audio');
  static StreamSubscription<dynamic>? _events;
  static final Map<int, ExoEngine> _all = {};
  static int _lastId = 0;
  final int _id;

  Future<T?> _call<T>(String method, [Map<String, Object?> args = const {}]) =>
      _channel.invokeMethod<T>(method, {'id': _id, ...args});

  static void _dispatch(dynamic e) {
    if (e is! Map) return;
    _all[(e['id'] as num).toInt()]?._update(e);
  }

  // Последнее известное состояние
  Duration _pos = Duration.zero;
  final Stopwatch _since = Stopwatch()..start();
  Duration _duration = Duration.zero;
  bool _playing = false;
  bool _advancing = false;
  bool _buffering = false;
  bool _completed = false;

  late final _positionC = StreamController<Duration>.broadcast(onListen: _tick, onCancel: _tick);
  final _durationC = StreamController<Duration>.broadcast();
  final _playingC = StreamController<bool>.broadcast();
  final _bufferingC = StreamController<bool>.broadcast();
  final _completedC = StreamController<bool>.broadcast();
  final _errorC = StreamController<String>.broadcast();
  Timer? _ticker;

  Duration get _now {
    if (!_advancing) return _pos;
    final d = _pos + _since.elapsed;
    return _duration > Duration.zero && d > _duration ? _duration : d;
  }

  void _update(Map<dynamic, dynamic> e) {
    _pos = Duration(milliseconds: (e['position'] as num).toInt());
    _since.reset();
    final dur = Duration(milliseconds: (e['duration'] as num).toInt());
    final playing = e['playing'] == true;
    final buffering = e['buffering'] == true;
    final completed = e['completed'] == true;
    _advancing = e['advancing'] == true;
    if (dur != _duration) {
      _duration = dur;
      _durationC.add(dur);
    }
    if (playing != _playing) {
      _playing = playing;
      _playingC.add(playing);
    }
    if (buffering != _buffering) {
      _buffering = buffering;
      _bufferingC.add(buffering);
    }
    if (completed != _completed) {
      _completed = completed;
      _completedC.add(completed);
    }
    final error = e['error'];
    if (error is String && error.isNotEmpty) _errorC.add(error);
    _positionC.add(_pos);
    _tick();
  }

  /// Позиция 5 раз в секунду, пока звук идёт и её кто-то слушает
  void _tick() {
    final need = _advancing && _positionC.hasListener;
    if (need && _ticker == null) {
      _ticker = Timer.periodic(const Duration(milliseconds: 200), (_) => _positionC.add(_now));
    } else if (!need) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  late final EngineState state = _ExoState(this);
  @override
  late final EngineStreams stream = _ExoStreams(this);

  @override
  Future<void> open(EngineMedia media, {bool play = true}) async {
    _completed = false;
    _pos = Duration.zero;
    _since.reset();
    await _call('open', {'uri': media.uri, 'headers': media.headers ?? const <String, String>{}, 'play': play});
  }

  @override
  Future<void> play() => _call('play');
  @override
  Future<void> pause() => _call('pause');
  @override
  Future<void> playOrPause() => _playing ? pause() : play();
  @override
  Future<void> seek(Duration to) async {
    _pos = to;
    _since.reset();
    await _call('seek', {'ms': to.inMilliseconds});
  }

  @override
  Future<void> setVolume(double volume) => _call('volume', {'v': (volume / 100).clamp(0.0, 1.0)});
  @override
  Future<void> stop() => _call('stop');
  @override
  Future<void> dispose() async {
    _ticker?.cancel();
    _all.remove(_id);
    await _call('dispose');
    for (final c in [_positionC, _durationC, _playingC, _bufferingC, _completedC, _errorC]) {
      await c.close();
    }
  }
}

class _ExoState implements EngineState {
  _ExoState(this._e);
  final ExoEngine _e;
  @override
  Duration get position => _e._now;
  @override
  Duration get duration => _e._duration;
  @override
  bool get playing => _e._playing;
  @override
  double get rate => 1.0;
}

class _ExoStreams implements EngineStreams {
  _ExoStreams(this._e);
  final ExoEngine _e;
  @override
  Stream<Duration> get position => _e._positionC.stream;
  @override
  Stream<Duration> get duration => _e._durationC.stream;
  @override
  Stream<bool> get playing => _e._playingC.stream;
  @override
  Stream<bool> get buffering => _e._bufferingC.stream;
  @override
  Stream<bool> get completed => _e._completedC.stream;
  @override
  Stream<String> get error => _e._errorC.stream;
}
