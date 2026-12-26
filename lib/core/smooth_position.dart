import 'dart:async';

import 'package:flutter/foundation.dart';

import 'player.dart';
import 'visibility.dart';
import 'render_performance.dart';

/// Позиция воспроизведения для полосы перемотки без рывков.
/// Движок присылает позицию несколько раз в секунду, и полоса прыгает; здесь между такими сообщениями
/// позиция досчитывается по часам на каждом кадре, а новое значение от движка подтягивает её мягко.
/// Кадры запрашиваются только пока трек играет и у полосы есть слушатели.
class SmoothPosition extends ChangeNotifier implements ValueListenable<Duration> {
  final PlayerController player;
  final Stopwatch _clock = Stopwatch()..start();
  int _anchorMs = 0;
  int _stampMs = 0;
  final _gate = ProgressUpdateGate();
  (String?, bool, bool, Duration)? _state;
  Duration? _timerInterval;

  SmoothPosition(this.player) {
    _anchorMs = player.position.value.inMilliseconds;
    player.position.addListener(_onReal);
    player.addListener(_playerChanged);
    _state = _playerState;
  }

  /// Одна на плеер: у всех полос общие часы
  static final Expando<SmoothPosition> _of = Expando();
  static SmoothPosition of(PlayerController p) => _of[p] ??= SmoothPosition(p);

  int get _nowMs => _clock.elapsedMilliseconds;

  /// Предсказанное сейчас значение
  int _predictedMs() {
    final real = player.position.value.inMilliseconds;
    if (!player.playing || player.buffering) return real;
    var v = _anchorMs + (_nowMs - _stampMs);
    final total = player.duration.inMilliseconds;
    if (total > 0 && v > total) v = total;
    return v < 0 ? 0 : v;
  }

  @override
  Duration get value => Duration(milliseconds: _predictedMs());

  void _onReal() {
    final real = player.position.value.inMilliseconds;
    final predicted = _predictedMs();
    final diff = real - predicted;
    // Небольшое расхождение гасим плавно; перемотка или новый трек — прыжок сразу
    _anchorMs = (diff.abs() < 350 && player.playing) ? predicted + (diff * 0.25).round() : real;
    _stampMs = _nowMs;
    _publish(immediate: diff.abs() >= 350 || !player.playing);
    _refreshTimer();
  }

  (String?, bool, bool, Duration) get _playerState =>
      (player.current?.id, player.playing, player.buffering, player.duration);

  void _playerChanged() {
    final next = _playerState;
    if (_state != next) {
      _state = next;
      // Track changes, pause/resume, buffering and duration must be visible
      // immediately even in economy. The precise playback clock is unchanged.
      _anchorMs = player.position.value.inMilliseconds;
      _stampMs = _nowMs;
      _publish(immediate: true);
    }
    _refreshTimer();
  }

  void _publish({bool immediate = false}) {
    if (!hasListeners || windowAway.value) return;
    if (_gate.allow(_nowMs,
        economy: desktopRenderMode.value == DesktopRenderMode.economy,
        immediate: immediate)) {
      notifyListeners();
    }
  }

  Timer? _timer;

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
    _timerInterval = null;
  }

  void _refreshTimer() {
    if (!player.playing || player.buffering || !hasListeners || windowAway.value) {
      _stopTimer();
      return;
    }
    final interval = desktopRenderMode.value == DesktopRenderMode.economy
        ? const Duration(milliseconds: 200)
        : const Duration(milliseconds: 33);
    if (_timer != null && _timerInterval == interval) return;
    _stopTimer();
    _timerInterval = interval;
    _timer = Timer.periodic(interval, (_) => _publish());
  }

  void _policyChanged() {
    _refreshTimer();
    _publish(immediate: true);
  }

  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (first) {
      desktopRenderMode.addListener(_policyChanged);
      windowAway.addListener(_policyChanged);
    }
    _refreshTimer();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      desktopRenderMode.removeListener(_policyChanged);
      windowAway.removeListener(_policyChanged);
      _stopTimer();
    }
  }

  @override
  void dispose() {
    desktopRenderMode.removeListener(_policyChanged);
    windowAway.removeListener(_policyChanged);
    player.position.removeListener(_onReal);
    player.removeListener(_playerChanged);
    _stopTimer();
    super.dispose();
  }
}
