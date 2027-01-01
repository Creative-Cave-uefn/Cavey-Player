// The invitation fragment is read locally. Existing users do not redeem it again.

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../core/drive.dart' show DriveException;

import '../core/cloud/vps_accounts.dart';
import '../core/cloud/vps_session.dart';
import '../mobile_main.dart';
import 'mobile_home.dart' show MobileShell;
import '../ui/theme.dart';

class VpsLogin extends StatefulWidget {
  const VpsLogin({super.key, required this.services});
  final MobileServices services;
  @override
  State<VpsLogin> createState() => _VpsLoginState();
}

class _VpsLoginState extends State<VpsLogin> {
  bool _busy = false;
  bool _manual = true;
  bool _advanced = false;
  String? _error;
  final _server = TextEditingController();
  final _login = TextEditingController();
  final _password = TextEditingController();
  final _key = TextEditingController();
  final _code = TextEditingController();
  final _invite = TextEditingController();
  final _name = TextEditingController();
  bool _noGoogle = false;

  VpsAccountManager get _accounts =>
      widget.services.accounts as VpsAccountManager;

  @override
  void initState() {
    super.initState();
    _server.text = widget.services.settings.vpsServer;
    _login.text = _accounts.session?.user.username ?? '';
  }

  @override
  void dispose() {
    for (final c in [_server, _login, _password, _key, _code, _invite, _name]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
      await widget.services.library.saveSettings();
    } catch (e) {
      if (mounted)
        setState(() => _error = e is FormatException ? e.message : '$e');
    } finally {
      if (mounted) {
        _password.clear();
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _pair(String text) => _run(() async {
        final p = VpsPairing.decode(text);
        if (p == null) throw const FormatException('Это не код привязки Cavey');
        widget.services.settings.vpsServer = p.server;
        await _accounts.signInPairing(p);
      });

  Future<void> _scan() async {
    final text = await Navigator.of(context)
        .push<String>(MaterialPageRoute(builder: (_) => const _Scanner()));
    if (!mounted || text == null) return;
    if (VpsInvite.parse(text) != null) {
      if (_manual) {
        setState(() => _key.text = text);
        return;
      }
      setState(() => _invite.text = text);
      return;
    }
    await _pair(text);
  }

  /// Вход по ссылке-приглашению: Google или новый логин с паролем
  Future<void> _join() => _run(() async {
        final inv = VpsInvite.parse(_invite.text);
        if (inv == null)
          throw const FormatException(
              'Это не ссылка-приглашение Cavey. Скопируйте её целиком');
        widget.services.settings.vpsServer = inv.server;
        if (_noGoogle) {
          await _accounts.registerInvite(
              inv, _login.text.trim(), _password.text, _name.text.trim());
        } else {
          await _accounts.signInGoogleInvite(inv);
        }
      });

  String _keyHex() {
    final raw = _key.text.trim();
    final server = _server.text.trim();
    return mobileLibraryKey(raw, server,
        saved: server == widget.services.settings.vpsServer
            ? _accounts.savedKey
            : null);
  }

  Future<void> _withKey(bool google) => _run(() async {
        final server = _server.text.trim();
        if (!google && (_login.text.trim().isEmpty || _password.text.isEmpty)) {
          throw const FormatException('Введите логин и пароль Cavey.');
        }
        VpsSession.normalizeServer(server);
        final key = _keyHex();
        if (google) {
          await _accounts.signInGoogleBrowser(server, key);
        } else {
          await _accounts.signInPassword(
              server, _login.text.trim(), _password.text, key);
        }
        widget.services.settings.vpsServer = server;
      });

  Widget _field(TextEditingController c, String label, {bool secret = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(
            controller: c,
            obscureText: secret,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: !secret,
            textInputAction: TextInputAction.next,
            autofillHints: c == _login
                ? const [AutofillHints.username]
                : c == _password
                    ? const [AutofillHints.password]
                    : null,
            decoration: InputDecoration(labelText: label)),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: ClipRRect(
                          borderRadius: BorderRadius.circular(26),
                          child: Image.asset('assets/logo.png',
                              width: 104, height: 104)),
                    ),
                    const SizedBox(height: 22),
                    Center(child: Text('Cavey', style: brand(34))),
                    const SizedBox(height: 8),
                    const Text('Общая музыка, зашифрована ключом библиотеки',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: C.muted)),
                    const SizedBox(height: 28),
                    if (_manual) ...[
                      _field(_login, 'Логин Cavey'),
                      _field(_password, 'Пароль', secret: true),
                      if (_accounts.savedKey == null ||
                          _advanced ||
                          _key.text.isNotEmpty ||
                          _server.text.isEmpty)
                        _field(_key, 'Ссылка-приглашение или ключ',
                            secret: true),
                      Text(
                          _accounts.savedKey == null
                              ? 'На новом телефоне вставьте исходное приглашение Cavey целиком. Оно содержит ключ для расшифровки музыки.'
                              : 'Ключ библиотеки сохранён на телефоне.',
                          style: const TextStyle(color: C.muted, fontSize: 13)),
                      if (_server.text.isEmpty || _advanced)
                        _field(_server, 'Адрес шлюза Cavey'),
                      const SizedBox(height: 16),
                      FilledButton(
                          onPressed: _busy ? null : () => _withKey(false),
                          child: Text(_busy ? 'Входим…' : 'Войти в Cavey')),
                      TextButton(
                          onPressed: _busy ? null : () => _withKey(true),
                          child: const Text('Войти через Google')),
                    ] else ...[
                      _field(_invite, 'Ссылка-приглашение', secret: true),
                      if (_noGoogle) ...[
                        _field(_login, 'Придумайте логин'),
                        _field(_name, 'Имя в Cavey'),
                        _field(_password, 'Пароль (от 12 символов)',
                            secret: true),
                      ],
                      FilledButton(
                          onPressed: _busy ? null : _join,
                          child: Text(_noGoogle
                              ? 'Создать аккаунт'
                              : 'Принять приглашение через Google')),
                      TextButton(
                          onPressed: _busy
                              ? null
                              : () => setState(() => _noGoogle = !_noGoogle),
                          child: Text(_noGoogle
                              ? 'Использовать Google'
                              : 'Создать логин и пароль')),
                    ],
                    OutlinedButton.icon(
                        onPressed: _busy ? null : _scan,
                        icon: const Icon(Icons.qr_code_scanner_rounded),
                        label: const Text('Сканировать QR')),
                    if (_manual)
                      const Text(
                          'На другом телефоне откройте «Настройки» → «Аккаунт» → «Подключить ещё устройство».',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: C.faint, fontSize: 12)),
                    TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(() {
                                  _manual = !_manual;
                                  _password.clear();
                                  _error = null;
                                }),
                        child: Text(_manual
                            ? 'Создать аккаунт по приглашению'
                            : 'У меня уже есть аккаунт')),
                    if (_manual) ...[
                      TextButton(
                          onPressed: _busy
                              ? null
                              : () => setState(() => _advanced = !_advanced),
                          child: Text(_advanced
                              ? 'Скрыть дополнительные поля'
                              : 'Другой ключ, шлюз или код привязки')),
                      if (_advanced) ...[
                        _field(_code, 'Код привязки', secret: true),
                        OutlinedButton(
                            onPressed: _busy ? null : () => _pair(_code.text),
                            child: const Text('Войти по коду')),
                      ],
                    ],
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: SelectableText(_error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: C.danger)),
                      ),
                  ]),
            ),
          ),
        ),
      );
}

