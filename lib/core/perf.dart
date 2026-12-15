// И1: замер нагрузки. Раз в минуту в журнал пишется, сколько кадров нарисовано, сколько времени
// занимает сборка и отрисовка кадра и не включился ли программный режим отрисовки (тогда всё ложится на процессор).
// Сравните цифры с живым фоном и с режимом «Неподвижный» в настройках.

import 'dart:async';
import 'dart:ui' show FrameTiming;
import 'dart:io';
import 'package:flutter/painting.dart';

import 'package:flutter/foundation.dart';

import 'package:flutter/scheduler.dart';

import 'log.dart';

/// Temporary local A/B switches. Normal settings are never modified.
enum RenderFeature { backgroundMotion, opticalGlass, grain, backdropBlur, smoothProgress }

class RenderDiagnostics {
  static final disabled = ValueNotifier<Set<RenderFeature>>({});
  // Experimental offscreen glass must be opt-in until Windows profiling
  // proves that it improves total frame cost, not just shader pixel count.
  static final cachedGlass = ValueNotifier<bool>(false);
  static bool enabled(RenderFeature feature) => !disabled.value.contains(feature);
  static void setEnabled(RenderFeature feature, bool enabled) {
    final next = {...disabled.value};
    if (enabled) {
      next.remove(feature);
    } else {
      next.add(feature);
    }
    if (!setEquals(next, disabled.value)) disabled.value = next;
  }
  static void reset() {
    if (disabled.value.isNotEmpty) disabled.value = {};
    if (cachedGlass.value) cachedGlass.value = false;
  }
}

class PerfLog {
  static bool _started = false;
  static String Function()? memoryDetails;

  static void configureImageCache({bool lowMemory = false}) {
    final cache = PaintingBinding.instance.imageCache;
    cache.maximumSizeBytes = (lowMemory ? 12 : 32) * 1024 * 1024;
    cache.maximumSize = lowMemory ? 100 : 240;
  }

  static void reportMemory() {
    final cache = PaintingBinding.instance.imageCache;
    String mib(int n) => (n / 1048576).toStringAsFixed(1);
    AppLog.info('Память: RSS ${mib(ProcessInfo.currentRss)} МиБ, пик ${mib(ProcessInfo.maxRss)} МиБ; '
        'ImageCache ${mib(cache.currentSizeBytes)} МиБ / ${cache.currentSize} записей, '
        'live=${cache.liveImageCount}, pending=${cache.pendingImageCount}'
        '${memoryDetails == null ? "" : "; ${memoryDetails!()}"}');
  }
  static int _frames = 0;
  static int _buildUs = 0, _rasterUs = 0, _maxUs = 0, _slow = 0;

  // Overlay counters are separate from the existing minute log. No polling
  // or widget rebuilds are scheduled when the monitor is closed.
  static bool monitorOpen = false;
  static int _sampleFrames = 0, _sampleBuild = 0, _sampleRaster = 0;
  static int _sampleSlow = 0, _sampleMax = 0, _meshFrames = 0;
  static int _meshUs = 0, _meshWidth = 0, _meshHeight = 0, _meshLevel = 0;
  static int _glassFrames = 0, _glassUs = 0;
  static final Stopwatch _sampleClock = Stopwatch();

  static void openMonitor() {
    monitorOpen = true;
    _sampleClock.start();
    sample();
  }

  static void closeMonitor() {
    monitorOpen = false;
    _sampleClock.stop();
  }

  static void meshFrame(int width, int height, int elapsedUs, int level) {
    if (!monitorOpen) return;
    _meshFrames++;
    _meshUs += elapsedUs;
    _meshWidth = width;
    _meshHeight = height;
    _meshLevel = level;
  }

  static void glassFrame(int elapsedUs) {
    if (!monitorOpen) return;
    _glassFrames++;
    _glassUs += elapsedUs;
  }

  static PerfSample sample() {
    final seconds = _sampleClock.elapsedMicroseconds / 1e6;
    double avg(int total, int n) => n == 0 ? 0 : total / n / 1000;
    final result = PerfSample(
      fps: seconds > 0 ? _sampleFrames / seconds : 0,
      meshFps: seconds > 0 ? _meshFrames / seconds : 0,
      buildMs: avg(_sampleBuild, _sampleFrames),
      rasterMs: avg(_sampleRaster, _sampleFrames),
      maxMs: _sampleMax / 1000,
      slow: _sampleSlow,
      meshMs: avg(_meshUs, _meshFrames),
      glassFps: seconds > 0 ? _glassFrames / seconds : 0,
      glassMs: avg(_glassUs, _glassFrames),
      meshWidth: _meshWidth, meshHeight: _meshHeight, level: _meshLevel,
      rssMiB: kIsWeb ? 0 : ProcessInfo.currentRss / (1024 * 1024),
      imageCacheMiB: PaintingBinding.instance.imageCache.currentSizeBytes / 1048576,
      liveImages: PaintingBinding.instance.imageCache.liveImageCount,
      memoryDetails: memoryDetails?.call() ?? '',
    );
    _sampleFrames = _sampleBuild = _sampleRaster = _sampleSlow = _sampleMax = 0;
    _meshFrames = _meshUs = _glassFrames = _glassUs = 0;
    _sampleClock.reset();
    return result;
  }

  static void start() {
    if (_started) return;
    _started = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    Timer.periodic(const Duration(minutes: 1), (_) => _report());
  }

  static void _onTimings(List<FrameTiming> list) {
    for (final t in list) {
      _frames++;
      _buildUs += t.buildDuration.inMicroseconds;
      _rasterUs += t.rasterDuration.inMicroseconds;
      final total = t.totalSpan.inMicroseconds;
      if (total > _maxUs) _maxUs = total;
      if (total > 20000) _slow++;
      if (monitorOpen) {
        _sampleFrames++;
        _sampleBuild += t.buildDuration.inMicroseconds;
        _sampleRaster += t.rasterDuration.inMicroseconds;
        if (total > _sampleMax) _sampleMax = total;
        if (total > 20000) _sampleSlow++;
      }
    }
  }

  static void _report() {
    reportMemory();
    if (_frames == 0) {
      AppLog.info('Нагрузка: за минуту кадров не рисовалось (окно скрыто или фон неподвижен)');
      return;
    }
    AppLog.info('Нагрузка: за минуту $_frames кадров, сборка ${(_buildUs / _frames / 1000).toStringAsFixed(1)} мс, '
        'отрисовка ${(_rasterUs / _frames / 1000).toStringAsFixed(1)} мс, самый долгий ${(_maxUs / 1000).toStringAsFixed(0)} мс, '
        'дольше 20 мс: $_slow');
    _frames = 0;
    _buildUs = _rasterUs = _maxUs = _slow = 0;
  }
}

class PerfSample {
  final double fps, meshFps, buildMs, rasterMs, maxMs, meshMs, rssMiB;
  final double glassFps, glassMs, imageCacheMiB;
  final int liveImages;
  final String memoryDetails;
  final int slow, meshWidth, meshHeight, level;
  const PerfSample({required this.fps, required this.meshFps,
    required this.buildMs, required this.rasterMs, required this.maxMs,
    required this.slow, required this.meshMs, required this.glassFps,
    required this.glassMs, required this.meshWidth,
    required this.meshHeight, required this.level, required this.rssMiB, required this.imageCacheMiB,
    required this.liveImages, required this.memoryDetails});
}
