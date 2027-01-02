import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../core/cloud/vps_accounts.dart';
import '../core/drive.dart' show DriveException;
import '../ui/theme.dart';
import 'mobile_kit.dart';

/// The gateway also checks the administrator role on every request.
bool canManageMobileInvites(VpsAccountManager accounts) =>
    accounts.ready && !accounts.signedOut && accounts.session?.user.isAdmin == true;

/// Full invitation links are returned only at creation; never persist or log them.
class MobileInvitesPanel extends StatefulWidget {
  const MobileInvitesPanel({super.key, required this.accounts});
  final VpsAccountManager accounts;

  @override
  State<MobileInvitesPanel> createState() => _MobileInvitesPanelState();
}

class _MobileInvitesPanelState extends State<MobileInvitesPanel> {
  late final _session = widget.accounts.session;
  List<VpsInviteInfo>? _items;
  bool _busy = false;
  String? _listError;
  String? _actionError;

  bool get _allowed =>
      identical(_session, widget.accounts.session) &&
      canManageMobileInvites(widget.accounts);

  @override
  void initState() {
    super.initState();
    _reload();
  }

  String _failure(Object error) {
    // Don't show raw request errors, URLs or any other secret material.
    if (error is DriveException) {
      if (error.status == 401) return 'Войдите в Cavey заново.';
      if (error.status == 403) return 'Нет прав на управление приглашениями.';
      if (error.offline || error.status >= 500) {
        return 'Нет связи со шлюзом Cavey. Проверьте интернет и повторите.';
      }
    }
    return 'Попробуйте ещё раз.';
  }

  void _start() {
    setState(() {
      _busy = true;
      _actionError = null;
    });
  }

  void _finish() {
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _read() async {
    if (!mounted || !_allowed) return;
    try {
      final result = await widget.accounts.listInvites();
      if (!mounted || !_allowed) return;
      final now = DateTime.now();
      final items = result.where((i) => i.expires.isAfter(now)).toList()
        ..sort((a, b) {
          final active = (b.usesLeft > 0 ? 1 : 0).compareTo(a.usesLeft > 0 ? 1 : 0);
          return active != 0 ? active : b.expires.compareTo(a.expires);
        });
      setState(() {
        _items = items;
        _listError = null;
      });
    } catch (e) {
      if (mounted) setState(() => _listError = 'Не удалось загрузить список. ${_failure(e)}');
    }
  }

  Future<void> _reload() async {
    if (_busy || !_allowed) return;
    _start();
    try {
      await _read();
    } finally {
      _finish();
    }
  }

  Future<void> _create() async {
    if (_busy || !_allowed) return;
    _start();
    try {
      final options = await showDialog<_InviteOptions>(
        context: context,
        builder: (_) => const _InviteOptionsDialog(),
      );
      if (!mounted || !_allowed || options == null) return;
      final invite = await widget.accounts.createInvite(
        uses: options.uses, days: options.days,
        email: options.email.isEmpty ? null : options.email,
      );
      if (!mounted || !_allowed) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _CreatedInviteDialog(
          link: invite.link,
          canCopy: () => mounted && _allowed,
        ),
      );
      if (mounted && _allowed) await _read();
    } catch (e) {
      if (mounted) setState(() => _actionError = 'Не удалось создать приглашение. ${_failure(e)}');
    } finally {
      _finish();
    }
  }

  Future<void> _revoke(VpsInviteInfo item) async {
    if (_busy || !_allowed) return;
    _start();
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Отозвать приглашение?'),
          content: const Text(
            'По этой ссылке больше нельзя будет зарегистрировать новый аккаунт. '
            'Уже подключённые участники сохранят доступ, а ключ библиотеки не изменится.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Отозвать')),
          ],
        ),
      );
      if (!mounted || !_allowed || confirmed != true) return;
      await widget.accounts.revokeInvite(item.id);
      if (!mounted || !_allowed) return;
      // Preserve the successful change even if the subsequent refresh fails.
      setState(() => _items?.removeWhere((i) => i.id == item.id));
      await _read();
    } catch (e) {
      if (mounted) setState(() => _actionError = 'Не удалось отозвать приглашение. ${_failure(e)}');
    } finally {
      _finish();
    }
  }

  String _expiry(DateTime time) {
    final t = time.toLocal();
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${pad(t.day)}.${pad(t.month)}.${t.year}, ${pad(t.hour)}:${pad(t.minute)}';
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.accounts,
    builder: (_, __) {
      if (!_allowed) {
        return const Padding(
          padding: EdgeInsets.all(20),
          child: Text('Приглашения доступны только владельцу и модераторам, вошедшим в Cavey.'),
        );
      }
      final items = _items;
      final active = items?.where((i) => i.usesLeft > 0).length ?? 0;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        KitGroup(
          glass: true,
          footer: 'Ссылка содержит ключ библиотеки. Отправляйте её только тем, кого хотите пригласить.',
          children: [
            KitRow(
              title: 'Создать приглашение',
              subtitle: 'Срок действия, число использований и получатель',
              leading: Icon(Icons.person_add_alt_rounded, color: C.accent),
              onTap: _busy ? null : _create,
            ),
          ],
        ),
        if (_busy)
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: LinearProgressIndicator(),
          ),
        if (_actionError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: Text(_actionError!, style: const TextStyle(color: C.danger)),
          ),
        KitSection(
          items == null ? 'Приглашения' : 'Действующие: $active',
          action: 'Обновить',
          onAction: _busy ? null : _reload,
        ),
        if (_listError != null)
          KitGroup(glass: true, children: [
            KitRow(title: _listError!, leading: const Icon(Icons.error_outline, color: C.danger),
              onTap: _busy ? null : _reload, chevron: false),
          ]),
        if (items == null && _listError == null)
          const Padding(
            padding: EdgeInsets.all(20),
            child: Text('Загружаем приглашения…', style: TextStyle(color: C.muted)),
          )
        else if (items != null && items.isEmpty && _listError == null)
          const KitGroup(glass: true, children: [
            KitRow(title: 'Нет действующих приглашений',
              subtitle: 'Создайте новую ссылку, чтобы пригласить друзей.',
              leading: Icon(Icons.link_off_rounded, color: C.muted)),
          ])
        else if (items != null && items.isNotEmpty)
          KitGroup(
            glass: true,
            footer: 'Старые ссылки нельзя восстановить из списка. Если ссылка потеряна, создайте новую.',
            children: [
              for (final item in items)
                KitRow(
                  key: ValueKey(item.id),
                  leading: const Icon(Icons.link_rounded, color: C.muted),
                  title: item.email.isEmpty ? 'Приглашение' : item.email,
                  subtitle: '${item.usesLeft > 0 ? 'Осталось использований: ${item.usesLeft}' : 'Использовано'}\n'
                      'До ${_expiry(item.expires)} · ${item.id}',
                  chevron: false,
                  trailing: IconButton(
                    tooltip: 'Отозвать приглашение',
                    icon: const Icon(Icons.link_off_rounded, color: C.danger),
                    onPressed: _busy ? null : () => _revoke(item),
                  ),
                ),
            ],
          ),
        const SizedBox(height: 24),
      ]);
    },
  );
}

