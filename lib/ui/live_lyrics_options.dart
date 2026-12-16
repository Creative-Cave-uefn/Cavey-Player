import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'adaptive_lyrics.dart';

/// Local desktop settings, independent from lyric parsing and active lines.
class LiveLyricsOptions {
  static const presets = ['classic', 'fluid', 'cavey', 'cinema', 'pulse', 'bloom', 'custom'];
  static const effects = <String, String>{
    'fluid': 'Плавная заливка слов',
    'glow': 'Свечение',
    'emphasis': 'Акцент длинных нот',
    'scale': 'Увеличение отдельных слов',
    'depth': 'Глубина и размытие',
    'spring': 'Пружинная прокрутка',
    'breaks': 'Анимация пауз',
    'duet': 'Разделение дуэтов',
    'rhythm': 'Волна в ритм музыки',
    'adaptive': 'Адаптивные побуквенные эффекты',
  };
  final bool enabled;
  final String preset;
  final double intensity;
  final Set<String> selected;
  final AdaptiveLyricsTuning tuning;
  final double waveAmplitude, waveSmoothing;
  static double _number(String? raw, double fallback, double min, double max) {
    final n = double.tryParse(raw ?? '');
    return n == null || !n.isFinite ? fallback : n.clamp(min, max).toDouble();
  }
  const LiveLyricsOptions(this.enabled, this.preset, this.intensity, this.selected, {this.tuning = const AdaptiveLyricsTuning(), this.waveAmplitude = 2.0, this.waveSmoothing = 180.0});
  static Set<String> defaults(String preset) => switch (preset) {
    'classic' => {'duet'},
    'fluid' => {'fluid', 'spring', 'duet'},
    'cinema' => {'fluid', 'glow', 'depth', 'spring', 'breaks', 'duet'},
    'pulse' => {'fluid', 'glow', 'emphasis', 'scale', 'rhythm', 'spring', 'duet'},
    'bloom' => {'fluid', 'glow', 'emphasis', 'scale', 'depth', 'spring', 'breaks', 'duet', 'adaptive'},
    'custom' => effects.keys.toSet(),
    _ => effects.keys.where((e) => e != 'adaptive').toSet(),
  };
  factory LiveLyricsOptions.read(Map<String, String> view, {bool reducedMotion = false}) {
    final raw = view['lyrics.preset'] ?? 'cavey';
    final preset = presets.contains(raw) ? raw : 'cavey';
    final n = double.tryParse(view['lyrics.intensity'] ?? '') ?? 0.65;
    return LiveLyricsOptions(view['lyrics.live'] == '1' && !reducedMotion, preset,
        n.isFinite ? n.clamp(0.0, 1.0).toDouble() : 0.65,
        preset == 'custom' ? (view['lyrics.effects'] ?? effects.keys.join(',')).split(',').where(effects.containsKey).toSet() : defaults(preset), tuning: AdaptiveLyricsTuning.read(view),
        waveAmplitude: _number(view['lyrics.wave.amplitude'], 2, 0, 5),
        waveSmoothing: _number(view['lyrics.wave.smoothing'], 180, 60, 400));
  }
  bool has(String effect) => enabled && intensity > 0 && selected.contains(effect);

  /// Depth, duet, scrolling and pauses operate on the whole row. They do
  /// not need a word painter. Word motion can still use it without fluid fill.
  bool get usesWordPainter =>
      const ['fluid', 'glow', 'emphasis', 'scale', 'rhythm', 'adaptive'].any(has);
  String get signature => '$enabled/$preset/$intensity/${selected.join(",")}/${tuning.signature}/$waveAmplitude/$waveSmoothing';
  void write(Map<String, String> view) {
    view['lyrics.live'] = enabled ? '1' : '0';
    view['lyrics.preset'] = preset;
    view['lyrics.intensity'] = intensity.toString();
    view['lyrics.effects'] = selected.join(',');
    tuning.write(view);
    view['lyrics.wave.amplitude'] = waveAmplitude.toString();
    view['lyrics.wave.smoothing'] = waveSmoothing.toString();
  }
}

/// Playback-time motion. Amplitude changes depend on elapsed time, not frame count.
class LyricsMotion {
  static double smoothstep(double x) {
    final t = x.clamp(0.0, 1.0).toDouble();
    return t * t * (3 - 2 * t);
  }
  static double approach(double previous, double target, double deltaMs, double smoothingMs) {
    if (deltaMs <= 0) return previous;
    final tau = math.max(1.0, smoothingMs * (target > previous ? 0.65 : 1.35));
    return previous + (target - previous) * (1 - math.exp(-deltaMs / tau));
  }
  static double wordGate(double elapsedMs, double durationMs) {
    if (durationMs <= 0 || elapsedMs <= 0 || elapsedMs >= durationMs) return 0;
    final ramp = math.min(180.0, durationMs / 2);
    return smoothstep(elapsedMs / ramp) * smoothstep((durationMs - elapsedMs) / ramp);
  }
  // Fade from wholly dim at native start to wholly bright at native end.
  static double gradientEnd(double width, double softness, double progress) =>
      (width + softness) * progress.clamp(0.0, 1.0);
  static double gradientAlpha(double x, double width, double softness, double progress) {
    if (softness <= 0) return x < width * progress ? 1 : 0;
    return smoothstep((gradientEnd(width, softness, progress) - x) / softness);
  }
}

/// Continuous distance curve: far rows stay at the same maximum blur and
/// scale, never snap back to a sharp, larger text style.
class LyricsDepth {
  static double distance(int offset) => offset.abs().clamp(0, 4).toDouble();
  static double sigma(double distance, double intensity) {
    final d = distance.clamp(0.0, 4.0).toDouble();
    final strength = intensity.clamp(0.0, 1.0).toDouble();
    return (d <= 1 ? 0.8 * d : 0.8 + 0.7 * (d - 1)) * strength;
  }
  static double scale(double distance, double intensity) {
    final d = distance.clamp(0.0, 4.0).toDouble();
    final strength = intensity.clamp(0.0, 1.0).toDouble();
    return 1 - (d <= 1 ? 0.065 * d : 0.065 + 0.005 * (d - 1)) * strength;
  }
}

/// Damped spring response, normalized to land exactly at 1 without scrolling
/// past the target. Duration is supplied by the UI.
class LyricsSpringCurve extends Curve {
  final double stiffness;
  const LyricsSpringCurve([this.stiffness = 6]);
  @override
  double transformInternal(double t) {
    // Analytic critically damped spring, normalized at the endpoint.
    final v = 1 - (1 + stiffness * t) * math.exp(-stiffness * t);
    return (v / (1 - (1 + stiffness) * math.exp(-stiffness))).clamp(0.0, 1.0).toDouble();
  }
}
