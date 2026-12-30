part of 'mobile_home.dart';

class _SecretSettings extends StatefulWidget {
  const _SecretSettings({required this.services});
  final MobileServices services;

  @override
  State<_SecretSettings> createState() => _SecretSettingsState();
}

class _SecretSettingsState extends State<_SecretSettings> with WidgetsBindingObserver {
  static const _channel = MethodChannel('cavey/runtime_diagnostics');
  bool _running = false;
  Map<String, dynamic>? _report;
  String? _error;
  bool _backgroundMode = false;
  int? _pausedAt;
  final List<List<int>> _backgroundIntervals = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_backgroundMode) return;
    if (state == AppLifecycleState.paused && _running) {
      _pausedAt ??= DateTime.now().millisecondsSinceEpoch;
    } else if (state == AppLifecycleState.resumed && _pausedAt != null) {
      _backgroundIntervals.add([_pausedAt!, DateTime.now().millisecondsSinceEpoch]);
      _pausedAt = null;
      if (_report != null && mounted) setState(() => _annotateBackground(_report!));
    }
  }

  void _annotateBackground(Map<String, dynamic> report) {
    final start = report['worker_start_epoch_ms'] as int?;
    final end = report['worker_end_epoch_ms'] as int?;
    if (start == null || end == null) return;
    final intervals = [..._backgroundIntervals, if (_pausedAt != null) [_pausedAt!, DateTime.now().millisecondsSinceEpoch]];
    var overlap = 0;
    var finishedWhilePaused = false;
    for (final interval in intervals) {
      final left = math.max(start, interval[0]);
      final right = math.min(end, interval[1]);
      overlap += math.max(0, right - left);
      if (end >= interval[0] && end <= interval[1]) finishedWhilePaused = true;
    }
    report['observed_background_ms'] = overlap;
    report['worker_finished_while_paused'] = finishedWhilePaused;
    final checks = report['checks'] as List;
    checks.removeWhere((item) => item is Map && item['name'] == 'App background observation');
    checks.add({
      'name': 'App background observation',
      'status': overlap >= 5000 && finishedWhilePaused ? 'pass' : 'skip',
      'detail': 'Overlap: $overlap ms; worker finished while paused: $finishedWhilePaused',
    });
  }

  Future<void> _run({bool background = false}) async {
    if (_running) return;
    setState(() {
      _running = true; _error = null; _report = null;
      _backgroundMode = background; _pausedAt = null; _backgroundIntervals.clear();
    });
    try {
      final raw = await MobileDownloadGate.run(() => _channel.invokeMethod<String>(background ? 'runBackground' : 'run'), timeout: const Duration(minutes: 5));
      final decoded = jsonDecode(raw ?? '') as Map<String, dynamic>;
      decoded['app_version'] = kAppVersion;
      if (background) _annotateBackground(decoded);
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
            icon: Icons.play_arrow_rounded, filled: true, onTap: _running ? null : () => _run())),
          Padding(padding: const EdgeInsets.fromLTRB(14, 0, 14, 14), child: KitPillButton(
            label: 'Тест сворачивания (20 с)', icon: Icons.timer_outlined,
            onTap: _running ? null : () => _run(background: true))),
          if (_running && _backgroundMode) const Padding(padding: EdgeInsets.all(14),
            child: Text('Нажмите Home, подождите 25 секунд и вернитесь в Cavey.', style: TextStyle(color: C.muted))),
          if (_running) const Padding(padding: EdgeInsets.all(14), child: LinearProgressIndicator()),
          if (_error != null) Padding(padding: const EdgeInsets.all(14),
            child: Text(_error!, style: const TextStyle(color: C.danger))),
        ]),
        if (report != null) ...[
          const KitSection('Результаты'),
          KitGroup(glass: true, children: [
            KitRow(title: 'Python', subtitle: '${report['python'] ?? 'Не запущен'}'),
            KitRow(title: 'ABI', subtitle: '${report['abi'] ?? 'Не определена'}'),
            KitRow(title: 'Память PSS (КиБ)', subtitle: 'До: ${report['process_pss_before_kib']} · пик выборки: ${report['process_pss_sampled_peak_kib']} · после: ${report['process_pss_after_kib']}'),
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
