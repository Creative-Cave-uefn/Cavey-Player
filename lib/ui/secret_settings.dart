import 'package:flutter/material.dart';

import '../app.dart';
import 'fields/lab_panel.dart';
import 'theme.dart';
import 'wrapped_view.dart';

/// Секретные настройки: открываются, если пять раз быстро нажать на шестерёнку в шапке окна
class SecretSettingsPage extends StatelessWidget {
  const SecretSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: app.lib,
      builder: (context, _) {
        final on = wrappedFlag(app);
        return ListView(
          padding: const EdgeInsets.fromLTRB(36, 18, 36, 40),
          children: [
            Row(children: [
              Text('Секретные настройки', style: display(36, weight: FontWeight.w700)),
              const SizedBox(width: 12),
              const Icon(Icons.lock_open_rounded, color: C.muted),
            ]),
            const SizedBox(height: 6),
            const Text('Это тайная комната. Никому не говори.', style: TextStyle(color: C.muted, fontSize: 14)),
            const SizedBox(height: 32),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0x556D2CFF), Color(0x33FFC93C)],
                  ),
                  border: Border.all(color: C.line),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    const Icon(Icons.auto_awesome_rounded, color: Color(0xFFFFD23F)),
                    const SizedBox(width: 10),
                    Expanded(child: Text('Cavey Wrapped $kWrappedYear', style: display(22))),
                    Switch(
                      value: on,
                      onChanged: (v) {
                        app.settings.view[kWrappedFlag] = v ? '1' : '0';
                        app.lib.viewChanged();
                      },
                    ),
                  ]),
                  const SizedBox(height: 10),
                  const Text(
                    'Итоги года в стиле Spotify Wrapped: минуты, треки и исполнители года, чек прослушиваний, '
                    'пак карточек, Sound Status и твой двойник по вкусу из компании. Считается только по этому компьютеру и твоим прослушиваниям.',
                    style: TextStyle(color: C.muted, fontSize: 14, height: 1.4),
                  ),
                  const SizedBox(height: 18),
                  Row(children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: const Color(0xFFFFD23F), foregroundColor: const Color(0xFF1A1400)),
                      onPressed: () {
                        if (!on) {
                          app.settings.view[kWrappedFlag] = '1';
                          app.lib.viewChanged();
                        }
                        openWrapped(context);
                      },
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(on ? 'Открыть Wrapped' : 'Активировать и открыть'),
                    ),
                    const SizedBox(width: 14),
                    if (on)
                      const Flexible(
                        child: Text('Пункт «Wrapped 2026» появился в боковой панели', style: TextStyle(color: C.faint, fontSize: 13)),
                      ),
                  ]),
                ]),
              ),
            ),
            const SizedBox(height: 24),
            const Align(alignment: Alignment.centerLeft, child: FieldsLabPanel()),
          ],
        );
      },
    );
  }
}
