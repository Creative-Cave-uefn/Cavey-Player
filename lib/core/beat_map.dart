import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:isolate';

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

  /// Громкость середины (300–3000 Гц) и верхов (от 4 кГц), 0..1. Пустые — не считались
  final Float32List mid;
  final Float32List high;
  BeatMap(this.onset, this.level, {Float32List? mid, Float32List? high})
      : mid = mid ?? Float32List(0),
        high = high ?? Float32List(0);

  int get memoryBytes => onset.lengthInBytes + level.lengthInBytes + mid.lengthInBytes + high.lengthInBytes;

  /// Три полосы из ffmpeg: f32le, по три канала (квадраты сигнала низов, середины и верхов), [rate] Гц.
  /// Квадраты усредняем по 20 мс — получается энергия, из неё громкость в дБ
  static BeatMap? fromBands(Uint8List raw, {int rate = 2000}) {
    final data = ByteData.sublistView(raw);
    final n = raw.length ~/ 12;
    final frame = rate * frameMs ~/ 1000;
    final frames = n ~/ frame;
    if (frames < 50) return null;
    final db = [Float32List(frames), Float32List(frames), Float32List(frames)];
    for (var f = 0; f < frames; f++) {
      final sum = [0.0, 0.0, 0.0];
      for (var k = f * frame; k < (f + 1) * frame; k++) {
        for (var ch = 0; ch < 3; ch++) {
          sum[ch] += data.getFloat32((k * 3 + ch) * 4, Endian.little).abs();
        }
      }
      for (var ch = 0; ch < 3; ch++) {
        final rms = math.sqrt(sum[ch] / frame);
        db[ch][f] = rms <= 1e-6 ? -60.0 : math.max(-60.0, 20 * math.log(rms) / math.ln10);
      }
    }
    final low = fromEnergyDb(db[0]);
    return BeatMap(low.onset, low.level, mid: levelsOf(db[1]), high: levelsOf(db[2]));
  }

  /// Same 20 ms integration as fromBands, but reads bounded blocks inside the worker.
  static BeatMap? fromBandFile(String path, {int rate = 2000}) {
    final frame = rate * frameMs ~/ 1000;
    if (frame <= 0) return null;
    final file = File(path).openSync();
    try {
      final frames = file.lengthSync() ~/ (frame * 12);
      if (frames < 50 || frames > 50 * 60 * 180) return null;
      final db = List.generate(3, (_) => Float32List(frames));
      const blockFrames = 256;
      final buf = Uint8List(blockFrames * frame * 12);
      final data = ByteData.sublistView(buf);
      for (var start = 0; start < frames; start += blockFrames) {
        final count = math.min(blockFrames, frames - start);
        final bytes = count * frame * 12;
        var read = 0;
        while (read < bytes) {
          final got = file.readIntoSync(buf, read, bytes);
          if (got == 0) return null;
          read += got;
        }
        for (var f = 0; f < count; f++) {
          for (var ch = 0; ch < 3; ch++) {
            var sum = 0.0;
            for (var k = f * frame; k < (f + 1) * frame; k++) {
              sum += data.getFloat32((k * 3 + ch) * 4, Endian.little).abs();
            }
            final rms = math.sqrt(sum / frame);
            db[ch][start + f] = rms <= 1e-6 ? -60.0 : math.max(-60.0, 20 * math.log(rms) / math.ln10);
          }
        }
      }
      final low = fromEnergyDb(db[0]);
      return BeatMap(low.onset, low.level, mid: levelsOf(db[1]), high: levelsOf(db[2]));
    } finally {
      file.closeSync();
    }
  }

  /// Громкость 0..1: от «на 30 дБ тише самого громкого» до самого громкого места
  static Float32List levelsOf(List<double> db) {
    final peak = db.fold<double>(-60.0, (a, b) => math.max(a, b));
    final out = Float32List(db.length);
    for (var i = 0; i < db.length; i++) {
      out[i] = ((db[i] - (peak - 30)) / 30).clamp(0.0, 1.0);
    }
    return out;
  }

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
    final sorted = Float32List.fromList(flux)..sort();
    final ref = math.max(1.0, sorted[(sorted.length * 0.97).floor().clamp(0, sorted.length - 1).toInt()]);
    final onset = Float32List(n);
    for (var i = 0; i < n; i++) {
      final v = (flux[i] / ref).clamp(0.0, 1.0);
      onset[i] = v < 0.25 ? 0 : math.pow(v, 1.5).toDouble();
    }
    return BeatMap(onset, levelsOf(db));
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

  double levelAt(int ms) => _at(level, ms);
  double midAt(int ms) => _at(mid, ms);
  double highAt(int ms) => _at(high, ms);

  static double _at(Float32List a, int ms) {
    final i = ms ~/ frameMs;
    return i < 0 || i >= a.length ? 0 : a[i];
  }
}

