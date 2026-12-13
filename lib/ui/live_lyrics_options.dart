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
  const LiveLyricsOptions(this.enabled, this.preset, this.intensity, this.selected, {this.tuning = const AdaptiveLyricsTuning()});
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
        preset == 'custom' ? (view['lyrics.effects'] ?? effects.keys.join(',')).split(',').where(effects.containsKey).toSet() : defaults(preset), tuning: AdaptiveLyricsTuning.read(view));
  }
  bool has(String effect) => enabled && intensity > 0 && selected.contains(effect);
  String get signature => '$enabled/$preset/$intensity/${selected.join(",")}/${tuning.signature}';
  void write(Map<String, String> view) {
    view['lyrics.live'] = enabled ? '1' : '0';
    view['lyrics.preset'] = preset;
    view['lyrics.intensity'] = intensity.toString();
    view['lyrics.effects'] = selected.join(',');
    tuning.write(view);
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
