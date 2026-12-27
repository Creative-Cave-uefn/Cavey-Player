import 'package:flutter/material.dart';

import '../core/cloud/vps_accounts.dart';
import '../core/drive.dart' show DriveException;
import 'theme.dart';

/// Пароль аккаунта Cavey: вход логином и паролем, без Google. Общее окно для ПК и телефона
Future<void> showCaveyPassword(BuildContext context, VpsAccountManager accounts) =>
    showDialog<void>(context: context, builder: (_) => _CaveyPassword(accounts));

class _CaveyPassword extends StatefulWidget {
  final VpsAccountManager accounts;
  const _CaveyPassword(this.accounts);
  @override
  State<_CaveyPassword> createState() => _CaveyPasswordState();
}

class _CaveyPasswordState extends State<_CaveyPassword> {
  final _old = TextEditingController(), _new = TextEditingController(), _again = TextEditingController();
  late final bool _had = widget.accounts.hasPassword;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _old.dispose();
    _new.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    if (_new.text.length < 12) return setState(() => _error = 'Пароль должен быть не короче 12 символов');
    if (_new.text != _again.text) return setState(() => _error = 'Пароли не совпадают');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.accounts.setPassword(_new.text, old: _had ? _old.text : null);
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).pop();
      messenger?.showSnackBar(const SnackBar(content: Text('Пароль сохранён')));
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is DriveException ? e.message : 'Не получилось сохранить пароль';
        });
      }
    }
  }

  Widget _field(TextEditingController c, String label, {bool last = false}) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          controller: c,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: InputDecoration(labelText: label),
          onSubmitted: last ? (_) => _save() : null,
        ),
      );

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(_had ? 'Сменить пароль' : 'Пароль Cavey'),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                'Ваш логин: ${widget.accounts.session?.user.username ?? ''}\n'
                '${_had ? 'На остальных устройствах нужно будет войти заново.' : 'С логином и паролем можно входить без Google.'} '
                'На новом устройстве понадобится ещё и ключ библиотеки.',
                style: const TextStyle(color: C.muted, height: 1.45),
              ),
              if (_had) _field(_old, 'Прежний пароль'),
              _field(_new, 'Новый пароль, от 12 символов'),
              _field(_again, 'Повторите пароль', last: true),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: const TextStyle(color: C.danger))),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(), child: const Text('Отмена')),
          FilledButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Сохраняю…' : 'Сохранить')),
        ],
      );
}
