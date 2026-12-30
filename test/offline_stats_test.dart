// Прослушанное без сети не теряется: перезапуск, гонка ПК и телефона, смена библиотеки.
// Диск и звуковой движок подменены.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cave_player/core/audio_cache.dart';
import 'package:cave_player/core/audio_engine.dart';
import 'package:cave_player/core/auth.dart';
import 'package:cave_player/core/drive.dart';
import 'package:cave_player/core/library.dart';
import 'package:cave_player/core/models.dart';
import 'package:cave_player/core/player.dart';
import 'package:cave_player/core/social.dart';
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

/// Файлы в памяти: id → (папка, имя, содержимое)
class _Cloud {
  final files = <String, (String, String, String)>{};
  final stamps = <String, String>{};
  int _clock = 0;
  String write(String id, String folder, String name, String body) {
    files[id] = (folder, name, body);
    _clock++; // у двух записей подряд время должно отличаться
    return DateTime.now().toUtc().copyWith(microsecond: _clock % 1000).toIso8601String();
  }
}

class _Drive extends DriveApi {
  final _Cloud cloud;
  bool offline = false;
  _Drive(super.accounts, this.cloud);

  void _net() {
    if (offline) throw const SocketException('нет сети');
  }

  @override
  Future<List<DriveFile>> listChildren(String email, String folderId, {String? nameEquals}) async {
    _net();
    return [
      for (final e in cloud.files.entries)
        if (e.value.$1 == folderId && (nameEquals == null || e.value.$2 == nameEquals))
          DriveFile.fromJson({'id': e.key, 'name': e.value.$2, 'modifiedTime': cloud.stamps[e.key]})
    ];
  }

  @override
  Future<Map<String, dynamic>> createFile(String email, String parent, String name, String content,
      {String mime = 'application/json'}) async {
    _net();
    final id = 'f${cloud.files.length}';
    return {'id': id, 'modifiedTime': cloud.stamps[id] = cloud.write(id, parent, name, content)};
  }

  @override
  Future<String> updateFile(String email, String id, String content, {String mime = 'application/json'}) async {
    _net();
    final f = cloud.files[id]!;
    return cloud.stamps[id] = cloud.write(id, f.$1, f.$2, content);
  }

  @override
  Future<Uint8List> download(String email, String id, {bool quick = false}) async {
    _net();
    return Uint8List.fromList(utf8.encode(cloud.files[id]!.$3));
  }
}

class _Device {
  final Settings settings;
  final _Drive drive;
  final PlayerController player;
  final SocialController social;
  _Device(this.settings, this.drive, this.player, this.social);

  int get ms => social.listened('me@x').inMilliseconds;

  /// Послушать около секунды и поставить на паузу
  Future<void> listen() async {
    await player.playTracks(player.lib.data.tracks.values.toList(), 0);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    await player.pause();
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => AudioEngine.testEngine = _Engine.new);
  tearDown(() {
    AudioEngine.testEngine = null;
    SocialController.statsDevice = '';
  });

  Future<Directory> folder() => Directory.systemTemp.createTemp('offline-stats');

  Future<_Device> device(_Cloud cloud, String id, Directory dir, {bool offline = false}) async {
    final store = AppStore.at(dir);
    final settings = Settings()
      ..hubId = 'hub'
      ..hubEmail = 'me@x'
      ..libFileId = 'lib'
      ..dataFolderOverride = 'data';
    final accounts = AccountManager(store, settings)..accounts.add(Account(email: 'me@x', name: 'Я', refreshToken: ''));
    final drive = _Drive(accounts, cloud)..offline = offline;
    final lib = LibraryController(store, settings, accounts, drive);
    lib.data.tracks['t'] = Track.fromJson('t', {'t': 'T', 'a': 'A'});
    final player = PlayerController(lib, accounts, settings, AudioCache(dir, drive, lib, settings),
        remoteMedia: (_) async => const EngineMedia('x'), remoteCacheNext: (_) async {});
    SocialController.statsDevice = id;
    final social = SocialController(lib, drive, player)..start();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    addTearDown(() {
      social.dispose();
      player.dispose();
      lib.dispose();
    });
    return _Device(settings, drive, player, social);
  }

  int onDrive(_Cloud cloud) {
    final f = cloud.files.values.where((f) => f.$2 == 'user-me@x.json').single;
    return ((jsonDecode(f.$3) as Map)['ltc'] as Map).values.fold<int>(0, (a, b) => a + (b as int));
  }

  test('listened offline, app was killed on pause: visible after restart, uploaded when the network is back', () async {
    final cloud = _Cloud(), dir = await folder();
    final first = await device(cloud, 'ph', dir, offline: true);
    await first.listen();
    final heard = first.ms;
    expect(heard, greaterThan(500));

    // Приложение закрыли без предупреждения, открыли снова — сети всё ещё нет
    final again = await device(cloud, 'ph', dir, offline: true);
    expect(again.ms, heard);
    expect(cloud.files, isEmpty);

    // Сеть вернулась, музыка на паузе: уходит само
    again.drive.offline = false;
    await again.social.poll();
    await Future<void>.delayed(const Duration(milliseconds: 9000));
    expect(onDrive(cloud), heard);
  });

  test('a PC that did not see the phone file does not erase what the phone heard', () async {
    final cloud = _Cloud();
    final pc = await device(cloud, 'pc', await folder());
    await pc.social.emitEvent({'k': 'test'}); // файл статуса уже есть, ПК его знает
    final phone = await device(cloud, 'ph', await folder(), offline: true);
    await phone.listen();
    final phoneMs = phone.ms;
    phone.drive.offline = false;
    await phone.social.poll();
    await phone.social.emitEvent({'k': 'test'});
    expect(onDrive(cloud), phoneMs);

    // ПК пишет, не успев перечитать файл
    await pc.listen();
    await pc.social.emitEvent({'k': 'test'});
    // Дальше оба сходятся к сумме
    await phone.social.poll();
    await Future<void>.delayed(const Duration(milliseconds: 4500));
    await pc.social.poll();
    expect(pc.ms, phone.ms);
    expect(pc.ms, greaterThan(phoneMs + 500));
    expect(onDrive(cloud), pc.ms);
  });

  test('unsent listening survives switching to another library and back', () async {
    final cloud = _Cloud();
    final d = await device(cloud, 'pc', await folder(), offline: true);
    await d.listen();
    final heard = d.ms;
    d.settings.hubId = 'other';
    await d.social.poll();
    await d.listen();
    expect(d.ms, lessThan(heard * 1.8)); // чужая библиотека считается отдельно
    d.settings.hubId = 'hub';
    await d.social.poll();
    expect(d.ms, heard);
  });
}
