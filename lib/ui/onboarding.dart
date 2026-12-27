import 'package:flutter/material.dart';

import '../app.dart';
import '../core/cloud/vps_accounts.dart';
import '../core/cloud/vps_session.dart';
import 'theme.dart';
import 'widgets.dart';

class _Frame extends StatelessWidget {
  final List<Widget> children;
  final double width;
  const _Frame({required this.children, this.width = 460});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: children),
          ),
        ),
      ),
    );
  }
}

class _ErrorText extends StatelessWidget {
  final String? error;
  const _ErrorText(this.error);
  @override
  Widget build(BuildContext context) => error == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Text(error!, style: const TextStyle(color: C.danger, height: 1.4)),
        );
}

/// Ключи Google не вшиты в сборку — просим ввести вручную
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});
  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _id = TextEditingController();
  final _secret = TextEditingController();
  String? _error;

  Future<void> _save() async {
    final app = Services.of(context);
    final id = _id.text.trim(), secret = _secret.text.trim();
    if (!id.endsWith('.apps.googleusercontent.com')) {
      setState(() => _error = 'Client ID заканчивается на .apps.googleusercontent.com — проверьте, что скопировали его целиком.');
      return;
    }
    if (secret.isEmpty) {
      setState(() => _error = 'Вставьте Client secret из того же экрана Google Cloud.');
      return;
    }
    app.settings
      ..clientId = id
      ..clientSecret = secret;
    await app.lib.saveSettings();
    app.accounts.configChanged();
  }

  @override
  Widget build(BuildContext context) {
    return _Frame(children: [
      const Wordmark(size: 30),
      const SizedBox(height: 32),
      Text('Ключ для входа через Google', style: display(20)),
      const SizedBox(height: 10),
      const Text(
        'Cavey входит в Google от имени вашего приложения в Google Cloud. '
        'Создайте его по инструкции из README (раздел «Ключи Google») и вставьте сюда оба значения. '
        'Это нужно сделать один раз.',
        style: TextStyle(color: C.muted, height: 1.5),
      ),
      const SizedBox(height: 24),
      TextField(controller: _id, decoration: const InputDecoration(hintText: 'Client ID')),
      const SizedBox(height: 12),
      TextField(
        controller: _secret,
        obscureText: true,
        decoration: const InputDecoration(hintText: 'Client secret'),
        onSubmitted: (_) => _save(),
      ),
      _ErrorText(_error),
      const SizedBox(height: 24),
      FilledButton(onPressed: _save, child: const Text('Сохранить')),
    ]);
  }
}

class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key});
  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  String? _error;

  Future<void> _signIn() async {
    final app = Services.of(context);
    setState(() => _error = null);
    try {
      await app.accounts.signIn();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: app.accounts,
      builder: (context, _) => _Frame(width: 520, children: [
        const Wordmark(size: 44),
        const SizedBox(height: 36),
        Text('Общая музыка для своих', style: display(26)),
        const SizedBox(height: 14),
        const Text(
          'Музыка лежит в ваших папках на Google Диске. Cavey собирает её в одну библиотеку '
          'с общими плейлистами и лайками и играет прямо с Диска, ничего не скачивая.',
          style: TextStyle(color: C.muted, fontSize: 16, height: 1.55),
        ),
        const SizedBox(height: 32),
        if (!app.accounts.signingIn)
          FilledButton.icon(
            onPressed: _signIn,
            icon: const Icon(Icons.login_rounded, size: 18),
            label: const Text('Войти через Google'),
          )
        else
          Row(children: [
            const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 14),
            const Expanded(child: Text('Продолжите вход в открывшемся браузере', style: TextStyle(color: C.muted))),
            TextButton(onPressed: app.accounts.cancelSignIn, child: const Text('Отменить')),
          ]),
        const SizedBox(height: 14),
        const Text(
          'Google спросит разрешения. Обязательно отметьте доступ к Google Диску, иначе Cavey не увидит музыку.',
          style: TextStyle(color: C.faint, fontSize: 13, height: 1.45),
        ),
        _ErrorText(_error),
      ]),
    );
  }
}

