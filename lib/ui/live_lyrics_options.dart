import 'package:flutter/material.dart';

/// Local desktop settings, independent from lyric parsing and active lines.
class LiveLyricsOptions {
  static const presets = ['classic', 'fluid', 'cavey', 'cinema', 'pulse', 'custom'];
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
  };
  final bool enabled;
  final String preset;
  final double intensity;
  final Set<String> selected;
  const LiveLyricsOptions(this.enabled, this.preset, this.intensity, this.selected);
  static Set<String> defaults(String preset) => switch (preset) {
    'classic' => {'duet'},
    'fluid' => {'fluid', 'spring', 'duet'},
    'cinema' => {'fluid', 'glow', 'depth', 'spring', 'breaks', 'duet'},
    'pulse' => {'fluid', 'glow', 'emphasis', 'scale', 'rhythm', 'spring', 'duet'},
    _ => effects.keys.toSet(),
  };
  factory LiveLyricsOptions.read(Map<String, String> view, {bool reducedMotion = false}) {
    final raw = view['lyrics.preset'] ?? 'cavey';
    final preset = presets.contains(raw) ? raw : 'cavey';
    final n = double.tryParse(view['lyrics.intensity'] ?? '') ?? 0.65;
    return LiveLyricsOptions(view['lyrics.live'] == '1' && !reducedMotion, preset,
        n.isFinite ? n.clamp(0.0, 1.0).toDouble() : 0.65,
        preset == 'custom' ? (view['lyrics.effects'] ?? effects.keys.join(',')).split(',').where(effects.containsKey).toSet() : defaults(preset));
  }
  bool has(String effect) => enabled && intensity > 0 && selected.contains(effect);
  String get signature => '$enabled/$preset/$intensity/${selected.join(",")}';
  void write(Map<String, String> view) {
    view['lyrics.live'] = enabled ? '1' : '0';
    view['lyrics.preset'] = preset;
    view['lyrics.intensity'] = intensity.toString();
    view['lyrics.effects'] = selected.join(',');
  }
}

/// Damped spring response, normalized to land exactly at 1 without scrolling
/// past the target. Duration is supplied by the UI.
class LyricsSpringCurve extends Curve {
  const LyricsSpringCurve();
  @override
  double transformInternal(double t) {
    // Smooth critically damped response: approximate e^-6t with a stable
    // polynomial, then normalize the endpoint.
    final v = 1 - (1 + 6 * t) / (1 + 6 * t + 18 * t * t + 36 * t * t * t + 54 * t * t * t * t);
    return (v / (1 - 7 / 115)).clamp(0.0, 1.0).toDouble();
  }
}
