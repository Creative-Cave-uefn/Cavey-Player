// Пульт: два устройства одного аккаунта. Звуковой движок подменён, сообщения ходят напрямую (через JSON, как в канале).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cave_player/core/audio_cache.dart';
import 'package:cave_player/core/audio_engine.dart';
import 'package:cave_player/core/auth.dart';
import 'package:cave_player/core/connect.dart';
import 'package:cave_player/core/drive.dart';
import 'package:cave_player/core/library.dart';
import 'package:cave_player/core/models.dart';
import 'package:cave_player/core/player.dart';
import 'package:cave_player/core/store.dart';
import 'package:flutter_test/flutter_test.dart';

class _Engine implements AudioEngine, EngineState {
  final pos = StreamController<Duration>.broadcast(), dur = StreamController<Duration>.broadcast();
  final play_ = StreamController<bool>.broadcast(), none = StreamController<bool>.broadcast(), err = StreamController<String>.broadcast();
  late final Timer _t = Timer.periodic(const Duration(milliseconds: 100), (_) {
    if (playing) pos.add(position += const Duration(milliseconds: 100));
  });
  @override
  Duration position = Duration.zero;
  @override
  Duration duration = Duration.zero;
  @override
  bool playing = false;
  @override
  double get rate => 1;
  @override
  EngineState get state => this;
  @override
  late final EngineStreams stream = _Streams(this);
  void _on(bool v) => play_.add(playing = v);
  @override
  Future<void> open(EngineMedia media, {bool play = true}) async {
    _t.isActive;
    position = Duration.zero;
    Timer(const Duration(milliseconds: 20), () => dur.add(duration = const Duration(minutes: 3)));
    _on(play);
  }

  @override
  Future<void> play() async => _on(true);
  @override
  Future<void> pause() async => _on(false);
  @override
  Future<void> playOrPause() async => _on(!playing);
  @override
  Future<void> seek(Duration to) async => pos.add(position = to);
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> stop() async => _on(false);
  @override
  Future<void> dispose() async => _t.cancel();
}

class _Streams implements EngineStreams {
  final _Engine e;
  _Streams(this.e);
  @override
  Stream<Duration> get position => e.pos.stream;
  @override
  Stream<Duration> get duration => e.dur.stream;
  @override
  Stream<bool> get playing => e.play_.stream;
  @override
  Stream<bool> get buffering => e.none.stream;
  @override
  Stream<bool> get completed => e.none.stream;
  @override
  Stream<String> get error => e.err.stream;
}

class _Bus {
  final devices = <ConnectController>[];
  final off = <String>{};
  int sent = 0, longest = 0;
  Future<bool> send(Map<String, dynamic> m) async {
    sent++;
    final text = jsonEncode(m);
    if (text.length > longest) longest = text.length;
    for (final d in devices) {
      if (d.deviceId != m['d'] && !off.contains(d.deviceId)) unawaited(d.onMessage(jsonDecode(text) as Map<String, dynamic>));
    }
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => AudioEngine.testEngine = _Engine.new);
  tearDown(() => AudioEngine.testEngine = null);

  Future<(PlayerController, ConnectController, List<String>)> device(_Bus bus, String id, String kind) async {
    final dir = await Directory.systemTemp.createTemp('connect');
    final store = AppStore.at(dir), settings = Settings();
    final accounts = AccountManager(store, settings);
    final drive = DriveApi(accounts);
    final lib = LibraryController(store, settings, accounts, drive);
    for (var i = 0; i < 600; i++) {
      lib.data.tracks['track-number-$i'] = Track.fromJson('track-number-$i', {'t': 'T$i', 'a': 'A'});
    }
    final p = PlayerController(lib, accounts, settings, AudioCache(dir, drive, lib, settings),
        remoteMedia: (_) async => const EngineMedia('x'), remoteCacheNext: (_) async {});
    final said = <String>[];
    final c = ConnectController(
      player: p, deviceId: id, deviceName: id, kind: kind, send: bus.send,
      account: () => 'me@x', clock: () => DateTime.now().millisecondsSinceEpoch, busy: () => false,
      notify: said.add, libraryIds: () => lib.data.tracks.keys, answerWait: const Duration(seconds: 2),
    )..start();
    bus.devices.add(c);
    addTearDown(() async {
      c.dispose();
      p.dispose();
      lib.dispose();
    });
    return (p, c, said);
  }