/// Создать общую библиотеку или подключиться к библиотеке друга
class HubScreen extends StatefulWidget {
  const HubScreen({super.key});
  @override
  State<HubScreen> createState() => _HubScreenState();
}

class _HubScreenState extends State<HubScreen> {
  final _link = TextEditingController();
  bool _busy = false;
  bool _searching = true;
  String? _error;

  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    // Человек сам отключился от библиотеки: сами её не ищем и не подключаемся
    if (Services.of(context).settings.autoJoinDisabled) {
      _searching = false;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _search());
    }
  }

  /// Сначала пробуем найти общую библиотеку сам — тогда ссылка не нужна.
  /// Кнопка «Поискать ещё раз» — явная просьба, она работает и после отключения.
  Future<void> _search({bool manual = false}) async {
    if (!mounted) return;
    setState(() => _searching = true);
    final found = await Services.of(context).lib.autoJoin(manual: manual);
    if (!found && mounted) setState(() => _searching = false);
  }

  Future<void> _run(Future<void> Function() fn) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await fn();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    final me = app.accounts.primary!;
    if (_searching) {
      return _Frame(children: [
        const Wordmark(size: 30),
        const SizedBox(height: 32),
        Text('Ищу общую библиотеку', style: display(22)),
        const SizedBox(height: 12),
        const Text('Проверяю, не поделились ли с вами папкой Cavey на Google Диске.',
            style: TextStyle(color: C.muted, height: 1.5)),
        const SizedBox(height: 24),
        const LinearProgressIndicator(),
      ]);
    }
    return _Frame(width: 560, children: [
      const Wordmark(size: 30),
      const SizedBox(height: 32),
      Text('Где будет общая библиотека?', style: display(24)),
      const SizedBox(height: 10),
      Text(
        'Общая библиотека — это папка «Cave Player» на Google Диске, где хранятся общие плейлисты и лайки. '
        'Её создаёт кто-то один, остальные подключаются сами, как только с ними поделятся папкой. '
        '${app.settings.autoJoinDisabled
            ? 'Вы отключились от библиотеки, поэтому Cavey её сам не ищет. Подключитесь по ссылке на папку или нажмите «Найти библиотеку на моих Дисках».'
            : 'Вы вошли как ${me.email}, и с этой почтой общей библиотеки пока не нашлось.'}',
        style: const TextStyle(color: C.muted, height: 1.5),
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          onPressed: _busy || app.accounts.signingIn
              ? null
              : () => _run(() async {
                    final acc = await app.accounts.signIn(loginHint: me.email);
                    await app.accounts.setPrimary(acc.email);
                  }),
          child: const Text('Войти заново или другим аккаунтом'),
        ),
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _busy ? null : () => _search(manual: true),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: Text(app.settings.autoJoinDisabled ? 'Найти библиотеку на моих Дисках' : 'Поискать ещё раз'),
        ),
      ),
      const SizedBox(height: 16),
      _Option(
        title: 'Подключиться к библиотеке друга',
        text: 'Попросите ссылку на папку «Cave Player». Друг должен поделиться ею с вашей почтой с правами редактора.',
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _link,
              enabled: !_busy,
              decoration: const InputDecoration(hintText: 'Ссылка на папку'),
              onSubmitted: (_) => _run(() => app.lib.joinHub(_link.text)),
            ),
          ),
          const SizedBox(width: 10),
          FilledButton(
            onPressed: _busy ? null : () => _run(() => app.lib.joinHub(_link.text)),
            child: const Text('Подключиться'),
          ),
        ]),
      ),
      const SizedBox(height: 14),
      _Option(
        title: 'Создать общую библиотеку',
        text: 'На вашем Диске появится папка «Cave Player». Потом поделитесь ею с друзьями.',
        child: Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: _busy ? null : () => _run(() => app.lib.createHub(me.email)),
            child: const Text('Создать библиотеку'),
          ),
        ),
      ),
      if (_busy) const Padding(padding: EdgeInsets.only(top: 20), child: LinearProgressIndicator()),
      _ErrorText(_error),
    ]);
  }
}

