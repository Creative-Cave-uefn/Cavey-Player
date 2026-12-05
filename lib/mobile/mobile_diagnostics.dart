part of 'mobile_home.dart';

class _SecretSettings extends StatefulWidget {
  const _SecretSettings({required this.services});
  final MobileServices services;

  @override
  State<_SecretSettings> createState() => _SecretSettingsState();
}

class _SecretSettingsState extends State<_SecretSettings> {
  static const _channel = MethodChannel('cavey/runtime_diagnostics');
  bool _running = false;
  Map<String, dynamic>? _report;
  String? _error;

  Future<void> _run() async {
    if (_running) return;
    setState(() { _running = true; _error = null; _report = null; });
    try {
      final raw = await _channel.invokeMethod<String>('run');
      final decoded = jsonDecode(raw ?? '') as Map<String, dynamic>;
      decoded['app_version'] = kAppVersion;
      if (mounted) setState(() => _report = decoded);
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = e.code == 'busy'
        ? 'Дождитесь окончания загрузок YouTube и повторите тест.'
        : 'Не удалось запустить диагностику: ${e.code}');
    } catch (_) {
      if (mounted) setState(() => _error = 'Диагностика недоступна в этой сборке.');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _copy() async {
    final report = _report;
    if (report == null) return;
    await Clipboard.setData(ClipboardData(text: const JsonEncoder.withIndent('  ').convert(report)));
    if (mounted) toast(context, 'Отчёт скопирован');
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final results = report?['checks'] as List? ?? const [];
    return _SettingsScaffold(
      services: widget.services,
      title: 'Секретные настройки',
      children: [
        const KitSection('Диагностика'),
        KitGroup(glass: true, children: [
          const KitRow(title: 'Python Runtime', subtitle: 'Офлайн-проверка внутри Android. Без авторизации и загрузки музыки.',
            leading: _SettingsIcon(Icons.bug_report_outlined)),
          Padding(padding: const EdgeInsets.all(14), child: KitPillButton(
            label: _running ? 'Выполняется…' : 'Запустить тесты',
            icon: Icons.play_arrow_rounded, filled: true, onTap: _running ? null : _run)),
          if (_running) const Padding(padding: EdgeInsets.all(14), child: LinearProgressIndicator()),
          if (_error != null) Padding(padding: const EdgeInsets.all(14),
            child: Text(_error!, style: const TextStyle(color: C.danger))),
        ]),
        if (report != null) ...[
          const KitSection('Результаты'),
          KitGroup(glass: true, children: [
            KitRow(title: 'Python', subtitle: '${report['python'] ?? 'Не запущен'}'),
            KitRow(title: 'ABI', subtitle: '${report['abi'] ?? 'Не определена'}'),
            for (final item in results.whereType<Map>())
              KitRow(title: '${item['name']}', subtitle: '${item['detail'] ?? ''}',
                trailing: Icon(item['status'] == 'pass' ? Icons.check_circle_outline_rounded
                  : item['status'] == 'skip' ? Icons.remove_circle_outline : Icons.error_outline,
                  color: item['status'] == 'pass' ? C.accent : item['status'] == 'skip' ? C.muted : C.danger)),
            Padding(padding: const EdgeInsets.all(14), child: KitPillButton(
              label: 'Копировать JSON-отчёт', icon: Icons.copy_rounded, onTap: _copy)),
          ]),
        ],
        const KitSection('О разделе'),
        const KitGroup(glass: true, children: [
          KitRow(title: 'Локальные тесты', subtitle: 'Отчёт содержит версии, результаты и измерения процесса, но не данные аккаунта. Скрытый экран не является хранилищем секретов.'),
        ]),
        const SizedBox(height: 24),
      ],
    );
  }
}
