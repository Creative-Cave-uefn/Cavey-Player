import 'dart:async';

import 'package:flutter/foundation.dart';

/// Desktop only: cap requests from all animations together, not each ticker
/// independently. Audio, networking and playback clocks do not use this policy.
enum DesktopRenderMode {
  balanced(60),
  economy(30),
  native(null);

  final int? maxFps;
  const DesktopRenderMode(this.maxFps);

  static DesktopRenderMode parse(String value) => values.firstWhere(
      (mode) => mode.name == value, orElse: () => balanced);
}

final desktopRenderMode = ValueNotifier(DesktopRenderMode.balanced);

/// A quiet audio player does not need interactive frame rates. Still allow
/// immediate interaction/scrolling, then let passive visuals settle to 10fps.
class InteractionRenderBudget {
  InteractionRenderBudget({Duration Function()? now})
      : _now = now ?? FrameRequestPacer._monotonicClock();
  final Duration Function() _now;
  Duration? _lastInput;
  static const idleFps = 10;
  static const activePeriod = Duration(milliseconds: 1100);

  void noteInput() => _lastInput = _now();

  int? fpsFor(DesktopRenderMode mode) {
    if (mode != DesktopRenderMode.economy) return mode.maxFps;
    final last = _lastInput;
    return last != null && _now() - last < activePeriod
        ? mode.maxFps : idleFps;
  }
}

/// Notification policy only; never quantize the underlying playback clock.
class ProgressUpdateGate {
  int? _lastMs;
  bool allow(int nowMs, {required bool economy, bool immediate = false}) {
    final last = _lastMs;
    if (economy && !immediate && last != null && nowMs - last < 200) return false;
    _lastMs = nowMs;
    return true;
  }
}

/// Coalesces ordinary frame requests. We pace requests (not begin-frame
/// callbacks) so a late vsync does not postpone the next request by another
/// whole refresh interval. No timer runs unless a frame was requested.
class FrameRequestPacer {
  FrameRequestPacer({Duration Function()? now})
      : _now = now ?? _monotonicClock();

  static Duration Function() _monotonicClock() {
    final clock = Stopwatch()..start();
    return () => clock.elapsed;
  }

  final Duration Function() _now;
  Duration? _lastRequest;
  Timer? _pending;
  bool get hasPending => _pending?.isActive ?? false;

  void cancel() {
    _pending?.cancel();
    _pending = null;
  }

  void request({
    required int? maxFps,
    required bool Function() canRequest,
    required VoidCallback send,
  }) {
    if (!canRequest()) {
      cancel();
      return;
    }
    final last = _lastRequest;
    final interval = maxFps == null
        ? Duration.zero
        : Duration(microseconds: 1000000 ~/ maxFps);
    final remaining = last == null ? Duration.zero : interval - (_now() - last);
    // A small early tolerance avoids missing a 60Hz vsync because of
    // timestamp/timer rounding. Keep the nominal deadline as the anchor
    // if we send early, so the tolerance does not accumulate into extra FPS.
    if (remaining <= const Duration(microseconds: 750)) {
      cancel();
      _lastRequest = remaining > Duration.zero ? last! + interval : _now();
      send();
      return;
    }
    // A settings change may request an earlier frame. Recompute the same
    // absolute deadline without pushing it back on every incoming request.
    cancel();
    _pending = Timer(remaining, () {
      _pending = null;
      if (!canRequest()) return;
      _lastRequest = _now();
      send();
    });
  }
}
