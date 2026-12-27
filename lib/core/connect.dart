import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'log.dart';
import 'player.dart';

/// Другое устройство этого же аккаунта
class ConnectDevice {
  final String id;
  final String name;

  /// 'pc' или 'phone'
  final String kind;
  final DateTime heard;
  final bool playing;
  const ConnectDevice(this.id, this.name, this.kind, this.heard, this.playing);
}

/// Короткая метка трека: библиотека у устройств общая, поэтому вместо ID (33 знака) хватает 5 байт
String trackMark(String id) => base64Url.encode(sha256.convert(utf8.encode(id)).bytes.sublist(0, 6)).substring(0, 7);

/// Сколько треков помещается в одно сообщение быстрого канала (у него предел 4 КБ на зашифрованный текст)
const connectQueueWindow = 300;

/// Управление своими устройствами, как в Spotify: музыка играет на одном, остальные — пульты.
///
/// Пульт держит в [PlayerController] копию чужого состояния ([PlayerController.mirroring]), поэтому все кнопки, очередь
/// и экраны работают как обычно; изменение уходит играющему устройству полным состоянием, и оно его применяет.
/// Сообщения идут по каналу джема, зашифрованные ключом библиотеки. Их число в сутки ограничено сервером,
/// поэтому шлём только действия, и только если другое устройство недавно объявлялось.
class ConnectController extends ChangeNotifier {
  final PlayerController player;
  final String deviceId;
  final String deviceName;
  final String kind;

  /// Отправка по быстрому каналу; false — не ушло
  final Future<bool> Function(Map<String, dynamic> message) send;
  final String? Function() account;

  /// Время по общим часам (часы Диска), мс
  final int Function() clock;

  /// Пока идёт джем, музыкой управляет он
  final bool Function() busy;
  final void Function(String text) notify;
  final Iterable<String> Function() libraryIds;
  final Duration answerWait;

  ConnectController({
    required this.player,
    required this.deviceId,
    required this.deviceName,
    required this.kind,
    required this.send,
    required this.account,
    required this.clock,
    required this.busy,
    required this.notify,
    required this.libraryIds,
    this.answerWait = const Duration(seconds: 12),
  });

  final Map<String, ConnectDevice> _devices = {};
  final Map<String, DateTime> _watchers = {}; // кто сейчас показывает моё состояние
  String? _active; // устройство, которым управляем; null — играем здесь
  Timer? _debounce, _answer, _refresh;
  bool _applying = false;
  int _lastAt = 0, _remoteAt = 0;
  String _sent = '';
  bool _wasPlaying = false;

  /// Устройство, на котором играет музыка, если это не текущее
  ConnectDevice? get active => _active == null ? null : _devices[_active];
  List<ConnectDevice> get devices {
    final fresh = DateTime.now().subtract(const Duration(minutes: 30));
    return _devices.values.where((d) => d.id == _active || d.heard.isAfter(fresh)).toList()..sort((a, b) => a.name.compareTo(b.name));
  }

  void start() {
    player.addListener(_onPlayer);
    player.onSeek = _onSeek;
    // Пульт напоминает о себе редко: играющее устройство шлёт изменения, только пока его слушают
    _refresh = Timer.periodic(const Duration(minutes: 10), (_) {
      if (_active != null) unawaited(discover());
    });
  }

  @override
  void dispose() {
    player.removeListener(_onPlayer);
    player.onSeek = null;
    _debounce?.cancel();
    _answer?.cancel();
    _refresh?.cancel();
    super.dispose();
  }

  int _now() => _lastAt = math.max(clock(), _lastAt + 1);

  Future<bool> _send(String what, [Map<String, dynamic> body = const {}, String? to]) async {
    final acc = account();
    if (acc == null) return false;
    return send({
      't': 'dev', 'from': acc, 'd': deviceId, 'n': deviceName, 'k': kind, 'c': what, 'at': _now(),
      if (to != null) 'to': to,
      ...body,
    });
  }

  /// Кто из моих устройств на связи: при открытии списка, запуске и возвращении в приложение
  Future<void> discover() => _send('who', {'p': player.playing && _active == null});

  // ---------- состояние ----------

  Map<String, dynamic> _state() {
    var from = 0, ids = player.queue;
    if (ids.length > connectQueueWindow) {
      from = math.max(0, player.index - 20);
      ids = ids.sublist(from, math.min(ids.length, from + connectQueueWindow));
    }
    return {
      'q': [for (final id in ids) trackMark(id)].join(),
      'i': player.index - from,
      'p': player.playing,
      'pos': player.position.value.inMilliseconds,
      'len': player.duration.inMilliseconds,
      'v': player.volume.round(),
      's': player.shuffle,
      'r': player.repeat.index,
    };
  }

  /// Всё, кроме позиции: изменилось ли что-нибудь
  String _signature() =>
      '${player.openings}|${player.current?.id}|${player.index}|${player.playing}|${player.volume.round()}|${player.shuffle}|${player.repeat.index}|${Object.hashAll(player.queue)}';