  Future<void> wait([int ms = 1700]) => Future<void>.delayed(Duration(milliseconds: ms));

  test('move to the phone, control it from the PC, take it back', () async {
    final bus = _Bus();
    final (pc, pcC, _) = await device(bus, 'pc', 'pc');
    final (phone, phoneC, _) = await device(bus, 'phone', 'phone');
    final tracks = pc.lib.data.tracks.values.toList();
    await pcC.discover();
    await wait(50);
    expect(pcC.devices.single.id, 'phone');

    await pc.playTracks(tracks, 100);
    await pc.setVolume(30);
    await wait();
    // Включили на ПК — телефон стал его пультом
    expect(phoneC.active?.id, 'pc');
    expect(phone.current?.id, 'track-number-100');
    expect(phone.playing, isTrue);
    await pc.seek(const Duration(seconds: 60));
    await wait();
    expect((phone.position.value - pc.position.value).abs(), lessThan(const Duration(milliseconds: 900)));

    // Перенос с телефона на телефон же: «играть здесь»
    await phoneC.playHere();
    await wait();
    expect(phoneC.active, isNull);
    expect(phone.mirroring, isFalse);
    expect(phone.playing, isTrue);
    expect(phone.position.value, greaterThan(const Duration(seconds: 60)));
    expect(phone.volume, isNot(30), reason: 'громкость у каждого устройства своя');
    expect(pcC.active?.id, 'phone');
    expect(pc.mirroring, isTrue);

    // Кнопки на ПК управляют телефоном
    await pc.toggle();
    await wait();
    expect(phone.playing, isFalse);
    await pc.next();
    await wait();
    expect(phone.current?.id, 'track-number-101');
    expect(phone.playing, isTrue);
    await pc.setVolume(55);
    await wait();
    expect(phone.volume, 55);
    expect(pc.settings.volume, 30);
    pc.removeAt(pc.index + 1);
    await wait();
    expect(phone.queue[phone.index + 1], 'track-number-103');

    // Перенос обратно через список
    await phoneC.playOn('pc');
    await wait();
    expect(pcC.active, isNull);
    expect(pc.playing, isTrue);
    expect(phoneC.active?.id, 'pc');
    expect(phone.mirroring, isTrue);
    expect(bus.longest, lessThan(2600), reason: 'после шифрования должно влезть в 4 КБ');
    expect(bus.sent, lessThan(40));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a device that does not answer gives control back', () async {
    final bus = _Bus();
    final (pc, pcC, said) = await device(bus, 'pc', 'pc');
    final (_, phoneC, _) = await device(bus, 'phone', 'phone');
    await phoneC.discover();
    await wait(50);
    bus.off.add('phone');
    await pc.playTracks(pc.lib.data.tracks.values.take(5).toList(), 0);
    await wait(200);
    await pcC.playOn('phone');
    expect(pc.mirroring, isTrue);
    await wait(2300);
    expect(pcC.active, isNull);
    expect(pc.mirroring, isFalse);
    expect(pc.playing, isFalse);
    expect(said.single, contains('не отвечает'));
    await pc.toggle();
    await wait(200);
    expect(pc.playing, isTrue);
  });

  test('a missed old command is ignored', () async {
    final bus = _Bus();
    final (pc, pcC, _) = await device(bus, 'pc', 'pc');
    await pc.playTracks(pc.lib.data.tracks.values.take(5).toList(), 0);
    await wait(200);
    await pcC.onMessage({'t': 'dev', 'from': 'me@x', 'd': 'phone', 'n': 'phone', 'k': 'phone', 'c': 'stop', 'at': DateTime.now().millisecondsSinceEpoch - 60000});
    await wait(100);
    expect(pc.playing, isTrue);
  });
}
