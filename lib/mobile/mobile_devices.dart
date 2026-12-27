import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../mobile_main.dart';
import '../ui/theme.dart';

/// «Где играет музыка»: выход звука этого телефона и другие устройства аккаунта
Future<void> showDevices(BuildContext context, MobileServices services, {required String output, required bool external}) {
  final connect = services.connect;
  connect.discover();
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF1B1E31),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    builder: (ctx) => ListenableBuilder(
      listenable: connect,
      builder: (ctx, _) {
        final active = connect.active;
        Widget item(IconData icon, String title, {String? subtitle, bool on = false, required VoidCallback onTap}) => ListTile(
              leading: Icon(icon, color: on ? C.accent : C.text),
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, color: on ? C.accent : C.text, fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
              subtitle: subtitle == null ? null : Text(subtitle, style: const TextStyle(color: C.muted, fontSize: 13)),
              trailing: on ? Icon(Icons.check_rounded, color: C.accent) : null,
              onTap: () {
                HapticFeedback.selectionClick();
                onTap();
              },
            );
        Widget title(String text) => Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
              child: Text(text, style: const TextStyle(color: C.muted, fontSize: 13, fontWeight: FontWeight.w600)),
            );
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.75),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const SizedBox(height: 10),
                Center(child: Container(width: 40, height: 5, decoration: BoxDecoration(color: const Color(0x59FFFFFF), borderRadius: BorderRadius.circular(3)))),
                Padding(padding: const EdgeInsets.fromLTRB(20, 14, 20, 0), child: Text('Где играет музыка', style: display(20, weight: FontWeight.w700))),
                title('Этот телефон'),
                item(external ? Icons.headphones_rounded : Icons.smartphone_rounded, external ? output : 'Динамик телефона', on: active == null, onTap: () {
                  if (active != null) connect.playHere();
                }),
                item(Icons.bluetooth_audio_rounded, 'Наушники и колонки', subtitle: 'Выбрать в системном окне', onTap: () {
                  if (active != null) connect.playHere();
                  _systemOutputs();
                }),
                title('Другие устройства'),
                for (final d in connect.devices)
                  item(d.kind == 'phone' ? Icons.smartphone_rounded : Icons.computer_rounded, d.name,
                      subtitle: d.id == active?.id ? 'Музыка играет здесь' : null, on: d.id == active?.id, onTap: () => connect.playOn(d.id)),
                if (connect.devices.isEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text('Откройте Cavey на компьютере с этим же аккаунтом', style: TextStyle(color: C.muted, fontSize: 14)),
                  ),
                const SizedBox(height: 12),
              ]),
            ),
          ),
        );
      },
    ),
  );
}

Future<void> _systemOutputs() async {
  try {
    await const MethodChannel('cavey/output').invokeMethod<bool>('show');
  } catch (_) {}
}