class _InviteOptions {
  const _InviteOptions(this.uses, this.days, this.email);
  final int uses, days;
  final String email;
}

class _InviteOptionsDialog extends StatefulWidget {
  const _InviteOptionsDialog();

  @override
  State<_InviteOptionsDialog> createState() => _InviteOptionsDialogState();
}

class _InviteOptionsDialogState extends State<_InviteOptionsDialog> {
  final _form = GlobalKey<FormState>();
  int _uses = 20, _days = 14;
  String _email = '';

  Widget _number(String value, String label, int max, ValueChanged<int> save) => TextFormField(
    initialValue: value,
    decoration: InputDecoration(labelText: label, helperText: 'От 1 до $max'),
    keyboardType: TextInputType.number,
    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
    validator: (value) {
      final n = int.tryParse(value ?? '');
      return n == null || n < 1 || n > max ? 'Укажите число от 1 до $max' : null;
    },
    onSaved: (value) => save(int.parse(value!)),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Новое приглашение'),
    scrollable: true,
    content: Form(
      key: _form,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        _number('20', 'Количество использований', 200, (n) => _uses = n),
        const SizedBox(height: 12),
        _number('14', 'Срок действия (дней)', 90, (n) => _days = n),
        const SizedBox(height: 12),
        TextFormField(
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          decoration: const InputDecoration(labelText: 'Почта Google (необязательно)'),
          validator: (value) {
            final email = (value ?? '').trim();
            return email.isNotEmpty &&
                (email.length > 254 || !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email))
                ? 'Укажите корректную почту' : null;
          },
          onSaved: (value) => _email = (value ?? '').trim().toLowerCase(),
        ),
        const SizedBox(height: 8),
        const Text('Если указать почту, приглашение сможет принять только этот аккаунт Google. '
          'Оставьте поле пустым для регистрации по логину и паролю.',
          style: TextStyle(color: C.muted, fontSize: 13)),
      ]),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
      FilledButton(
        onPressed: () {
          final form = _form.currentState!;
          if (!form.validate()) return;
          form.save();
          Navigator.pop(context, _InviteOptions(_uses, _days, _email));
        },
        child: const Text('Создать'),
      ),
    ],
  );
}

class _CreatedInviteDialog extends StatefulWidget {
  const _CreatedInviteDialog({required this.link, required this.canCopy});
  final String link;
  final bool Function() canCopy;

  @override
  State<_CreatedInviteDialog> createState() => _CreatedInviteDialogState();
}

class _CreatedInviteDialogState extends State<_CreatedInviteDialog> {
  bool _working = false;
  bool _copied = false;
  String? _error;

  Future<void> _copy() async {
    if (_working) return;
    if (!widget.canCopy()) {
      setState(() => _error = 'Войдите в Cavey заново.');
      return;
    }
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await Clipboard.setData(ClipboardData(text: widget.link));
      if (mounted) setState(() => _copied = true);
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось скопировать ссылку.');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Ссылка-приглашение'),
    scrollable: true,
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      const Text('Ссылка создана. Сохраните или отправьте её сейчас: позже её нельзя будет скопировать из списка.',
        style: TextStyle(color: C.muted)),
      const SizedBox(height: 16),
      Center(
        child: SizedBox(
          width: 220,
          height: 220,
          child: Container(
            color: Colors.white,
            padding: const EdgeInsets.all(10),
            child: QrImageView(
              data: widget.link,
              size: 200,
              errorCorrectionLevel: QrErrorCorrectLevel.M,
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      SizedBox(width: double.infinity, child: FilledButton.icon(
        onPressed: _working ? null : _copy,
        icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded),
        label: Text(_copied ? 'Скопировано' : 'Скопировать ссылку'),
      )),
      const Text('Вставьте скопированную ссылку в личное сообщение.',
        style: TextStyle(color: C.muted, fontSize: 13)),
      const SizedBox(height: 8),
      if (_error != null) Text(_error!, style: const TextStyle(color: C.danger)),
      const Text('Не публикуйте ссылку и QR-код открыто.',
        style: TextStyle(color: C.faint, fontSize: 12)),
    ]),
    actions: [
      TextButton(
        onPressed: _working ? null : () => Navigator.pop(context),
        child: const Text('Готово'),
      ),
    ],
  );
}
