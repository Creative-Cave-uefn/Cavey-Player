import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'dl/tools.dart';
import 'log.dart';
import 'player.dart';
import 'smooth_position.dart';

/// Ритм трека для живых картинок (Cavey Wrapped): где в треке удары и насколько громко.
/// ffmpeg один раз переводит низкие частоты трека (бочка, бас) в огибающую громкости по 20 мс;
/// удар — место, где громкость резко выросла относительно только что прозвучавшего.
class BeatMap {
  static const frameMs = 20;

  /// Сила удара в каждом кадре, 0..1
  final Float32List onset;

  /// Громкость низов, 0..1
  final Float32List level;
  const BeatMap(this.onset, this.level);

  /// PCM 16 бит моно → карта ударов. [rate] — частота PCM
  static BeatMap? fromPcm(Uint8List pcm, {int rate = 2000}) {
    final data = ByteData.sublistView(pcm);
    final n = pcm.length ~/ 2;
    final frame = rate * frameMs ~/ 1000;
    final frames = n ~/ frame;
    if (frames < 50) return null;
    final energy = Float32List(frames);
    for (var f = 0; f < frames; f++) {
      var s = 0.0;
      for (var k = f * frame; k < (f + 1) * frame; k++) {
        final v = data.getInt16(k * 2, Endian.little) / 32768.0;
        s += v * v;
      }
      final rms = math.sqrt(s / frame);
      energy[f] = rms <= 1e-6 ? -60.0 : math.max(-60.0, 20 * math.log(rms) / math.ln10);
    }
    return fromEnergyDb(energy);
  }

  /// Огибающая в дБ (по 20 мс) → карта ударов
  static BeatMap fromEnergyDb(List<double> db) {
    final n = db.length;
    final flux = Float32List(n);
    const back = 8; // сравниваем с последними 160 мс
    for (var i = 0; i < n; i++) {
      var sum = 0.0;
      var cnt = 0;
      for (var k = math.max(0, i - back); k < i; k++) {
        sum += db[k];
        cnt++;
      }
      final avg = cnt == 0 ? db[i] : sum / cnt;
      flux[i] = math.max(0, db[i] - avg).toDouble();
    }
    // Нормируем по 97-му перцентилю: самые сильные удары — около 1
    final sorted = List<double>.of(flux)..sort();
    final ref = math.max(1.0, sorted[(sorted.length * 0.97).floor().clamp(0, sorted.length - 1).toInt()]);
    final onset = Float32List(n);
    for (var i = 0; i < n; i++) {
      final v = (flux[i] / ref).clamp(0.0, 1.0);
      onset[i] = v < 0.25 ? 0 : math.pow(v, 1.5).toDouble();
    }
    // Громкость: от тишины (-45 дБ) до самого громкого места
    final peak = db.fold<double>(-60.0, (a, b) => math.max(a, b));
    final level = Float32List(n);
    for (var i = 0; i < n; i++) {
      level[i] = ((db[i] - (peak - 30)) / 30).clamp(0.0, 1.0);
    }
    return BeatMap(onset, level);
  }

  /// Пульс в момент [ms]: удар вспыхивает и гаснет за ~150 мс
  double pulseAt(int ms) {
    final i = ms ~/ frameMs;
    var best = 0.0;
    for (var k = 0; k < 8; k++) {
      final j = i - k;
      if (j < 0 || j >= onset.length) continue;
      final v = onset[j] * math.exp(-k * frameMs / 70.0);
      if (v > best) best = v;
    }
    return best;
  }

  double levelAt(int ms) {
    final i = ms ~/ frameMs;
    return i < 0 || i >= level.length ? 0 : level[i];
  }
}

/// Карты ударов для треков, которые играют сейчас. Одна на плеер
class BeatTracker {
  final PlayerController player;
  final Map<String, BeatMap> _maps = {};
  final Set<String> _busy = {};
  final Set<String> _failed = {};
  BeatTracker(this.player);

  static final Expando<BeatTracker> _of = Expando();
  static BeatTracker of(PlayerController p) => _of[p] ??= BeatTracker(p);

  /// Удар и громкость прямо сейчас (0..1). Пока карты нет — нули, а карта начинает считаться
  (double, double) now() {
    final t = player.current;
    if (t == null || !player.playing) return (0, 0);
    final m = _maps[t.id];
    if (m == null) {
      _prepare(t.id);
      return (0, 0);
    }
    final ms = SmoothPosition.of(player).value.inMilliseconds;
    return (m.pulseAt(ms), m.levelAt(ms));
  }

  void _prepare(String id) {
    if (_busy.contains(id) || _failed.contains(id)) return;
    _busy.add(id);
    unawaited(_analyze(id).whenComplete(() => _busy.remove(id)));
  }

  Future<void> _analyze(String id) async {
    final mixer = player.mixer;
    if (mixer == null) {
      _failed.add(id);
      return;
    }
    try {
      final src = mixer.cache.fileFor(id);
      // Звук ещё докачивается в кэш — ждём
      for (var i = 0; i < 60 && !(mixer.cache.has(id) && src.existsSync()); i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (player.current?.id != id) return; // трек уже сменили — попробуем, когда он заиграет снова
      }
      if (!(mixer.cache.has(id) && src.existsSync())) return;
      final tools = mixer.tools;
      if (!tools.ffmpeg.existsSync()) {
        await tools.ensure((_) {});
        if (!tools.ffmpeg.existsSync()) {
          _failed.add(id);
          return;
        }
      }
      await mixer.dir.create(recursive: true);
      final raw = File('${mixer.dir.path}${Platform.pathSeparator}beat_$id.raw');
      // Только низы (бочка и бас), моно, 2 кГц
      await Tools.run(tools.ffmpeg.path,
          ['-y', '-v', 'error', '-i', src.path, '-af', 'lowpass=f=160', '-ac', '1', '-ar', '2000', '-f', 's16le', raw.path]);
      if (!raw.existsSync()) {
        _failed.add(id);
        return;
      }
      final bytes = await raw.readAsBytes();
      await raw.delete();
      final m = BeatMap.fromPcm(bytes);
      if (m == null) {
        _failed.add(id);
        return;
      }
      _maps[id] = m;
      if (_maps.length > 40) _maps.remove(_maps.keys.first);
    } catch (e) {
      _failed.add(id);
      AppLog.warn('Ритм трека', e);
    }
  }
}
