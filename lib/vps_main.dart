// Explicit experimental entrypoint. It never opens the legacy AppStore or
// Google credentials and cannot overwrite the existing library.
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'core/audio_engine.dart';
import 'core/models.dart';
import 'core/stream_proxy.dart';
import 'core/vps/api.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(MaterialApp(
    title: 'Cavey VPS Pilot',
    theme: ThemeData.dark(useMaterial3: true),
    home: const VpsPilot(),
  ));
}

class VpsPilot extends StatefulWidget {
  const VpsPilot({super.key});
  @override
  State<VpsPilot> createState() => _VpsPilotState();
}

class _VpsPilotState extends State<VpsPilot> {
  final _server = TextEditingController();
  final _identifier = TextEditingController();
  final _password = TextEditingController();
  final _search = TextEditingController();
  CaveyVpsApi? _api;
  StreamProxy? _proxy;
  AudioEngine? _engine;
  LibraryData? _data;
  Track? _current;
  String? _error;
  bool _busy = false;
  final _subscriptions = <StreamSubscription<dynamic>>[];

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      await action();
    } catch (e) {
      // Do not display exception internals that may contain URLs or headers.
      if (mounted) setState(() => _error = e is CaveyVpsException
          ? e.code : 'Операция не выполнена. Проверьте сервер и соединение.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _login() => _run(() async {
    final api = CaveyVpsApi(Uri.parse(_server.text.trim()));
    try {
      await api.login(_identifier.text.trim(), _password.text);
      _password.clear();
      final res = await api.library();
      final data = LibraryData.fromJson(res['snapshot']);
      if (!mounted) { api.dispose(); return; }
      _api = api;
      if (!Platform.isAndroid) _proxy = StreamProxy(urlFor: api.mediaUri);
      setState(() => _data = data);
    } catch (_) {
      api.dispose();
      rethrow;
    }
  });

  Future<void> _reload() => _run(() async {
    final api = _api;
    if (api == null) return;
    final res = await api.library();
    if (mounted) setState(() => _data = LibraryData.fromJson(res['snapshot']));
  });

  AudioEngine _audio() {
    final existing = _engine;
    if (existing != null) return existing;
    final engine = AudioEngine.create();
    _engine = engine;
    _subscriptions.add(engine.stream.position.listen((_) {
      if (mounted) setState(() {});
    }));
    _subscriptions.add(engine.stream.playing.listen((_) {
      if (mounted) setState(() {});
    }));
    _subscriptions.add(engine.stream.duration.listen((_) {
      if (mounted) setState(() {});
    }));
    _subscriptions.add(engine.stream.error.listen((_) {
      if (mounted) setState(() => _error = 'Ошибка воспроизведения. Откройте трек повторно.');
    }));
    return engine;
  }

  Future<void> _play(Track track) => _run(() async {
    final api = _api;
    if (api == null) return;
    final proxy = _proxy;
    final EngineMedia media;
    if (proxy != null) {
      final url = await proxy.register(track.id, size: track.size,
          version: track.modified, token: api.mediaToken);
      media = EngineMedia(url.toString());
    } else {
      final token = await api.mediaToken();
      media = EngineMedia(api.mediaUri(track.id).toString(),
          headers: {'Authorization': 'Bearer $token'});
    }
    await _audio().open(media);
    if (mounted) setState(() => _current = track);
  });

  Future<void> _logout() => _run(() async {
    final api = _api;
    try {
      await _engine?.stop();
      await _proxy?.close();
      await api?.logout();
    } finally {
      api?.dispose();
      _api = null;
      _proxy = null;
      _current = null;
      if (mounted) setState(() => _data = null);
    }
  });

  @override
  void dispose() {
    for (final s in _subscriptions) { unawaited(s.cancel()); }
    final engine = _engine;
    if (engine != null) unawaited(engine.dispose());
    final proxy = _proxy;
    if (proxy != null) unawaited(proxy.close());
    _api?.dispose();
    _server.dispose();
    _identifier.dispose();
    _password.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final state = _engine?.state;
    final duration = state?.duration.inMilliseconds ?? 0;
    final position = (state?.position.inMilliseconds ?? 0).clamp(0, duration);
    final tracks = data == null ? <Track>[] : data.tracks.values.where((t) {
      final q = _search.text.toLowerCase();
      return !data.hidden.contains(t.id) &&
          ('${t.title} ${t.artist} ${t.album}').toLowerCase().contains(q);
    }).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Cavey VPS · Pilot'), actions: [
        if (data != null) ...[
          IconButton(onPressed: _busy ? null : _reload, icon: const Icon(Icons.refresh)),
          IconButton(onPressed: _busy ? null : _logout, icon: const Icon(Icons.logout)),
        ]
      ]),
      body: Column(children: [
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) Padding(padding: const EdgeInsets.all(12),
            child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        if (data == null)
          Expanded(child: Center(child: SingleChildScrollView(child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(padding: const EdgeInsets.all(24), child: Column(
              mainAxisSize: MainAxisSize.min, children: [
                const Text('Тестовый VPS. Текущая библиотека не изменяется.'),
                TextField(controller: _server, keyboardType: TextInputType.url,
                    decoration: const InputDecoration(labelText: 'https://cavey.example.net')),
                TextField(controller: _identifier,
                    decoration: const InputDecoration(labelText: 'Email или логин')),
                TextField(controller: _password, obscureText: true,
                    enableSuggestions: false, autocorrect: false,
                    decoration: const InputDecoration(labelText: 'Пароль'),
                    onSubmitted: (_) => _login()),
                const SizedBox(height: 16),
                FilledButton(onPressed: _busy ? null : _login, child: const Text('Войти')),
              ],
            )),
          ))))
        else ...[
          Padding(padding: const EdgeInsets.all(12), child: TextField(
            controller: _search, onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), labelText: 'Поиск'),
          )),
          Expanded(child: ListView.builder(itemCount: tracks.length,
            itemBuilder: (_, i) {
              final t = tracks[i];
              return ListTile(selected: t.id == _current?.id,
                title: Text(t.title), subtitle: Text(t.displayArtist),
                trailing: const Icon(Icons.play_arrow),
                onTap: _busy ? null : () => _play(t));
            })),
          if (_current != null) Padding(padding: const EdgeInsets.all(12), child: Column(
            children: [
              Text(_current!.title),
              Slider(value: position.toDouble(), max: duration > 0 ? duration.toDouble() : 1,
                onChanged: duration > 0 ? (v) => _engine?.seek(Duration(milliseconds: v.round())) : null),
              IconButton(icon: Icon(state?.playing == true ? Icons.pause : Icons.play_arrow),
                  onPressed: () => _engine?.playOrPause()),
            ],
          )),
        ],
      ]),
    );
  }
}