String mobileLibraryKey(String input, String server, {String? saved}) {
  final raw = input.trim();
  if (raw.isEmpty && saved != null) return saved;
  final invite = VpsInvite.parse(raw);
  final pair = VpsPairing.decode(raw);
  final origin = invite?.server ?? pair?.server;
  if (origin != null &&
      VpsSession.normalizeServer(origin) !=
          VpsSession.normalizeServer(server)) {
    throw const FormatException('Приглашение относится к другому шлюзу Cavey.');
  }
  final key = (invite?.key ?? pair?.key ?? raw)
      .toLowerCase()
      .replaceAll(RegExp(r'\s'), '');
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) {
    throw const FormatException(
        'Вставьте полную ссылку-приглашение Cavey или ключ из 64 символов.');
  }
  return key;
}

Future<void> showMobilePairing(
    BuildContext context, VpsAccountManager accounts) async {
  try {
    final pairing = await accounts.createPairing();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Подключить ещё устройство'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(data: pairing.encode(), size: 260)),
          const SizedBox(height: 12),
          const Text(
              'Сканируйте код со своего второго устройства. Он одноразовый и содержит ключ библиотеки. Никому его не отправляйте.'),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Готово'))
        ],
      ),
    );
  } catch (_) {
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Не удалось создать QR-код. Проверьте подключение и повторите.')));
  }
}

