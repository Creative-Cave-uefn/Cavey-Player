import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:audio_service/audio_service.dart';

import '../core/covers.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/player.dart';
import 'mobile_system.dart';

/// Системное управление плеером: уведомление и экран блокировки с кнопками, кнопки на наушниках
/// (один клик — пауза/игра, два — следующий, три — предыдущий), Bluetooth и гарнитура в машине.
/// Пока играет музыка, это ещё и служба переднего плана: Android не выгружает приложение при свёрнутом экране.
class CaveyAudioHandler extends BaseAudioHandler with SeekHandler {
  CaveyAudioHandler(this.player, this.library, this.covers) {
    player.addListener(_sync);
    library.addListener(_libraryChanged);
    player.position.addListener(_position);
    _sync();
  }

  final PlayerController player;
  final LibraryController library;
  final CoverService covers;

  String? _trackId;
  File? _coverFile;
  String? _coverKey;
  int _artGeneration = 0;
  Duration _reported = Duration.zero;
  DateTime _reportedAt = DateTime.now();
  bool _reportedPlaying = false;

  static Future<CaveyAudioHandler> start(PlayerController p, LibraryController l, CoverService c) =>
      AudioService.init(
        builder: () => CaveyAudioHandler(p, l, c),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'app.cavey.cave_player.playback',
          androidNotificationChannelName: 'Воспроизведение',
          androidNotificationIcon: 'drawable/cavey_ic_notification',
          fastForwardInterval: Duration(seconds: 10),
          rewindInterval: Duration(seconds: 10),
        ),
      );

  // ── команды из системы ──
  @override
  Future<void> play() => player.play();
  @override
  Future<void> pause() => player.pause();
  @override
  Future<void> stop() async {
    await player.pause();
    await super.stop();
  }

  @override
  Future<void> skipToNext() => player.next();
  @override
  Future<void> skipToPrevious() => player.previous();
  @override
  Future<void> seek(Duration position) => player.seek(position);

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode mode) async {
    final on = mode != AudioServiceShuffleMode.none;
    if (player.shuffle != on) player.toggleShuffle();
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode mode) async {
    final wanted = switch (mode) {
      AudioServiceRepeatMode.none => RepeatSetting.off,
      AudioServiceRepeatMode.one => RepeatSetting.one,
      _ => RepeatSetting.all,
    };
    while (player.repeat != wanted) { player.cycleRepeat(); }
  }

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    if (name == 'shuffle') player.toggleShuffle();
    if (name == 'repeat') player.cycleRepeat();
    return null;
  }

  void _libraryChanged() {
    final t = player.current;
    if (t != null && covers.keyOf(t) != _coverKey) _sync();
  }

  // ── состояние для системы ──
  void _sync() {
    final t = player.current;
    if (t == null) {
      if (_trackId != null) {
        _trackId = null;
        _coverKey = null;
        _coverFile = null;
        _artGeneration++;
        mediaItem.add(null);
      }
      playbackState.add(PlaybackState(processingState: AudioProcessingState.idle, playing: false));
      PhoneBridge.updateWidgets(title: '', artist: '', playing: false);
      return;
    }
    final key = covers.keyOf(t);
    final same = t.id == _trackId && key == _coverKey;
    if (!same || (mediaItem.value?.duration ?? Duration.zero) != player.duration) {
      _trackId = t.id;
      _coverKey = key;
      if (!same) _coverFile = null;
      mediaItem.add(MediaItem(
        id: t.id,
        title: t.title,
        artist: t.displayArtist,
        album: t.displayAlbum,
        duration: player.duration > Duration.zero ? player.duration : (t.durationMs != null ? Duration(milliseconds: t.durationMs!) : null),
        artUri: same ? mediaItem.value?.artUri : null,
      ));
      if (!same) unawaited(_loadCover(t, ++_artGeneration));
    }
    _push();
  }

  void _push() {
    final pos = player.position.value;
    _reported = pos;
    _reportedAt = DateTime.now();
    _reportedPlaying = player.playing;
    final t = player.current;
    if (t != null) {
      _widgets(t);
    }
    playbackState.add(PlaybackState(
      controls: [
        MediaControl.custom(
          androidIcon: player.repeat == RepeatSetting.one ? 'drawable/cavey_ic_repeat_one' :
              player.repeat == RepeatSetting.all ? 'drawable/cavey_ic_repeat_on' : 'drawable/cavey_ic_repeat',
          label: switch (player.repeat) { RepeatSetting.off => 'Повтор выключен', RepeatSetting.all => 'Повтор очереди', RepeatSetting.one => 'Повтор трека' }, name: 'repeat'),
        MediaControl.skipToPrevious,
        player.playing ? MediaControl.pause : MediaControl.play,
        MediaControl.skipToNext,
        MediaControl.custom(androidIcon: player.shuffle ? 'drawable/cavey_ic_shuffle_on' : 'drawable/cavey_ic_shuffle',
          label: player.shuffle ? 'Случайное воспроизведение включено' : 'Случайное воспроизведение выключено', name: 'shuffle'),
      ],
      systemActions: const {MediaAction.seek, MediaAction.seekForward, MediaAction.seekBackward},
      androidCompactActionIndices: const [1, 2, 3],
      shuffleMode: player.shuffle ? AudioServiceShuffleMode.all : AudioServiceShuffleMode.none,
      repeatMode: switch (player.repeat) {
        RepeatSetting.off => AudioServiceRepeatMode.none,
        RepeatSetting.all => AudioServiceRepeatMode.all,
        RepeatSetting.one => AudioServiceRepeatMode.one,
      },
      processingState: player.buffering && !player.playing ? AudioProcessingState.buffering : AudioProcessingState.ready,
      playing: player.playing,
      updatePosition: pos,
      bufferedPosition: pos,
      speed: 1.0,
    ));
  }

  /// Виджеты: трек, пауза и полоска прогресса. Пока играет, полоска обновляется раз в 10 секунд —
  /// чаще не нужно, а батарея дороже
  Timer? _widgetTick;
  void _widgets(Track t) {
    final d = player.duration.inMilliseconds;
    final pos = player.position.value;
    final s = pos.inSeconds;
    PhoneBridge.updateWidgets(
      title: t.title,
      artist: t.displayArtist,
      playing: player.playing,
      cover: _coverFile?.path,
      progress: d <= 0 ? 0 : (pos.inMilliseconds * 1000 ~/ d).clamp(0, 1000),
      pos: '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}',
    );
    if (player.playing) {
      _widgetTick ??= Timer.periodic(const Duration(seconds: 10), (_) {
        final c = player.current;
        if (c != null && player.playing) {
          _widgets(c);
        } else {
          _widgetTick?.cancel();
          _widgetTick = null;
        }
      });
    }
  }

  /// Позиция идёт сама (Android считает её по скорости), поэтому сообщаем только о скачках: перемотке
  void _position() {
    if (player.current == null) return;
    final expected = _reportedPlaying ? _reported + DateTime.now().difference(_reportedAt) : _reported;
    if ((player.position.value - expected).abs() > const Duration(milliseconds: 1500)) _push();
  }

  /// The media session needs a real, square, still image rather than raw
  /// bytes which may be GIF/WebP or a small/non-square cached thumbnail.
  Future<void> _loadCover(Track t, int generation) async {
    bool current() => _trackId == t.id && _artGeneration == generation;
    for (final delay in const [0, 3, 10, 25]) {
      if (delay > 0) await Future<void>.delayed(Duration(seconds: delay));
      if (!current()) return;
      ui.Codec? codec;
      ui.Image? first, square;
      try {
        final bytes = await covers.forTrack(t, px: 640, fullscreen: true);
        if (!current()) return;
        if (bytes == null || bytes.isEmpty) continue;
        codec = await ui.instantiateImageCodec(bytes);
        first = (await codec.getNextFrame()).image;
        if (!current()) return;
        final side = math.min(first.width, first.height).toDouble();
        if (side <= 0) continue;
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        const dst = ui.Rect.fromLTWH(0, 0, 640, 640);
        canvas.drawRect(dst, ui.Paint()..color = const ui.Color(0xFF20212C));
        canvas.drawImageRect(first, ui.Rect.fromLTWH((first.width - side) / 2, (first.height - side) / 2, side, side), dst,
          ui.Paint()..filterQuality = ui.FilterQuality.high);
        final picture = recorder.endRecording();
        try { square = await picture.toImage(640, 640); }
        finally { picture.dispose(); }
        final data = await square!.toByteData(format: ui.ImageByteFormat.png);
        if (data == null || !current()) continue;
        final dir = Directory('${Directory.systemTemp.path}/cavey_media_art');
        await dir.create(recursive: true);
        final f = File('${dir.path}/${DateTime.now().microsecondsSinceEpoch}_$generation.png');
        await f.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
        if (!current()) { await f.delete(); return; }
        _coverFile = f;
        final item = mediaItem.value;
        if (item != null && item.id == t.id) mediaItem.add(item.copyWith(artUri: Uri.file(f.path)));
        _widgets(t);
        // Keep recently published URIs alive while Android loads/caches them.
        unawaited(_pruneArt(dir, f.path));
        return;
      } catch (_) {
        // Covers can be temporarily unavailable while the library reconnects.
      } finally {
        first?.dispose();
        square?.dispose();
        codec?.dispose();
      }
    }
  }

  Future<void> _pruneArt(Directory dir, String keep) async {
    try {
      final files = await dir.list().where((e) => e is File).cast<File>().toList();
      files.sort((a, b) => b.path.compareTo(a.path));
      for (final f in files.skip(24)) {
        if (f.path != keep && f.path != _coverFile?.path &&
            DateTime.now().difference(await f.lastModified()) > const Duration(minutes: 15)) {
          await f.delete();
        }
      }
    } catch (_) {}
  }
}
