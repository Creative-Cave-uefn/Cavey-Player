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