class CaveyConnect extends StatefulWidget {
  final MobileServices services;
  const CaveyConnect({super.key, required this.services});
  @override
  State<CaveyConnect> createState() => _CaveyConnectState();
}

class _CaveyConnectState extends State<CaveyConnect> {
  String? error;
  bool login = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _connect();
    });
  }

  Future<void> _connect() async {
    setState(() => error = null);
    final s = widget.services;
    try {
      final email = s.accounts.primary!.email;
      // Discover the authenticated library in this vault, never a public folder ID.
      final files = (await s.drive.findLibraries(email))
          .where(
              (f) => f['parents'] is List && (f['parents'] as List).isNotEmpty)
          .toList();
      if (!mounted || s.library.hasHub) return;
      if (files.isEmpty) {
        setState(() => error =
            'Не нашли библиотеку для этого ключа. Проверьте приглашение или войдите с другим ключом.');
        return;
      }
      int size(Map f) => int.tryParse('${f['size']}') ?? 0;
      files.sort((a, b) => size(b).compareTo(size(a)));
      await s.library.joinHub('${(files.first['parents'] as List).first}');
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      setState(() => error = e is DriveException && e.status == 422
          ? 'Не удалось расшифровать библиотеку. Проверьте ключ.'
          : e is DriveException && (e.status == 401 || e.status == 403)
              ? 'Нет доступа к библиотеке. Войдите в Cavey заново.'
              : 'Не удалось подключиться к библиотеке Cavey. Проверьте интернет и повторите.');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (login) return VpsLogin(services: widget.services);
    if (widget.services.library.hasHub)
      return MobileShell(services: widget.services);
    return Scaffold(
        body: SafeArea(
            child: Center(
                child: SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: Text('Cavey', style: brand(34))),
            const SizedBox(height: 24),
            if (error == null) ...[
              const Center(child: CircularProgressIndicator()),
              const SizedBox(height: 16),
              const Text('Подключаем библиотеку…', textAlign: TextAlign.center),
            ] else ...[
              Text(error!, textAlign: TextAlign.center),
              const SizedBox(height: 20),
              FilledButton(
                  onPressed: _connect,
                  child: const Text('Повторить подключение')),
              TextButton(
                  onPressed: () => setState(() => login = true),
                  child: const Text('Войти заново')),
            ],
          ]),
    ))));
  }
}

class _Scanner extends StatefulWidget {
  const _Scanner();
  @override
  State<_Scanner> createState() => _ScannerState();
}

class _ScannerState extends State<_Scanner> {
  final _controller =
      MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _done = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('QR с компьютера')),
        body: MobileScanner(
          controller: _controller,
          onDetect: (capture) {
            if (_done) return;
            for (final b in capture.barcodes) {
              final v = b.rawValue;
              if (v != null &&
                  (VpsPairing.decode(v) != null ||
                      VpsInvite.parse(v) != null)) {
                _done = true;
                Navigator.of(context).pop(v);
                return;
              }
            }
          },
        ),
      );
}