// Keep the isolate closure outside BeatTracker so it cannot capture the player.
Future<BeatMap?> _readBandMap(String path) => Isolate.run(() => BeatMap.fromBandFile(path));

/// Карты ударов для треков, которые играют сейчас. Одна на плеер
class BeatTracker {
  final PlayerController player;
  final Map<String, BeatMap> _maps = {};
  static const _budget = 8 * 1024 * 1024;
  int get memoryBytes => _maps.values.fold<int>(0, (n, m) => n + m.memoryBytes);
  BeatMap? _touch(String id) {
    final m = _maps.remove(id);
    if (m != null) _maps[id] = m;
    return m;
  }
  final Set<String> _busy = {};
  final Set<String> _failed = {};
  BeatTracker(this.player);

  static final Expando<BeatTracker> _of = Expando();
  static BeatTracker of(PlayerController p) => _of[p] ??= BeatTracker(p);

  /// Удар и громкость прямо сейчас (0..1). Пока карты нет — нули, а карта начинает считаться
  (double, double) now() {
    final t = player.current;
    if (t == null || !player.playing) return (0, 0);
    final m = _touch(t.id);
    if (m == null) {
      _prepare(t.id);
      return (0, 0);
    }
    final ms = SmoothPosition.of(player).value.inMilliseconds;
    return (m.pulseAt(ms), m.levelAt(ms));
  }

  /// Nullable for lyrics: silence is a valid zero, not a missing map.
  /// A weighted window removes the 20 ms frame steps.
  double? lyricsEnergyAt(Duration position) {
    final t = player.current;
    if (t == null) return null;
    final m = _touch(t.id);
    if (m == null) {
      _prepare(t.id);
      return null;
    }
    final ms = position.inMicroseconds / 1000;
    var total = 0.0;
    var weights = 0.0;
    for (var k = -4; k <= 4; k++) {
      final weight = (5 - k.abs()).toDouble();
      final at = math.max(0, (ms + k * BeatMap.frameMs).round());
      total += weight * (0.45 * m.levelAt(at) + 0.55 * m.pulseAt(at));
      weights += weight;
    }
    return (total / weights).clamp(0.0, 1.0).toDouble();
  }

  /// Для визуализатора: удар низов, громкость низов, середины и верхов (0..1). Пока карты нет — нули
  (double, double, double, double) bands() {
    final t = player.current;
    if (t == null || !player.playing) return (0, 0, 0, 0);
    final m = _touch(t.id);
    if (m == null) {
      _prepare(t.id);
      return (0, 0, 0, 0);
    }
    final ms = SmoothPosition.of(player).value.inMilliseconds;
    return (m.pulseAt(ms), m.levelAt(ms), m.midAt(ms), m.highAt(ms));
  }

  void _prepare(String id) {
    if (_busy.isNotEmpty || _failed.contains(id)) return; // At most one audio analysis per player.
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
      // Трек играет потоком (с сервера) и ещё не сохранён — просим кэш скачать его первым:
      // ffmpeg разбирает файл с диска, а в следующий раз трек и так включится без сети
      if (!mixer.cache.has(id)) mixer.cache.enqueue(id, front: true);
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
      // Три полосы — низы (бочка и бас), середина и верха — квадратами сигнала, три канала по 2 кГц.
      // Квадрат до понижения частоты: верха выше 1 кГц иначе пропали бы, а энергия от него не зависит
      if (player.current?.id != id) return;
      await Tools.run(tools.ffmpeg.path, [
        '-y', '-v', 'error', '-threads', '1', '-filter_complex_threads', '1', '-i', src.path,
        '-filter_complex',
        '[0:a]aformat=sample_fmts=fltp:channel_layouts=mono,asplit=3[a][b][c];'
            '[a]lowpass=f=160,aeval=val(0)*val(0)[l];'
            '[b]highpass=f=300,lowpass=f=3000,aeval=val(0)*val(0)[m];'
            '[c]highpass=f=4000,aeval=val(0)*val(0)[h];'
            '[l][m][h]amerge=inputs=3,aresample=2000',
        '-f', 'f32le', raw.path,
      ]);
      if (!raw.existsSync()) {
        _failed.add(id);
        return;
      }
      BeatMap? m;
      try {
        final path = raw.path;
        if (player.current?.id == id) {
          m = await _readBandMap(path);
        }
      } finally {
        try { await raw.delete(); } catch (_) {}
      }
      if (player.current?.id != id) return;
      if (m == null) {
        _failed.add(id);
        return;
      }
      _maps[id] = m;
      while ((_maps.length > 40 || memoryBytes > _budget) && _maps.length > 1) {
        _maps.remove(_maps.keys.first);
      }
    } catch (e) {
      _failed.add(id);
      AppLog.warn('Ритм трека', e);
    }
  }
}
