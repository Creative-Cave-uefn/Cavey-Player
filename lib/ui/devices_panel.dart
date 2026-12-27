import 'package:flutter/material.dart';

import '../app.dart';
import '../core/audio_engine.dart';
import 'glass_popup.dart';
import 'theme.dart';

/// Кнопка «Где играет музыка»: колонки и наушники этого компьютера и другие устройства аккаунта
class DevicesButton extends StatelessWidget {
  final Color ink;
  const DevicesButton({super.key, required this.ink});

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: app.connect,
      builder: (context, _) {
        final active = app.connect.active;
        return IconButton(
          tooltip: active == null ? 'Устройства' : 'Играет на: ${active.name}',
          onPressed: () {
            app.connect.discover();
            showGlassPopover(context: context, width: 320, above: true, gap: 36, builder: (_) => _DevicesPanel(app));
          },
          icon: Icon(active?.kind == 'phone' ? Icons.smartphone_rounded : Icons.speaker_group_outlined, color: active == null ? ink : C.accent),
        );
      },
    );
  }
}

class _DevicesPanel extends StatelessWidget {
  final AppServices app;
  const _DevicesPanel(this.app);

  @override
  Widget build(BuildContext context) {
    final connect = app.connect;
    return ListenableBuilder(
      listenable: Listenable.merge([connect, AudioOutputs.list, AudioOutputs.selected]),
      builder: (context, _) {
        final active = connect.active;
        final outs = AudioOutputs.list.value;
        final chosen = outs.any((d) => d.$1 == AudioOutputs.selected.value) ? AudioOutputs.selected.value : 'auto';
        void pick(String name) {
          app.settings.view['audio.output'] = name;
          app.lib.saveSettings();
          AudioOutputs.select(name);
          if (connect.active != null) connect.playHere();
        }

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.6),
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                const _Title('Этот компьютер'),
                _Row(icon: Icons.computer_rounded, title: 'По умолчанию', subtitle: 'Как выбрано в Windows', on: active == null && chosen == 'auto', onTap: () => pick('auto')),
                for (final (name, label) in outs)
                  _Row(icon: _iconFor(label), title: label, on: active == null && chosen == name, onTap: () => pick(name)),
                const SizedBox(height: 6),
                const _Title('Другие устройства'),
                for (final d in connect.devices)
                  _Row(
                    icon: d.kind == 'phone' ? Icons.smartphone_rounded : Icons.computer_rounded,
                    title: d.name,
                    subtitle: d.id == active?.id ? 'Музыка играет здесь' : null,
                    on: d.id == active?.id,
                    onTap: () => connect.playOn(d.id),
                  ),
                if (connect.devices.isEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 4, 16, 6),
                    child: Text('Откройте Cavey на телефоне или другом компьютере с этим же аккаунтом', style: TextStyle(color: C.muted, fontSize: 12.5)),
                  ),
              ]),
            ),
          ),
        );
      },
    );
  }

  static IconData _iconFor(String label) {
    final l = label.toLowerCase();
    if (l.contains('науш') || l.contains('head') || l.contains('buds') || l.contains('airpods')) return Icons.headphones_rounded;
    if (l.contains('hdmi') || l.contains('display') || l.contains('monitor') || l.contains('nvidia')) return Icons.tv_rounded;
    return Icons.speaker_rounded;
  }
}

class _Title extends StatelessWidget {
  final String text;
  const _Title(this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        child: Text(text, style: const TextStyle(color: C.muted, fontSize: 12.5, fontWeight: FontWeight.w600)),
      );
}

class _Row extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool on;
  final VoidCallback onTap;
  const _Row({required this.icon, required this.title, this.subtitle, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: on ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Row(children: [
            Icon(icon, size: 20, color: on ? C.accent : C.text),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? C.accent : C.text, fontWeight: FontWeight.w600)),
                if (subtitle != null) Text(subtitle!, style: const TextStyle(color: C.muted, fontSize: 12)),
              ]),
            ),
            if (on) Icon(Icons.check_rounded, size: 18, color: C.accent),
          ]),
        ),
      );
}
