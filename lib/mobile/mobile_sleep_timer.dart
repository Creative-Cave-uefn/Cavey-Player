import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Local playback timer, independent of the page displaying its controls.
/// No extra player, foreground service, or wake lock is created.
class MobileSleepTimer extends ChangeNotifier with WidgetsBindingObserver {
  MobileSleepTimer({required this.pause, required this.canPause}) {
    WidgetsBinding.instance.addObserver(this);
  }

  final Future<void> Function() pause;
  final bool Function() canPause;
  Timer? _timer;
  DateTime? deadline;
  String? result;
  int _generation = 0;
  bool _disposed = false;

  bool get active => deadline != null;
  Duration get remaining {
    final d = deadline?.difference(DateTime.now()) ?? Duration.zero;
    return d.isNegative ? Duration.zero : d;
  }

  bool start(Duration duration) {
    if (_disposed || duration <= Duration.zero || !canPause()) return false;
    _timer?.cancel();
    final generation = ++_generation;
    result = null;
    deadline = DateTime.now().add(duration);
    _timer = Timer(duration, () => unawaited(_expire(generation)));
    notifyListeners();
    return true;
  }

  void cancel() {
    ++_generation;
    _timer?.cancel();
    _timer = null;
    deadline = null;
    result = null;
    if (!_disposed) notifyListeners();
  }

  Future<void> _expire(int generation) async {
    if (_disposed || !active || generation != _generation) return;
    _timer?.cancel();
    _timer = null;
    deadline = null;
    notifyListeners();
    String message;
    try {
      if (canPause()) {
        await pause();
        message = 'Воспроизведение остановлено по таймеру';
      } else {
        message = 'Таймер завершён, активный джем не прерван';
      }
    } catch (_) {
      message = 'Не удалось остановить воспроизведение';
    }
    if (!_disposed && generation == _generation) {
      result = message;
      notifyListeners();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && active && remaining == Duration.zero) {
      unawaited(_expire(_generation));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }
}