class _Option extends StatelessWidget {
  final String title;
  final String text;
  final Widget child;
  const _Option({required this.title, required this.text, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: C.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: C.line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text(text, style: const TextStyle(color: C.muted, height: 1.45)),
        const SizedBox(height: 16),
        child,
      ]),
    );
  }
}

/// Вход на свой сервер Cavey: по ссылке-приглашению, Google (только подтверждение почты), логин и пароль
/// или код с другого устройства. Ключ библиотеки остаётся на устройствах: сервер его не получает.
class VpsWelcomeScreen extends StatefulWidget {
  const VpsWelcomeScreen({super.key});
  @override
  State<VpsWelcomeScreen> createState() => _VpsWelcomeScreenState();
}

class _VpsWelcomeScreenState extends State<VpsWelcomeScreen> {
  int _mode = 0; // 0 — приглашение, 1 — Google, 2 — логин, 3 — с другого устройства
  bool _noGoogle = false;
  final _invite = TextEditingController();
  final _server = TextEditingController();
  final _login = TextEditingController();
  final _password = TextEditingController();
  final _name = TextEditingController();
  final _key = TextEditingController();
  final _pair = TextEditingController();
  bool _busy = false;
  String? _error;
  ValueNotifier<String?>? _links;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = Services.of(context);
    if (_server.text.isEmpty) _server.text = app.settings.vpsServer;
    if (_links == null) {
      _links = app.incomingLink..addListener(_onLink);
      _onLink();
    }
  }

  /// Ссылка caveyplayer://invite?u=… со страницы приглашения
  void _onLink() {
    final link = _links?.value;
    if (link == null || VpsInvite.parse(link) == null) return;
    _links!.value = null;
    setState(() {
      _mode = 0;
      _invite.text = VpsInvite.parse(link)!.link;
    });
  }

  @override
  void dispose() {
    _links?.removeListener(_onLink);
    for (final c in [_invite, _server, _login, _password, _name, _key, _pair]) {
      c.dispose();
    }
    super.dispose();
  }

  String _keyHex() {
    final raw = _key.text.trim();
    final saved = (Services.of(context).accounts as VpsAccountManager).savedKey;
    if (raw.isEmpty && saved != null) return saved;
    final pairing = VpsPairing.decode(raw);
    if (pairing != null) return pairing.key;
    final inv = VpsInvite.parse(raw);
    if (inv != null) return inv.key;
    final hex = raw.toLowerCase().replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) {
      throw const FormatException('Ключ библиотеки — 64 символа 0–9 и a–f (файл library.key или ссылка-приглашение)');
    }
    return hex;
  }

  Future<void> _go() async {
    final app = Services.of(context);
    final accounts = app.accounts as VpsAccountManager;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_mode == 0) {
        final inv = VpsInvite.parse(_invite.text);
        if (inv == null) throw const FormatException('Это не ссылка-приглашение Cavey. Скопируйте её целиком, вместе с частью после «#»');
        app.settings.vpsServer = inv.server;
        if (_noGoogle) {
          await accounts.registerInvite(inv, _login.text.trim(), _password.text, _name.text.trim());
        } else {
          await accounts.signInGoogleInvite(inv);
        }
      } else if (_mode == 3) {
        final p = VpsPairing.decode(_pair.text);
        if (p == null) throw const FormatException('Это не код привязки Cavey. Скопируйте его целиком с другого устройства');
        app.settings.vpsServer = p.server;
        await accounts.signInPairing(p);
      } else {
        final server = _server.text.trim();
        VpsSession.normalizeServer(server); // проверка адреса до входа
        final key = _keyHex();
        app.settings.vpsServer = server;
        if (_mode == 1) {
          await accounts.signInGoogleBrowser(server, key);
        } else {
          await accounts.signInPassword(server, _login.text.trim(), _password.text, key);
        }
      }
      await app.lib.saveSettings();
    } catch (e) {
      if (mounted) setState(() => _error = e is FormatException ? e.message : '$e');
    } finally {
      _password.clear();
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(TextEditingController c, String label, {bool secret = false, String? hint}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          obscureText: secret,
          enabled: !_busy,
          decoration: InputDecoration(labelText: label, hintText: hint),
          onSubmitted: (_) => _go(),
        ),
      );

  bool get _google => _mode == 1 || (_mode == 0 && !_noGoogle);

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    final accounts = app.accounts;
    return ListenableBuilder(
      listenable: accounts,
      builder: (context, _) => _Frame(width: 560, children: [
        const Wordmark(size: 44),
        const SizedBox(height: 36),
        Text('Общая музыка для своих', style: display(26)),
        const SizedBox(height: 14),
        const Text(
          'Библиотека лежит в хранилище Cavey в зашифрованном виде. Ключ шифрования есть только на ваших устройствах.',
          style: TextStyle(color: C.muted, fontSize: 16, height: 1.55),
        ),
        const SizedBox(height: 24),
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Приглашение')),
            ButtonSegment(value: 1, label: Text('Google')),
            ButtonSegment(value: 2, label: Text('Логин')),
            ButtonSegment(value: 3, label: Text('Другое устройство')),
          ],
          selected: {_mode},
          onSelectionChanged: _busy ? null : (s) => setState(() => _mode = s.first),
        ),
        const SizedBox(height: 20),
        if (_mode == 0) ...[
          _field(_invite, 'Ссылка-приглашение', secret: true, hint: 'https://…/i/…#k=…'),
          if (_noGoogle) ...[
            _field(_login, 'Придумайте логин'),
            _field(_name, 'Имя в Cavey'),
            _field(_password, 'Пароль (от 12 символов)', secret: true),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _busy ? null : () => setState(() => _noGoogle = !_noGoogle),
              child: Text(_noGoogle ? 'Войти через Google' : 'У меня нет Google — логин и пароль'),
            ),
          ),
        ],
        if (_mode == 1 || _mode == 2) _field(_server, 'Адрес сервера', hint: 'https://cavey.example.org'),
        if (_mode == 2) ...[
          _field(_login, 'Логин или почта'),
          _field(_password, 'Пароль', secret: true),
        ],
        if (_mode == 1 || _mode == 2) _field(_key, 'Ключ библиотеки', secret: true, hint: 'из файла library.key или ссылки'),
        if (_mode == 3) ...[
          const Text(
            'На устройстве, где вы уже вошли: Настройки → Аккаунт → «Подключить ещё устройство». '
            'Скопируйте код — он действует 10 минут и один раз.',
            style: TextStyle(color: C.muted, height: 1.45),
          ),
          const SizedBox(height: 12),
          _field(_pair, 'Код привязки', secret: true, hint: 'caveypair:…'),
        ],
        const SizedBox(height: 8),
        if (!_busy)
          FilledButton.icon(
            onPressed: _go,
            icon: const Icon(Icons.login_rounded, size: 18),
            label: Text(_google ? 'Войти через Google' : (_mode == 0 ? 'Создать аккаунт' : 'Войти')),
          )
        else
          Row(children: [
            const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 14),
            Expanded(
                child: Text(_google ? 'Продолжите вход в открывшемся браузере' : 'Вхожу…',
                    style: const TextStyle(color: C.muted))),
            if (_google) TextButton(onPressed: accounts.cancelSignIn, child: const Text('Отменить')),
          ]),
        if (_google) ...[
          const SizedBox(height: 14),
          const Text(
            'Google подтвердит только вашу почту. Доступ к вашему Google Диску Cavey не нужен.',
            style: TextStyle(color: C.faint, fontSize: 13, height: 1.45),
          ),
        ],
        _ErrorText(_error),
      ]),
    );
  }
}
