import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/perf.dart';
import '../core/visibility.dart';

/// Ctrl+Shift+F12 toggles a local-only, opt-in performance HUD.
class PerformanceOverlayHost extends StatefulWidget {
  final Widget child;
  const PerformanceOverlayHost({super.key, required this.child});

  @override
  State<PerformanceOverlayHost> createState() => _PerformanceOverlayHostState();
}

class _PerformanceOverlayHostState extends State<PerformanceOverlayHost> {
  bool _open = false;

  bool _key(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.f12 &&
        keyboard.isControlPressed && keyboard.isShiftPressed) {
      setState(() => _open = !_open);
      if (!_open) RenderDiagnostics.reset();
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    RenderDiagnostics.reset();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
    widget.child,
    if (_open) const Positioned(top: 52, right: 12, child: _PerformanceHud()),
  ]);
}

class _PerformanceHud extends StatefulWidget {
  const _PerformanceHud();

  @override
  State<_PerformanceHud> createState() => _PerformanceHudState();
}

class _PerformanceHudState extends State<_PerformanceHud> {
  Timer? _timer;
  PerfSample? _sample;

  @override
  void initState() {
    super.initState();
    windowAway.addListener(_visibility);
    _visibility();
  }

  void _visibility() {
    _timer?.cancel();
    _timer = null;
    PerfLog.closeMonitor();
    if (windowAway.value) return;
    PerfLog.openMonitor();
    // Flutter batches frame timings in release builds. A two-second window
    // avoids unstable one-second readings and keeps HUD repaint cost low.
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) setState(() => _sample = PerfLog.sample());
    });
  }

  @override
  void dispose() {
    windowAway.removeListener(_visibility);
    _timer?.cancel();
    PerfLog.closeMonitor();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = _sample;
    String ms(double n) => n.toStringAsFixed(1);
    return Material(type: MaterialType.transparency,
      child: RepaintBoundary(
        child: DecoratedBox(
          decoration: BoxDecoration(color: const Color(0xF0191B20),
              border: Border.all(color: const Color(0xFF454952)),
              borderRadius: BorderRadius.circular(12)),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: DefaultTextStyle(
              style: const TextStyle(color: Colors.white, fontSize: 12,
                  fontFeatures: [FontFeature.tabularFigures()]),
              child: ConstrainedBox(constraints: BoxConstraints(maxHeight: (MediaQuery.sizeOf(context).height - 90).clamp(100.0, 650.0).toDouble()), child: SingleChildScrollView(child: SizedBox(width: 248, child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Cavey • Performance', style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  if (s == null) const Text('Сбор данных…') else ...[
                    Text('Rendered FPS    ${ms(s.fps)}'),
                    Text('UI / Raster     ${ms(s.buildMs)} / ${ms(s.rasterMs)} ms'),
                    Text('Max frame       ${ms(s.maxMs)} ms'),
                    Text('Frames >20 ms   ${s.slow}'),
                    Text('Ambient FPS     ${ms(s.meshFps)}'),
                    Text('Scene latency   ${ms(s.meshMs)} ms'),
                    Text('Glass FPS       ${ms(s.glassFps)}'),
                    Text('Glass latency   ${ms(s.glassMs)} ms'),
                    Text('Mesh size       ${s.meshWidth} × ${s.meshHeight}'),
                    Text('Quality level   ${3 - s.level}/3'),
                    Text('Process RSS     ${s.rssMiB.toStringAsFixed(0)} MiB'),
                    Text('Image cache     ${ms(s.imageCacheMiB)} MiB'),
                    Text('Live images     ${s.liveImages}'),
                    if (s.memoryDetails.isNotEmpty) Text(s.memoryDetails),
                  ],
                  const Divider(color: Color(0xFF454952)),
                  const _RenderSwitches(),
                  const SizedBox(height: 8),
                  const Text('Ctrl+Shift+F12 • закрыть и сбросить', style: TextStyle(
                    color: Color(0xFFB1B6BF), fontSize: 11)),
                ],
              )))),
            ),
          ),
        ),
      ),
    );
  }
}


class _RenderSwitches extends StatelessWidget {
  const _RenderSwitches();

  static const labels = <RenderFeature,String>{
    RenderFeature.backgroundMotion: 'Движение фона',
    RenderFeature.opticalGlass: 'Оптическое стекло',
    RenderFeature.grain: 'Зернистость',
    RenderFeature.backdropBlur: 'Размытие меню',
    RenderFeature.smoothProgress: 'Плавный прогресс',
  };

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Set<RenderFeature>>(
    valueListenable: RenderDiagnostics.disabled,
    builder: (context, disabled, _) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('A/B диагностика • временно'),
        ValueListenableBuilder<bool>(
          valueListenable: RenderDiagnostics.cachedGlass,
          builder: (context, cached, _) => SizedBox(height: 32, child: Row(children: [
            const Expanded(child: Text('Кеш стекла (эксперимент)')),
            Checkbox(value: cached, onChanged: (v) => RenderDiagnostics.cachedGlass.value = v ?? false,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact),
          ])),
        ),
        for (final item in labels.entries)
          SizedBox(height: 32, child: Row(children: [
            Expanded(child: Text(item.value)),
            Checkbox(
              value: !disabled.contains(item.key),
              onChanged: (v) => RenderDiagnostics.setEnabled(item.key, v ?? true),
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
          ])),
        ValueListenableBuilder<bool>(
          valueListenable: RenderDiagnostics.cachedGlass,
          builder: (context, cached, _) => TextButton(
            onPressed: disabled.isEmpty && !cached ? null : RenderDiagnostics.reset,
            child: const Text('Восстановить эффекты')),
        ),
      ],
    ),
  );
}