  void _onPlayer() {
    final started = player.playing && !_wasPlaying;
    _wasPlaying = player.playing;
    if (_applying || busy()) return;
    if (_active == null && !player.mirroring && started && _devices.isNotEmpty) {
      // Включили здесь: остальные мои устройства замолкают
      _schedule();
      return;
    }
    if (_signature() != _sent) _schedule();
  }

  void _onSeek() {
    if (!_applying && !busy()) _schedule();
  }

  bool get _watched {
    final old = DateTime.now().subtract(const Duration(minutes: 25));
    _watchers.removeWhere((_, t) => t.isBefore(old));
    return _watchers.isNotEmpty;
  }

  void _schedule({bool force = false}) {
    if (!force && _active == null && !_watched && !(player.playing && _devices.isNotEmpty)) return;
    _debounce?.cancel();
    // Ползунок громкости и быстрое перелистывание — одно сообщение, а не десятки. Играющее устройство ждёт дольше:
    // при смене трека пауза, открытие и запуск идут подряд
    _debounce = Timer(Duration(milliseconds: _active != null ? 350 : 1200), () => unawaited(_push()));
  }

  Future<void> _push() async {
    final target = _active;
    final sig = _signature();
    if (target != null) {
      _sent = sig;
      await _command(target);
    } else if (!player.mirroring) {
      _sent = sig;
      await _send('state', _state());
    }
  }

  /// Приказ играющему устройству. Молчит — возвращаем управление сюда, чтобы кнопки не «висели»
  /// [moving] — перенос: громкость у каждого устройства своя
  Future<void> _command(String target, {bool moving = false}) async {
    _expectAnswer(target);
    if (!await _send('set', moving ? (_state()..remove('v')) : _state(), target) && _active == target) _lost(target);
  }

  void _expectAnswer(String target) {
    // Новые нажатия не продлевают ожидание: иначе молчащее устройство «держало» бы пульт
    if (_answer?.isActive ?? false) return;
    _answer = Timer(answerWait, () {
      if (_active == target) _lost(target);
    });
  }

  void _lost(String target) {
    _answer?.cancel();
    final name = _devices[target]?.name ?? 'Устройство';
    _devices.remove(target);
    _active = null;
    player.leaveMirror();
    notify('$name не отвечает. Музыка на паузе, её можно включить здесь');
    notifyListeners();
  }

  // ---------- выбор устройства ----------

  /// Перенести музыку на другое своё устройство
  Future<void> playOn(String id) async {
    if (id == deviceId) return playHere();
    if (_active == id || !_devices.containsKey(id)) return;
    if (busy()) {
      notify('Сначала выйдите из джема');
      return;
    }
    if (player.current == null) {
      notify('Сначала выберите трек');
      return;
    }
    final before = _active;
    // Переносим и включаем: пауза на старом устройстве — часть переноса
    final playing = player.playing;
    _debounce?.cancel();
    _answer?.cancel();
    _active = id;
    await _quietly(() => player.enterMirror(playing: playing));
    _sent = _signature();
    if (before != null) unawaited(_send('stop', const {}, before));
    notifyListeners();
    await _command(id, moving: true);
  }

  /// Забрать музыку сюда вместе с очередью и позицией
  Future<void> playHere() async {
    final from = _active;
    if (from == null) return;
    _answer?.cancel();
    _debounce?.cancel();
    final play = player.playing;
    _active = null;
    unawaited(_send('stop', const {}, from));
    notifyListeners();
    await _quietly(() => player.leaveMirror(resume: play));
    // Остальные устройства узнают, что музыка теперь здесь, и станут пультами
    _schedule(force: true);
  }

  /// Джем начался: пульт отпускаем, музыка остаётся на том устройстве, где играла
  void release() {
    if (_active == null) return;
    _answer?.cancel();
    _active = null;
    player.leaveMirror();
    notifyListeners();
  }

  Future<void> _quietly(Future<void> Function() job) async {
    _applying = true;
    try {
      await job();
    } finally {
      _applying = false;
      _wasPlaying = player.playing;
    }
  }

  // ---------- входящие ----------

  Future<void> onMessage(Map<String, dynamic> m) async {
    final id = '${m['d'] ?? ''}';
    if (id.isEmpty || id == deviceId || m['from'] != account()) return;
    // Канал после обрыва присылает пропущенное: старые приказы не выполняем
    final at = (m['at'] as num?)?.toInt() ?? 0;
    if ((clock() - at).abs() > 30000) return;
    final what = '${m['c']}';
    final playing = m['p'] == true;
    _devices[id] = ConnectDevice(id, '${m['n']}', '${m['k']}', DateTime.now(), what == 'set' || what == 'stop' ? false : playing);
    final forMe = m['to'] == null || m['to'] == deviceId;
    switch (what) {
      case 'who':
        _watchers[id] = DateTime.now();
        // Пульт сам не играет: о себе сообщает без состояния
        await (_active == null && player.current != null ? _send('state', {..._state(), 're': id}) : _send('here'));
      case 'state':
        await _onState(id, at, m);
      case 'set':
        if (forMe && !busy()) await _onSet(id, m);
      case 'stop':
        if (forMe && _active == null && !busy()) {
          _watchers.remove(id);
          await _quietly(() async {
            if (player.playing) await player.pause();
          });
          _sent = _signature();
        }
    }
    notifyListeners();
  }

