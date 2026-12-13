import 'dart:async';

import 'package:flutter/material.dart';

import '../theme.dart';
import 'engine.dart';
import 'glass.dart';
import 'palette.dart';
import 'states.dart';
import 'seed_gallery.dart';

/// Лаборатория «Живого света» (секретные настройки): ручная настройка материала, состояний, морфинга,
/// палитры и стекла. Пока выключатель «Лаборатория» выключен, ничего из этого не действует
class FieldsLabPanel extends StatefulWidget {
  const FieldsLabPanel({super.key});

  @override
  State<FieldsLabPanel> createState() => _FieldsLabPanelState();
}

class _FieldsLabPanelState extends State<FieldsLabPanel> {
  final lab = FieldsLab.instance;
  final engine = FieldsEngine.instance;
  Timer? _stats;

  @override
  void initState() {
    super.initState();
    // Счётчики кадров и текущее состояние — раз в полсекунды
    _stats = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _stats?.cancel();
    super.dispose();
  }

  void _set(VoidCallback f) {
    f();
    lab.changed();
    setState(() {});
  }

  Widget _chips<T>(String title, List<(T, String)> items, T selected, void Function(T) pick) => Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(width: 130, child: Text(title, style: const TextStyle(color: C.muted))),
          for (final (v, label) in items)
            ChoiceChip(label: Text(label), selected: v == selected, onSelected: (_) => _set(() => pick(v))),
        ],
      );

  Widget _slider(String title, double value, void Function(double) set, {double min = 0, double max = 2}) => Row(children: [
        SizedBox(width: 190, child: Text(title, style: const TextStyle(color: C.muted))),
        Expanded(
          child: Slider(value: value.clamp(min, max), min: min, max: max, onChanged: (v) => _set(() => set(v))),
        ),
        SizedBox(width: 44, child: Text(value.toStringAsFixed(2), style: const TextStyle(color: C.faint, fontSize: 12))),
      ]);

  Widget _toggle(String title, bool value, void Function(bool) set) => Row(children: [
        Expanded(child: Text(title, style: const TextStyle(color: C.muted))),
        Switch(value: value, onChanged: (v) => _set(() => set(v))),
      ]);

  @override
  Widget build(BuildContext context) {
    final pal = engine.paletteNow;
    final on = lab.enabled;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: EtchedGlass(
        material: GlassMaterial.modal,
        radius: 20,
        padding: const EdgeInsets.all(22),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.science_rounded, color: C.text),
            const SizedBox(width: 10),
            Expanded(child: Text('Лаборатория «Живого света»', style: display(22))),
            Switch(value: on, onChanged: (v) => _set(() => lab.enabled = v)),
          ]),
          const SizedBox(height: 6),
          Text(
            'Состояние: ${engine.kind.label}${engine.previousKind != null ? ' (было: ${engine.previousKind!.label})' : ''} · '
            'профиль ${engine.profile.label} · качество ${engine.quality.label}\n'
            'Кадров в секунду: ${engine.fps.toStringAsFixed(1)} · подготовка кадра ${engine.renderMs.toStringAsFixed(2)} мс · '
            'адаптивное уменьшение ×${engine.adaptiveDown.toStringAsFixed(2)} · звук: бас ${engine.bass.toStringAsFixed(2)}, середина ${engine.mid.toStringAsFixed(2)}, верх ${engine.high.toStringAsFixed(2)}',
            style: const TextStyle(color: C.faint, fontSize: 12.5, height: 1.45),
          ),
          if (engine.composition case final fingerprint?) ...[
            const SizedBox(height: 6),
            Text('Композиция (приближённая оценка): ${(fingerprint.coverage*100).round()}% площади · '
                '${fingerprint.components} связных областей', style: const TextStyle(color: C.faint, fontSize: 12)),
          ],
          const SizedBox(height: 12),
          // Палитра: семь ролей
          Row(children: [
            for (final (name, c) in [
              ('base', pal.base),
              ('shadow', pal.shadow),
              ('ambient', pal.ambient),
              ('primary', pal.primary),
              ('secondary', pal.secondary),
              ('highlight', pal.highlight),
              ('accent', pal.accent),
            ])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Column(children: [
                    Container(
                      height: 34,
                      decoration: BoxDecoration(
                        color: c.toColor(),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: C.line),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(name, style: const TextStyle(color: C.faint, fontSize: 11)),
                  ]),
                ),
              ),
          ]),
          if (on) ...[
            const SizedBox(height: 16),
            _chips<FieldKind?>('Состояние', [(null, 'Авто'), for (final k in FieldKind.values) (k, k.label)], lab.lockKind, (v) {
              lab.lockKind = v;
              if (v == null) lab.progress = null;
            }),
            if (lab.lockKind != null) ...[
              const SizedBox(height: 8),
              _chips<FieldKind?>('Цель морфинга', [(null, '—'), for (final k in FieldKind.values) (k, k.label)], lab.targetKind,
                  (v) => lab.targetKind = v),
              _toggle('Ручной прогресс перехода', lab.progress != null, (v) => lab.progress = v ? 0 : null),
              if (lab.progress != null) _slider('Прогресс', lab.progress!, (v) => lab.progress = v, max: 1),
            ],
            _toggle('Автоматический морфинг', lab.autoMorph, (v) => lab.autoMorph = v),
            _chips<int>('Диагностика', const [(0,'Материал'),(1,'Плотность'),(2,'Фокус'),(3,'Дисперсия'),(4,'Защита UI')], lab.viewMode, (v) => lab.viewMode = v),
            OutlinedButton.icon(
              icon: const Icon(Icons.grid_view_rounded),
              label: const Text('Галерея 16 композиций'),
              onPressed: () async {
                final result = await showDialog<(FieldKind,int)>(context: context,
                  builder: (_) => FieldsSeedGallery(engine: engine, startSeed: lab.seed));
                if (!mounted || result == null) return;
                _set(() {
                  lab.lockKind = result.$1;
                  lab.seed = result.$2;
                  lab.progress = null;
                  lab.targetKind = null;
                  lab.viewMode = 0;
                });
              },
            ),
            Row(children: [
              const SizedBox(width: 130, child: Text('Seed', style: TextStyle(color: C.muted))),
              IconButton(onPressed: () => _set(() => lab.seed--), icon: const Icon(Icons.remove_rounded)),
              Text('${lab.seed}', style: const TextStyle(color: C.text)),
              IconButton(onPressed: () => _set(() => lab.seed++), icon: const Icon(Icons.add_rounded)),
            ]),
            const SizedBox(height: 4),
            _chips<String>('Тестовая обложка', [('', 'Текущая'), for (final k in ArtworkInfo.samples.keys) (k, k)], lab.testPaletteName, (v) {
              lab.testPaletteName = v;
              lab.testPalette = v.isEmpty ? null : FieldPalette.fromArtwork(ArtworkInfo.samples[v]);
            }),
            const SizedBox(height: 8),
            _chips<FieldProfile?>('Профиль', [(null, 'По странице'), for (final p in FieldProfile.values) (p, p.label)], lab.profile,
                (v) => lab.profile = v),
            const Divider(height: 28, color: C.line),
            _slider('Плотность полей', lab.density, (v) => lab.density = v),
            _slider('Деформация', lab.warp, (v) => lab.warp = v),
            _slider('Экспозиция', lab.exposure, (v) => lab.exposure = v),
            _slider('Оптическое рассеивание', lab.diffusion, (v) => lab.diffusion = v),
            _slider('Спектральная дисперсия', lab.dispersion, (v) => lab.dispersion = v, max: 3),
            _slider('Зерно', lab.grain, (v) => lab.grain = v),
            _slider('Негативное пространство', lab.negative, (v) => lab.negative = v, max: 3),
            _toggle('Зерно фона', lab.grainOn, (v) => lab.grainOn = v),
            const Divider(height: 28, color: C.line),
            Text('Стекло', style: display(17)),
            const SizedBox(height: 6),
            _slider('Шероховатость', lab.glassRoughness, (v) => lab.glassRoughness = v),
            _slider('Преломление', lab.glassRefraction, (v) => lab.glassRefraction = v, max: 3),
            _slider('Рассеивание', lab.glassScatter, (v) => lab.glassScatter = v),
            _toggle('Зерно стекла', lab.glassGrainOn, (v) => lab.glassGrainOn = v),
            _toggle('Преломление стекла', lab.glassRefractionOn, (v) => lab.glassRefractionOn = v),
            _toggle('Рассеивание стекла', lab.glassScatterOn, (v) => lab.glassScatterOn = v),
            _toggle('Гладкое стекло (для сравнения)', lab.smoothGlass, (v) => lab.smoothGlass = v),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => _set(lab.reset),
                icon: const Icon(Icons.restart_alt_rounded),
                label: const Text('Сбросить всё'),
              ),
            ),
          ],
          const SizedBox(height: 16),
          // Образцы стекла: тот же фон под ними — видно разницу материалов
          const Text('Образцы стекла', style: TextStyle(color: C.muted)),
          const SizedBox(height: 8),
          Row(children: [
            for (final (name, m) in [
              ('Гладкое', GlassMaterial.player.smooth),
              ('Панель', GlassMaterial.sidebar),
              ('Плеер', GlassMaterial.player),
              ('Кнопки', GlassMaterial.control),
            ])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: SizedBox(
                    height: 70,
                    child: EtchedGlass(
                      material: m,
                      radius: 16,
                      child: Center(child: Text(name, style: const TextStyle(color: C.text, fontSize: 13))),
                    ),
                  ),
                ),
              ),
          ]),
        ]),
      ),
    );
  }
}
