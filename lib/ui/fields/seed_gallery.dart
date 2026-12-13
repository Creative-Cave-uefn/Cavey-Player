import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'engine.dart';
import 'states.dart';

/// On-demand, bounded low-resolution samples of the real material shader.
/// Never retains images beyond the dialog; one sample per frame.
class FieldsSeedGallery extends StatefulWidget {
  const FieldsSeedGallery({super.key, required this.engine, required this.startSeed});
  final FieldsEngine engine;
  final int startSeed;

  @override
  State<FieldsSeedGallery> createState() => _FieldsSeedGalleryState();
}

class _FieldsSeedGalleryState extends State<FieldsSeedGallery> {
  static const count = 16;
  final _images = <ui.Image>[];
  String? _error;

  FieldKind _family(int index) => FieldKind.values[index % FieldKind.values.length];
  int _seed(int index) => widget.startSeed + index;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _generate(); });
  }

  Future<void> _generate() async {
    final program = FieldsEngine.program;
    if (program == null) {
      setState(() => _error = 'Шейдер ещё не загружен. Включите «Живой свет» и откройте галерею снова.');
      return;
    }
    final preview = widget.engine.createPreviewEngine();
    try {
      for (var i = 0; i < count; i++) {
        await SchedulerBinding.instance.endOfFrame;
        if (!mounted) break;
        final img = preview.renderSeedPreview(program, _family(i), _seed(i), 256, 144);
        setState(() => _images.add(img));
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Ошибка предпросмотра: $e');
    } finally {
      preview.releaseVisualResources();
      preview.frame.dispose();
      preview.appearance.dispose();
      preview.musicReaction.dispose();
      preview.glassOptics.dispose();
    }
  }

  @override
  void dispose() {
    for (final img in _images) { img.dispose(); }
    _images.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return AlertDialog(
      title: Text('Галерея композиций · ${_images.length}/$count'),
      content: SizedBox(
        width: math.min(1000.0, size.width * .83),
        height: math.min(640.0, size.height * .69),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Шейдер без зерна, в 256×144. Нажмите на образец для ручной фиксации в лаборатории.'),
          const SizedBox(height: 8),
          if (_images.length < count && _error == null)
            LinearProgressIndicator(value: _images.length / count),
          if (_error != null) Text(_error!),
          Expanded(child: GridView.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: size.width >= 950 ? 4 : 2,
              mainAxisSpacing: 8, crossAxisSpacing: 8, childAspectRatio: 1.40,
            ),
            itemCount: _images.length,
            itemBuilder: (context, i) => InkWell(
              onTap: () => Navigator.pop(context, (_family(i), _seed(i))),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: RawImage(image: _images[i], fit: BoxFit.contain),
                )),
                Row(children: [
                  Expanded(child: Text('${_family(i).label} · ${_seed(i)}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))),
                  IconButton(
                    tooltip: 'Копировать семейство и seed',
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Clipboard.setData(ClipboardData(text: '${_family(i).name}:${_seed(i)}')),
                  ),
                ]),
              ]),
            ),
          )),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть'))],
    );
  }
}
