import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app.dart';
import '../core/cloud/vps_accounts.dart';
import 'accounts_view.dart' show HintHeading;
import 'glass_popup.dart';
import 'theme.dart';
import 'widgets.dart';

/// Блок «Аккаунт» в настройках для режима сервера Cavey
List<Widget> vpsAccountBlock(BuildContext context, AppServices app) {
  final accounts = app.accounts as VpsAccountManager;
  final user = accounts.session?.user;
  return [
    const HintHeading('Аккаунт', 'Библиотека лежит на вашем сервере Cavey в зашифрованном виде. '
        'Ключ шифрования хранится только на ваших устройствах.'),
    const SizedBox(height: 24),
    if (user != null)
      Row(children: [
        Avatar(email: user.identity, name: user.name, size: 40),
        const SizedBox(width: 16),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(user.name.isNotEmpty ? user.name : user.username, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            const SizedBox(height: 3),
            Text('${user.identity} · ${app.settings.vpsServer}', style: const TextStyle(color: C.muted, fontSize: 13)),
          ]),
        ),
      ]),
    if (accounts.signedOut)
      const Padding(
        padding: EdgeInsets.only(top: 12),
        child: Text('Сервер завершил вход на этом устройстве. Выйдите и войдите снова.', style: TextStyle(color: C.danger)),
      ),
    const SizedBox(height: 22),
    Wrap(spacing: 12, runSpacing: 12, children: [
      if (user != null && user.isAdmin)
        FilledButton.icon(
          onPressed: () => _showInvite(context, accounts),
          icon: const Icon(Icons.person_add_alt_rounded, size: 18),
          label: const Text('Пригласить друзей'),
        ),
      OutlinedButton.icon(
        onPressed: () => _showPairing(context, accounts),
        icon: const Icon(Icons.qr_code_2_rounded, size: 18),
        label: const Text('Подключить ещё устройство'),
      ),
      TextButton(
        onPressed: () async {
          final ok = await confirm(context,
              title: 'Выйти на этом устройстве?',
              text: 'Чтобы войти снова, понадобится ключ библиотеки или код с другого устройства. Музыка на сервере не удаляется.',
              action: 'Выйти');
          if (ok && user != null) await accounts.remove(user.identity);
        },
        child: const Text('Выйти'),
      ),
    ]),
    if (user != null && user.isAdmin) ...[
      const SizedBox(height: 22),
      _Invites(accounts: accounts),
    ],
  ];
}

/// Действующие ссылки-приглашения: сколько входов осталось, до какого числа, отозвать
class _Invites extends StatefulWidget {
  const _Invites({required this.accounts});
  final VpsAccountManager accounts;
  @override
  State<_Invites> createState() => _InvitesState();
}

class _InvitesState extends State<_Invites> {
  late Future<List<VpsInviteInfo>> _list = widget.accounts.listInvites();

  void _reload() => setState(() => _list = widget.accounts.listInvites());

  @override
  Widget build(BuildContext context) => FutureBuilder<List<VpsInviteInfo>>(
        future: _list,
        builder: (context, snap) {
          final items = snap.data ?? const <VpsInviteInfo>[];
          if (items.isEmpty) return const SizedBox.shrink();
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Действующие приглашения', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            for (final i in items)
              Row(children: [
                Expanded(
                  child: Text(
                    '${i.email.isNotEmpty ? '${i.email} · ' : ''}осталось входов: ${i.usesLeft} · до ${i.expires.day}.${i.expires.month.toString().padLeft(2, '0')}',
                    style: const TextStyle(color: C.muted, fontSize: 13),
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    await widget.accounts.revokeInvite(i.id);
                    _reload();
                  },
                  child: const Text('Отозвать'),
                ),
              ]),
          ]);
        },
      );
}

Future<void> _showInvite(BuildContext context, VpsAccountManager accounts) async {
  final VpsInvite inv;
  try {
    inv = await accounts.createInvite();
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не получилось создать приглашение: $e')));
    return;
  }
  if (!context.mounted) return;
  final link = inv.link;
  await showGlassDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Ссылка-приглашение'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text(
            'Отправьте ссылку друзьям в личные сообщения. Действует 14 дней, до 20 входов. '
            'Старые участники по ней просто входят, новые получают аккаунт. '
            'В ссылке ключ библиотеки — не публикуйте её открыто. Отозвать можно в настройках.',
            style: TextStyle(color: C.muted, height: 1.45),
          ),
          const SizedBox(height: 16),
          Center(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(data: link, size: 240, errorCorrectionLevel: QrErrorCorrectLevel.M),
            ),
          ),
        ]),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: link));
            if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Ссылка скопирована')));
          },
          child: const Text('Скопировать ссылку'),
        ),
        FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Готово')),
      ],
    ),
  );
}

Future<void> _showPairing(BuildContext context, VpsAccountManager accounts) async {
  final VpsPairing pairing;
  try {
    pairing = await accounts.createPairing();
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не получилось создать код: $e')));
    return;
  }
  if (!context.mounted) return;
  final code = pairing.encode();
  await showGlassDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Подключить ещё устройство'),
      content: SizedBox(
        width: 360,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text(
            'Отсканируйте QR телефоном или скопируйте код на другой компьютер. Код действует 10 минут и один раз. '
            'В нём ключ библиотеки — не пересылайте его чужим.',
            style: TextStyle(color: C.muted, height: 1.45),
          ),
          const SizedBox(height: 16),
          Center(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(data: code, size: 240, errorCorrectionLevel: QrErrorCorrectLevel.M),
            ),
          ),
        ]),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: code));
            if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Код скопирован')));
          },
          child: const Text('Скопировать код'),
        ),
        FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Готово')),
      ],
    ),
  );
}
