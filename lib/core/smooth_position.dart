import 'dart:async';

import 'package:flutter/foundation.dart';

import 'player.dart';
import 'visibility.dart';
import 'perf.dart';

/// Позиция воспроизведения для полосы перемотки без рывков.
/// Движок присылает позицию несколько раз в секунду, и полоса прыгает; здесь между такими сообщениями
/// позиция досчитывается по часам на каждом кадре, а новое значение от движка подтягивает её мягко.
/// Кадры запрашиваются только пока трек играет и у полосы есть слушатели.
class SmoothPosition extends ChangeNotifier implements ValueListenable<Duration> {
  final PlayerController player;
  final Stopwatch _clock = Stopwatch()..start();
  int _anchorMs = 0;
  int _stampMs = 0;
  bool _running = false;
  bool get _enabled => !windowAway.value &&
      RenderDiagnostics.enabled(RenderFeature.smoothProgress);

  SmoothPosition(this.player) {
    _anchorMs = player.position.value.inMilliseconds;
    player.position.addListener(_onReal);
    player.addListener(_wake);
  }

  /// Одна на плеер: у всех полос общие часы
  static final Expando<SmoothPosition> _of = Expando();
  static SmoothPosition of(PlayerController p) => _of[p] ??= SmoothPosition(p);

  int get _nowMs => _clock.elapsedMilliseconds;

  /// Предсказанное сейчас значение
  int _predictedMs() {
    final real = player.position.value.inMilliseconds;
    if (!player.playing) return real;
    var v = _anchorMs + (_nowMs - _stampMs);
    final total = player.duration.inMilliseconds;
    if (total > 0 && v > total) v = total;
    return v < 0 ? 0 : v;
  }

  @override
  Duration get value => _enabled ? Duration(milliseconds: _predictedMs()) : player.position.value;

  void _onReal() {
    final real = player.position.value.inMilliseconds;
    final predicted = _predictedMs();
    final diff = real - predicted;
    // Небольшое расхождение гасим плавно; перемотка или новый трек — прыжок сразу
    _anchorMs = (diff.abs() < 350 && player.playing) ? predicted + (diff * 0.25).round() : real;
    _stampMs = _nowMs;
    // Native position events correct the clock, but do not schedule an
    // additional visual frame between periodic ticks unless a seek occurred.
    if (!windowAway.value && (!_running || !player.playing || diff.abs() >= 350)) {
      notifyListeners();
    }
    _wake();
  }

  /// 30 раз в секунду по таймеру, а не на каждом кадре монитора (до 144 раз): полоса едет так же плавно,
  /// а окно не перерисовывается впустую
  Timer? _timer;

  void _wake() {
    if (_running || !player.playing || !hasListeners || !_enabled) return;
    // После паузы или перемотки отсчёт идёт от свежей позиции
    _anchorMs = player.position.value.inMilliseconds;
    _stampMs = _nowMs;
    _running = true;
    _timer = Timer.periodic(Duration(milliseconds: windowFocused.value ? 33 : 100), (_) => _tick());
  }

  void _focusChanged() {
    if (!_running) return;
    _timer?.cancel();
    _timer = null;
    _running = false;
    _wake();
  }

  void _visibility() {
    if (!_enabled) {
      _timer?.cancel();
      _timer = null;
      _running = false;
    } else {
      _wake();
      if (hasListeners) notifyListeners();
    }
  }

  void _tick() {
    if (!player.playing || !hasListeners || !_enabled) {
      _timer?.cancel();
      _timer = null;
      _running = false;
      return;
    }
    notifyListeners();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      windowAway.removeListener(_visibility);
      windowFocused.removeListener(_focusChanged);
      RenderDiagnostics.disabled.removeListener(_visibility);
      _timer?.cancel();
      _timer = null;
      _running = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    player.position.removeListener(_onReal);
    player.removeListener(_wake);
    windowAway.removeListener(_visibility);
    windowFocused.removeListener(_focusChanged);
    RenderDiagnostics.disabled.removeListener(_visibility);
    super.dispose();
  }

  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (first) {
      windowAway.addListener(_visibility);
      windowFocused.addListener(_focusChanged);
      RenderDiagnostics.disabled.addListener(_visibility);
    }
    _wake();
  }
}
