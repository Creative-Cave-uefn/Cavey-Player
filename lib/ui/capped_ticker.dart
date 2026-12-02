import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Тикер с ограничением кадров. Обычный тикер просыпается на каждом кадре монитора (60–144 раз в секунду)
/// и каждый раз заставляет окно перерисоваться. Этот ждёт [interval] между кадрами по таймеру, и всё это время
/// приложение спит. Для медленных и фоновых анимаций (полоса перемотки, текст песни, фон) 20–30 кадров
/// на глаз не отличить от 144, а процессору и видеокарте работы в разы меньше.
class CappedTicker extends Ticker {
  final Duration interval;
  final void Function(CappedTicker)? onDispose;
  CappedTicker(super.onTick, {required this.interval, this.onDispose, super.debugLabel});

  Timer? _wait;
  final Stopwatch _since = Stopwatch();

  void _now(bool rescheduling) {
    _since
      ..reset()
      ..start();
    super.scheduleTick(rescheduling: rescheduling);
  }

  @override
  void scheduleTick({bool rescheduling = false}) {
    _wait?.cancel();
    _wait = null;
    final left = interval - _since.elapsed;
    // Первый кадр после запуска или снятия паузы — сразу
    if (!rescheduling || !_since.isRunning || left <= Duration.zero) {
      _now(rescheduling);
      return;
    }
    _wait = Timer(left, () {
      _wait = null;
      if (!isActive || muted || scheduled) return;
      // Из таймера — обычный запрос кадра: флаг «перепланирование» Flutter разрешает только изнутри кадра
      _now(false);
    });
  }

  @override
  void unscheduleTick() {
    _wait?.cancel();
    _wait = null;
    super.unscheduleTick();
  }

  @override
  void dispose() {
    _wait?.cancel();
    _wait = null;
    onDispose?.call(this);
    super.dispose();
  }
}

/// Замена TickerProviderStateMixin: анимации этого виджета (AnimationController с vsync: this и createTicker)
/// идут не чаще [tickInterval]. Как и у обычного миксина, тикеры замирают внутри TickerMode(enabled: false)
mixin CappedTickerProviderStateMixin<T extends StatefulWidget> on State<T> implements TickerProvider {
  /// По умолчанию 30 кадров в секунду
  Duration get tickInterval => const Duration(milliseconds: 33);

  final Set<CappedTicker> _tickers = {};
  ValueListenable<bool>? _mode;

  // TickerMode читается через уведомитель, а не через зависимость: тикеры часто создаются уже в initState
  void _watchMode() {
    final n = TickerMode.getNotifier(context);
    if (identical(n, _mode)) return;
    _mode?.removeListener(_applyMode);
    n.addListener(_applyMode);
    _mode = n;
  }

  void _applyMode() {
    final muted = !(_mode?.value ?? true);
    for (final t in _tickers) {
      t.muted = muted;
    }
  }

  @override
  Ticker createTicker(TickerCallback onTick) {
    _watchMode();
    final t = CappedTicker(onTick, interval: tickInterval, onDispose: _tickers.remove);
    t.muted = !(_mode?.value ?? true);
    _tickers.add(t);
    return t;
  }

  @override
  void didChangeDependencies() {
    if (_mode != null) {
      _watchMode();
      _applyMode();
    }
    super.didChangeDependencies();
  }

  @override
  void dispose() {
    _mode?.removeListener(_applyMode);
    _mode = null;
    super.dispose();
  }
}
