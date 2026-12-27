// Вход на сервер Cavey с телефона. Основной путь — QR с компьютера, где уже вошли:
// он даёт и вход, и ключ библиотеки. Запасные — Google или логин с паролем плюс ключ.

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../core/cloud/vps_accounts.dart';
import '../core/cloud/vps_session.dart';
import '../mobile_main.dart';
import '../ui/theme.dart';

class VpsLogin extends StatefulWidget {
  const VpsLogin({super.key, required this.services});
  final MobileServices services;
  @override
  State<VpsLogin> createState() => _VpsLoginState();
}

class _VpsLoginState extends State<VpsLogin> {
  bool _busy = false;
  bool _manual = false;
  String? _error;
  final _server = TextEditingController();
  final _login = TextEditingController();
  final _password = TextEditingController();
  final _key = TextEditingController();
  final _code = TextEditingController();
  final _invite = TextEditingController();
  final _name = TextEditingController();
  bool _noGoogle = false;

  VpsAccountManager get _accounts => widget.services.accounts as VpsAccountManager;

  @override
  void initState() {
    super.initState();
    _server.text = widget.services.settings.vpsServer;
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
      if (mounted) setState(() => _error = e is FormatException ? e.message : '$e');
    } finally {
      _password.clear();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pair(String text) => _run(() async {
        final p = VpsPairing.decode(text);
        if (p == null) throw const FormatException('Это не код привязки Cavey');
        widget.services.settings.vpsServer = p.server;
        await _accounts.signInPairing(p);
      });

  Future<void> _scan() async {
    final text = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const _Scanner()));
    if (text == null) return;
    if (VpsInvite.parse(text) != null) {
      setState(() => _invite.text = text);
      return _join();
    }
    await _pair(text);
  }

  /// Вход по ссылке-приглашению: Google или новый логин с паролем
  Future<void> _join() => _run(() async {
        final inv = VpsInvite.parse(_invite.text);
        if (inv == null) throw const FormatException('Это не ссылка-приглашение Cavey. Скопируйте её целиком');
        widget.services.settings.vpsServer = inv.server;
        if (_noGoogle) {
          await _accounts.registerInvite(inv, _login.text.trim(), _password.text, _name.text.trim());
        } else {
          await _accounts.signInGoogleInvite(inv);
        }
      });

  String _keyHex() {
    final raw = _key.text.trim();
    final saved = _accounts.savedKey;
    if (raw.isEmpty && saved != null) return saved;
    final p = VpsPairing.decode(raw);
    if (p != null) return p.key;
    final hex = raw.toLowerCase().replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) throw const FormatException('Ключ библиотеки — 64 символа 0–9 и a–f');
    return hex;
  }

  Future<void> _withKey(bool google) => _run(() async {
        final server = _server.text.trim();
        VpsSession.normalizeServer(server);
        final key = _keyHex();
        widget.services.settings.vpsServer = server;
        if (google) {
          await _accounts.signInGoogleBrowser(server, key);
        } else {
          await _accounts.signInPassword(server, _login.text.trim(), _password.text, key);
        }
      });

  Widget _field(TextEditingController c, String label, {bool secret = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(controller: c, obscureText: secret, enabled: !_busy, decoration: InputDecoration(labelText: label)),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Center(
                  child: ClipRRect(
                      borderRadius: BorderRadius.circular(26), child: Image.asset('assets/logo.png', width: 104, height: 104)),
                ),
                const SizedBox(height: 22),
                Center(child: Text('Cavey', style: brand(34))),
                const SizedBox(height: 8),
                const Text('Общая музыка, зашифрована ключом библиотеки',
                    textAlign: TextAlign.center, style: TextStyle(color: C.muted)),
                const SizedBox(height: 28),
                _field(_invite, 'Ссылка-приглашение', secret: true),
                if (_noGoogle) ...[
                  _field(_login, 'Придумайте логин'),
                  _field(_name, 'Имя в Cavey'),
                  _field(_password, 'Пароль (от 12 символов)', secret: true),
                ],
                FilledButton.icon(
                  onPressed: _busy ? null : _join,
                  icon: const Icon(Icons.account_circle_outlined),
                  label: Text(_busy ? 'Подключаем…' : (_noGoogle ? 'Создать аккаунт' : 'Войти через Google')),
                ),
                TextButton(
                  onPressed: _busy ? null : () => setState(() => _noGoogle = !_noGoogle),
                  child: Text(_noGoogle ? 'Войти через Google' : 'У меня нет Google — логин и пароль'),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _scan,
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                  label: const Text('Сканировать QR'),
                ),
                const SizedBox(height: 6),
                const Text('QR приглашения или с компьютера, где вы уже вошли (Настройки → Аккаунт → «Подключить ещё устройство»)',
                    textAlign: TextAlign.center, style: TextStyle(color: C.faint, fontSize: 12)),
                const SizedBox(height: 14),
                if (!_manual)
                  TextButton(onPressed: _busy ? null : () => setState(() => _manual = true), child: const Text('Другие способы входа'))
                else ...[
                  _field(_code, 'Код привязки (caveypair:…)', secret: true),
                  OutlinedButton(onPressed: _busy ? null : () => _pair(_code.text), child: const Text('Войти по коду')),
                  const SizedBox(height: 22),
                  _field(_server, 'Адрес сервера'),
                  _field(_key, 'Ключ библиотеки', secret: true),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _withKey(true),
                    icon: const Icon(Icons.account_circle_outlined),
                    label: const Text('Войти через Google'),
                  ),
                  const SizedBox(height: 12),
                  _field(_login, 'Логин или почта'),
                  _field(_password, 'Пароль', secret: true),
                  OutlinedButton(onPressed: _busy ? null : () => _withKey(false), child: const Text('Войти по паролю')),
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: SelectableText(_error!, textAlign: TextAlign.center, style: const TextStyle(color: C.danger)),
                  ),
              ]),
            ),
          ),
        ),
      );
}

class _Scanner extends StatefulWidget {
  const _Scanner();
  @override
  State<_Scanner> createState() => _ScannerState();
}

class _ScannerState extends State<_Scanner> {
  final _controller = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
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
              if (v != null && (VpsPairing.decode(v) != null || VpsInvite.parse(v) != null)) {
                _done = true;
                Navigator.of(context).pop(v);
                return;
              }
            }
          },
        ),
      );
}