  /// Состояние играющего устройства
  Future<void> _onState(String id, int at, Map<String, dynamic> m) async {
    if (id == _active) {
      _answer?.cancel();
      if (at <= _remoteAt || (_debounce?.isActive ?? false)) return; // своё действие ещё не ушло — оно новее
      _remoteAt = at;
      await _quietly(() async => _mirror(m, at));
      _sent = _signature();
      return;
    }
    if (m['p'] != true || busy()) return;
    if (_active != null) {
      // Музыку включили на третьем устройстве
      _active = id;
    } else if (player.playing) {
      if (m['re'] == deviceId) return; // просто ответ на вопрос «кто здесь»: спорить, кто главный, не будем
      await _quietly(player.pause);
      _active = id;
      await _quietly(() => player.enterMirror(playing: true));
    } else {
      _active = id;
      await _quietly(() => player.enterMirror(playing: true));
    }
    _remoteAt = at;
    await _quietly(() async => _mirror(m, at));
    _sent = _signature();
    if (m['re'] != deviceId) unawaited(discover()); // чтобы и дальше присылало изменения
  }

  List<String>? _queueOf(Map<String, dynamic> m) {
    final q = '${m['q'] ?? ''}';
    if (q.isEmpty) return null;
    final marks = _marks();
    final ids = [for (var i = 0; i + 7 <= q.length; i += 7) marks[q.substring(i, i + 7)] ?? ''];
    return ids;
  }

  Map<String, String>? _markCache;
  int _markCount = -1;
  Map<String, String> _marks() {
    final ids = libraryIds();
    if (_markCache == null || _markCount != ids.length) {
      _markCount = ids.length;
      _markCache = {for (final id in ids) trackMark(id): id};
    }
    return _markCache!;
  }

  /// (очередь, номер текущего) без треков, которых в этой библиотеке ещё нет; null — нет самого текущего
  (List<String>, int)? _known(Map<String, dynamic> m) {
    final q = _queueOf(m);
    final i = (m['i'] as num?)?.toInt() ?? -1;
    if (q == null || i < 0 || i >= q.length || q[i].isEmpty) return null;
    return ([for (final id in q) if (id.isNotEmpty) id], q.take(i).where((id) => id.isNotEmpty).length);
  }

  Duration _posOf(Map<String, dynamic> m) {
    final at = (m['at'] as num?)?.toInt() ?? 0;
    final late = m['p'] == true ? (clock() - at).clamp(0, 30000) : 0;
    return Duration(milliseconds: ((m['pos'] as num?)?.toInt() ?? 0) + late);
  }

  void _mirror(Map<String, dynamic> m, int at) {
    final k = _known(m);
    if (k == null) return;
    player.setMirror(
      ids: k.$1,
      idx: k.$2,
      playing: m['p'] == true,
      at: _posOf(m),
      length: Duration(milliseconds: (m['len'] as num?)?.toInt() ?? 0),
      volume: ((m['v'] as num?) ?? 100).toDouble(),
      shuffle: m['s'] == true,
      repeat: RepeatSetting.values[((m['r'] as num?)?.toInt() ?? 0).clamp(0, RepeatSetting.values.length - 1)],
    );
  }

  /// Приказ мне: приводим плеер к присланному состоянию и подтверждаем
  Future<void> _onSet(String id, Map<String, dynamic> m) async {
    _watchers[id] = DateTime.now();
    final k = _known(m);
    if (k != null) {
      if (_active != null) {
        _active = null;
        player.leaveMirror();
      }
      _debounce?.cancel();
      try {
        await _quietly(() => player.applyRemote(
              ids: k.$1,
              idx: k.$2,
              play: m['p'] == true,
              at: _posOf(m),
              volume: (m['v'] as num?)?.toDouble(),
              shuffle: m['s'] == true,
              repeat: RepeatSetting.values[((m['r'] as num?)?.toInt() ?? 0).clamp(0, RepeatSetting.values.length - 1)],
            )).timeout(const Duration(seconds: 10));
      } catch (e) {
        AppLog.warn('Пульт: не применилось', e);
      }
    } else {
      notify('Трека с другого устройства здесь ещё нет: библиотека обновляется');
    }
    _sent = _signature();
    await _send('state', _state());
  }
}

/// Имя этого компьютера для списка устройств
String get computerName {
  try {
    final n = Platform.localHostname.trim();
    return n.isEmpty ? 'Компьютер' : n;
  } catch (_) {
    return 'Компьютер';
  }
}
