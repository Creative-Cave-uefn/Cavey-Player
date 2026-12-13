import 'package:flutter/scheduler.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../app.dart';
import '../core/karaoke.dart';
import '../core/beat_map.dart';
import '../core/lyrics.dart';
import '../core/models.dart';
import '../core/player.dart';
import 'shell.dart' show SidePanelSlot;
import 'capped_ticker.dart';
import 'live_lyrics_options.dart';
import 'adaptive_lyrics.dart';
import 'theme.dart';

/// Панель справа с текстом песни. Синхронный текст подсвечивается по ходу трека,
/// клик по строке перематывает к ней.
class LyricsPanel extends StatelessWidget {
  const LyricsPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return Container(
      width: SidePanelSlot.panelWidth,
      margin: const EdgeInsets.fromLTRB(0, 12, 12, 12),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: C.surface, borderRadius: BorderRadius.circular(24), border: Border.all(color: C.line)),
      child: ListenableBuilder(
        listenable: app.player,
        builder: (context, _) {
          final t = app.player.current;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 18, 8, 8),
              child: Row(children: [
                Expanded(child: Text('Текст песни', style: display(16))),
                IconButton(
                  tooltip: 'Закрыть',
                  onPressed: () => app.player.lyricsOpen.value = false,
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              ]),
            ),
            Expanded(
              child: t == null
                  ? const _Note('Включите трек, и здесь появится его текст.')
                  : LyricsBody(key: ValueKey(t.id), track: t),
            ),
          ]);
        },
      ),
    );
  }
}

class _Note extends StatelessWidget {
  final String text;
  final VoidCallback? onRetry;
  const _Note(this.text, {this.onRetry});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(22, 8, 22, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(text, style: const TextStyle(color: C.faint, height: 1.5)),
          if (onRetry != null) ...[
            const SizedBox(height: 10),
            TextButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh_rounded, size: 18), label: const Text('Искать снова')),
          ],
        ]),
      );
}

/// Текст песни. [big] — крупно, для режима кинотеатра
/// Номер текущей строки. Строки списка подписаны на него сами и перестраиваются только тогда, когда у них поменялось
/// положение относительно текущей (раньше на каждую смену строки перестраивался весь список)
class _ActiveLine extends ChangeNotifier {
  int idx = -1;
  int lead = -1;
  Set<int> singing = const {};
  Set<int> settling = const {};

  void set(int i, int l, Set<int> active, Set<int> tail) {
    if (i == idx && l == lead && setEquals(singing, active) && setEquals(settling, tail)) return;
    singing = active;
    settling = tail;
    idx = i;
    lead = l;
    notifyListeners();
  }

  /// Без уведомления: во время сборки подписчиков трогать нельзя
  void reset(int i, int l, Set<int> active, Set<int> tail) {
    singing = active;
    settling = tail;
    idx = i;
    lead = l;
  }
}

class LyricsBody extends StatefulWidget {
  final Track track;
  final bool big;

  /// Караоке: текущая строка заливается цветом по мере того, как её поют
  final bool karaoke;
  const LyricsBody({super.key, required this.track, this.big = false, this.karaoke = false});
  @override
  State<LyricsBody> createState() => _LyricsBodyState();
}

class _LyricsBodyState extends State<LyricsBody> with CappedTickerProviderStateMixin {
  PlayerController? _player;
  LyricsService? _lyrics;
  Lyrics? _synced;
  List<GlobalKey> _keys = [];
  String? _keysTrack;
  int _shown = -2;
  DateTime _userScrolledAt = DateTime(0);
  final _active = _ActiveLine();
  Lyrics? _builtFor;
  LiveLyricsOptions _options = LiveLyricsOptions(false, 'cavey', 0.65, LiveLyricsOptions.defaults('cavey'));
  late final Ticker _ticker = createTicker((_) => _tick());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_player != null) return;
    final app = Services.of(context);
    // Строка переключается на каждый кадр, пока песня играет; на паузе кадры не тратятся.
    // Перемотка и пауза будят проверку сразу
    _player = app.player
      ..position.addListener(_wake)
      ..addListener(_wake);
    // Панель показывает то, что лежит в сервисе текстов, и перерисовывается,
    // когда любой поиск закончился — свой, начатый плеером при открытии трека, или повторный
    _lyrics = app.lyrics..addListener(_onLyrics);
    // Посчитались точные тайминги слов — перерисовываем караоке
    _karaoke = app.karaoke..addListener(_onLyrics);
    WidgetsBinding.instance.addPostFrameCallback((_) => _request());
  }

  KaraokeService? _karaoke;

  @override
  void dispose() {
    _player?.position.removeListener(_wake);
    _player?.removeListener(_wake);
    _lyrics?.removeListener(_onLyrics);
    _karaoke?.removeListener(_onLyrics);
    _ticker.dispose();
    _active.dispose();
    super.dispose();
  }

  void _onLyrics() {
    if (mounted) setState(() {});
  }

  /// Просим текст, если его ещё нет и никто его сейчас не ищет
  Future<void> _request({bool refresh = false}) async {
    final lyrics = _lyrics, p = _player;
    if (lyrics == null || p == null || !mounted) return;
    final t = widget.track;
    if (!refresh && lyrics.loading(t)) return;
    final d = await _waitDuration(p, const Duration(seconds: 4));
    if (!mounted) return;
    try {
      await lyrics.forTrack(t, d, refresh: refresh);
    } catch (_) {
      return; // покажем «не отвечает» с кнопкой повтора
    }
    // Искали, не зная длительности, и не нашли — дождёмся её и попробуем ещё раз
    if (d == Duration.zero && mounted) {
      final d2 = await _waitDuration(p, const Duration(seconds: 15));
      if (d2 > Duration.zero && mounted) {
        try {
          await lyrics.forTrack(t, d2);
        } catch (_) {}
      }
    }
  }

  /// Длительность помогает выбрать правильную версию текста. При стриминге с Диска
  /// она появляется не сразу, поэтому ждём её по событию плеера, а не фиксированное время.
  static Future<Duration> _waitDuration(PlayerController p, Duration limit) async {
    if (p.duration > Duration.zero) return p.duration;
    final done = Completer<Duration>();
    void check() {
      if (p.duration > Duration.zero && !done.isCompleted) done.complete(p.duration);
    }

    p.addListener(check);
    try {
      return await done.future.timeout(limit, onTimeout: () => p.duration);
    } finally {
      p.removeListener(check);
    }
  }

  /// Когда строка на самом деле начинается. В LRCLIB отметки часто стоят чуть раньше пения;
  /// если Whisper знает время первого слова — строка переключается по нему
  List<Duration>? _starts;
  final int _offMs = 0; // Ж7: поправка времени текста (мс); ручного сдвига больше нет

  int _lineAt(Lyrics ly, {int leadMs = 0}) {
    // В панели строку подсвечиваем чуть заранее — читать удобнее. В караоке — ровно в такт, без упреждения.
    // Время — только с общих часов плеера, те же, по которым заливаются слова
    final pos = _player!.now() + (widget.karaoke ? Duration(milliseconds: _offMs + leadMs) : const Duration(milliseconds: 250));
    final starts = _starts;
    if (starts == null || starts.length != ly.lines.length) return ly.indexAt(pos);
    var lo = 0, hi = starts.length - 1, idx = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (starts[mid] <= pos) {
        idx = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return idx;
  }

  /// Позиция или состояние плеера изменились (перемотка, пауза, пуск): проверяем строку сразу и,
  /// если песня играет, снова включаем проверку на каждый кадр
  void _wake() {
    if (!mounted) return;
    _updateIndex();
    if (_player?.playing == true && !_ticker.isActive) _ticker.start();
  }

  void _tick() {
    if (!mounted) return;
    _updateIndex();
    if (_player?.playing != true && _ticker.isActive) _ticker.stop();
  }

  /// Проверка текущей строки: сообщаем только когда она сменилась, и тогда перестраиваются только строки рядом с ней
  Set<int> _settling(Lyrics ly, Duration pos, Set<int> active) {
    if (!_options.has('adaptive') || _options.tuning.release <= 0) return const {};
    final tail = Duration(milliseconds: _options.tuning.release.round());
    return {for (var i = 0; i < ly.lines.length; i++)
      if (!active.contains(i) && ly.lines[i].words?.isNotEmpty == true &&
          ly.lines[i].vocalEnd != null && pos >= ly.lines[i].vocalEnd! &&
          pos < ly.lines[i].vocalEnd! + tail) i};
  }

  void _updateIndex() {
    final ly = _synced, p = _player;
    if (ly == null || p == null) return;
    final i = _lineAt(ly);
    final lead = widget.karaoke ? _lineAt(ly, leadMs: 180) : i;
    final pos = p.now();
    final active = ly.activeIndicesAt(pos);
    _active.set(i, lead, active, _settling(ly, pos, active));
    _follow(math.max(i, lead)); // К3: прокрутка начинается за 180 мс до новой строки
  }

  void _retry() {
    _shown = -2;
    unawaited(_request(refresh: true));
    setState(() {});
  }

  void _follow(int idx) {
    if (idx == _shown || idx < 0 || idx >= _keys.length) return;
    // Человек сам листает текст — не утаскиваем его обратно несколько секунд
    if (DateTime.now().difference(_userScrolledAt) < const Duration(seconds: 4)) return;
    _shown = idx;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || idx >= _keys.length) return;
      final ctx = _keys[idx].currentContext;
      if (ctx != null) {
        // Кинотеатр: текущая строка всегда на середине высоты, и шаг между строками везде одинаковый
        // (раньше первая строка стояла по центру, а остальные выше, и между первой и второй был большой скачок)
        Scrollable.ensureVisible(ctx,
            alignment: widget.big ? 0.5 : 0.35,
            duration: Duration(milliseconds: _options.has('spring') ? (350 + 350 * _options.intensity).round() : 350),
            curve: _options.has('spring') ? LyricsSpringCurve(_options.has('adaptive') ? _options.tuning.get('spring') : 6) : Curves.easeOutCubic);
      }
    });
  }

  bool _onScroll(UserScrollNotification n) {
    if (n.direction != ScrollDirection.idle) _userScrolledAt = DateTime.now();
    return false;
  }

  Future<void> _configure() async {
    final app = Services.of(context);
    var draft = LiveLyricsOptions.read(app.settings.view);
    final value = await showDialog<LiveLyricsOptions>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, change) {
        void set({bool? enabled, String? preset, double? intensity, Set<String>? selected, AdaptiveLyricsTuning? tuning}) {
          change(() => draft = LiveLyricsOptions(enabled ?? draft.enabled, preset ?? draft.preset,
              intensity ?? draft.intensity, selected ?? draft.selected, tuning: tuning ?? draft.tuning));
        }
        return AlertDialog(
          title: const Text('Cavey Live Lyrics'),
          content: SizedBox(width: 380, child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Живые тексты'),
                  value: draft.enabled, onChanged: (v) => set(enabled: v)),
              const SizedBox(height: 8),
              DropdownButton<String>(isExpanded: true, value: draft.preset,
                items: const [
                  DropdownMenuItem(value: 'classic', child: Text('Classic')),
                  DropdownMenuItem(value: 'fluid', child: Text('Fluid')),
                  DropdownMenuItem(value: 'cavey', child: Text('Cavey Live')),
                  DropdownMenuItem(value: 'cinema', child: Text('Cinema')),
                  DropdownMenuItem(value: 'pulse', child: Text('Pulse')),
                  DropdownMenuItem(value: 'bloom', child: Text('Adaptive Bloom')),
                  DropdownMenuItem(value: 'custom', child: Text('Custom')),
                ],
                onChanged: !draft.enabled ? null : (v) {
                  if (v != null) set(preset: v, selected: v == 'custom' ? draft.selected : LiveLyricsOptions.defaults(v));
                }),
              Text('Интенсивность: ${(draft.intensity * 100).round()}%'),
              Slider(value: draft.intensity, onChanged: draft.enabled ? (v) => set(intensity: v) : null),
              for (final effect in LiveLyricsOptions.effects.entries)
                CheckboxListTile(contentPadding: EdgeInsets.zero, dense: true,
                  title: Text(effect.value), value: draft.selected.contains(effect.key),
                  onChanged: !draft.enabled ? null : (v) {
                    final selected = {...draft.selected};
                    if (v == true) { selected.add(effect.key); } else { selected.remove(effect.key); }
                    set(preset: 'custom', selected: selected);
                  }),
              if (draft.selected.contains('adaptive')) ...[
                const Divider(),
                const Text('Параметры адаптивной анимации', style: TextStyle(fontWeight: FontWeight.w600)),
                for (final entry in AdaptiveLyricsTuning.specs.entries) ...[
                  Text('${entry.value.$1}: ${draft.tuning.get(entry.key).toStringAsFixed(entry.value.$5 < 1 ? 1 : 0)}'),
                  Slider(min: entry.value.$2, max: entry.value.$3, value: draft.tuning.get(entry.key),
                    divisions: ((entry.value.$3 - entry.value.$2) / entry.value.$5).round(),
                    onChanged: draft.enabled ? (v) => set(tuning: draft.tuning.copyWith(key: entry.key, value: v)) : null),
                ],
                CheckboxListTile(contentPadding: EdgeInsets.zero, dense: true, title: const Text('Объединять слоги для акцента'),
                  value: draft.tuning.mergeSyllables, onChanged: draft.enabled ? (v) => set(tuning: draft.tuning.copyWith(mergeSyllables: v == true)) : null),
                CheckboxListTile(contentPadding: EdgeInsets.zero, dense: true, title: const Text('Сохранять темп отдельных слогов'),
                  value: draft.tuning.keepPace, onChanged: draft.enabled ? (v) => set(tuning: draft.tuning.copyWith(keepPace: v == true)) : null),
                CheckboxListTile(contentPadding: EdgeInsets.zero, dense: true, title: const Text('Анимировать буквы бэк-вокала'),
                  value: draft.tuning.animateBackground, onChanged: draft.enabled ? (v) => set(tuning: draft.tuning.copyWith(animateBackground: v == true)) : null),
                TextButton(onPressed: () => set(tuning: const AdaptiveLyricsTuning()), child: const Text('Сбросить параметры Bloom')),
              ],
              const Text('Волна реагирует на удары и громкость аудио; BPM используется до готовности анализа. Тайминги текста не изменяются.',
                style: TextStyle(color: C.faint, fontSize: 12)),
            ],
          ))),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(context, draft), child: const Text('Сохранить')),
          ],
        );
      }),
    );
    if (!mounted || value == null) return;
    value.write(app.settings.view);
    app.lib.viewChanged();
    setState(() {});
  }

  Widget _fade(Widget child) => !widget.big ? child : ShaderMask(
    shaderCallback: (r) => const LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
      stops: [0.0, 0.18, 0.82, 1.0],
    ).createShader(r), blendMode: BlendMode.dstIn, child: child,
  );

  Widget _again() {
    final app = Services.of(context);
    final live = app.settings.viewOf('lyrics.live', '0') == '1';
    final ly = _synced;
    final note = ly == null
        ? null
        : ly.approx
            ? 'Версия текста может отличаться: длительность в базе не совпадает с треком'
            : switch (ly.origin) {
                'betterlyrics' => 'Текст и тайминги: Better Lyrics',
                'amll' => 'Текст и тайминги: AMLL TTML DB',
                'qq' => 'Текст и тайминги: QQ Music / Better Lyrics',
                'kugou' => 'Текст: KuGou / Better Lyrics',
                final String source when source.startsWith('liriqo:') => 'Текст: LiriQo / ' + source.substring(7),
                'musixmatch' => 'Синхронизация слов: Musixmatch',
                'ultrastar' => 'Слоги из файла UltraStar рядом с треком',
                'ass' => 'Слоги из файла .ass рядом с треком',
                'lrc' => 'Текст из файла рядом с треком или из самого трека',
                _ => null,
              };
    return Align(
      alignment: Alignment.centerRight,
      child: PopupMenuButton<String>(
        tooltip: 'Настройки текста',
        icon: const Icon(Icons.more_horiz, color: C.faint),
        onSelected: (value) {
          if (value == 'retry') _retry();
          if (value == 'settings') unawaited(_configure());
          if (value == 'live') {
            app.settings.view['lyrics.live'] = live ? '0' : '1';
            app.lib.viewChanged();
            setState(() {});
          }
        },
        itemBuilder: (_) => [
          CheckedPopupMenuItem(value: 'live', checked: live, child: const Text('Живые тексты')),
          const PopupMenuItem(value: 'settings', child: Text('Настроить эффекты…')),
          const PopupMenuItem(value: 'retry', child: Text('Искать текст заново')),
          if (note != null) PopupMenuItem<String>(enabled: false, child: Text(note)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    final lyrics = app.lyrics;
    _options = LiveLyricsOptions.read(app.settings.view, reducedMotion: MediaQuery.of(context).disableAnimations);
    final t = widget.track;
    if (!lyrics.known(t)) {
      _synced = null;
      if (lyrics.failed(t) && !lyrics.loading(t)) {
        return _Note('Сервисы текстов сейчас недоступны.', onRetry: _retry);
      }
      return const Padding(
        padding: EdgeInsets.fromLTRB(22, 12, 22, 0),
        child: Align(alignment: Alignment.topLeft, child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    final ly = lyrics.cached(t);
    _synced = (ly != null && ly.synced) ? ly : null;
    if (ly == null) return _Note('Текст этой песни не нашёлся в доступных базах.', onRetry: _retry);
    if (ly.instrumental) return _Note('Это инструментальная композиция, слов нет.', onRetry: _retry);
    if (!ly.synced) {
      return Column(children: [_again(), Expanded(child: _fade(ListView(padding: const EdgeInsets.fromLTRB(22, 4, 22, 32), children: [
        for (final l in ly.lines)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(l.text, style: TextStyle(color: C.muted, fontSize: widget.big ? 24 : 15, height: 1.5, fontWeight: widget.big ? FontWeight.w700 : null)),
          ),
        _PlainTiming(track: t, lyrics: ly), // Л4
      ])))]);
    }
    if (_keysTrack != t.id) {
      _keysTrack = t.id;
      _keys = [];
    }
    while (_keys.length < ly.lines.length) {
      _keys.add(GlobalKey());
    }
    // Анимация — по тому, что дал источник текста: время слогов — по слогам, время слов — по словам,
    // только время строк — по строкам. Своё время слов (Whisper, разбивка на слоги) не подставляем,
    // ручного сдвига времени больше нет
    _starts = widget.karaoke
        ? KaraokeAligner.lineStarts([for (final l in ly.lines) l.at!], [
            for (var i = 0; i < ly.lines.length; i++)
              () {
                final w = ly.lines[i].words;
                return w == null || w.isEmpty ? null : w.first.start;
              }(),
          ])
        : null;
    if (!identical(_builtFor, ly)) {
      // Другой текст (или другой трек): строки создаются заново, текущая строка и прокрутка определяются с нуля
      _builtFor = ly;
      _shown = -2;
      final pos = app.player.now();
      final active = ly.activeIndicesAt(pos);
      _active.reset(_lineAt(ly), widget.karaoke ? _lineAt(ly, leadMs: 180) : _lineAt(ly), active, _settling(ly, pos, active));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _updateIndex();
      if (_player?.playing == true && !_ticker.isActive) _ticker.start();
    });

    final agents = <String>[
      for (final l in ly.lines) if (!l.background && l.speaker != null) l.speaker!,
    ].toSet().toList();
    return Column(children: [
      _again(),
      Expanded(child: _fade(NotificationListener<UserScrollNotification>(
      onNotification: _onScroll,
      child: LayoutBuilder(builder: (context, box) => ScrollConfiguration(
        // В кинотеатре полоса прокрутки у текста не нужна
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: SingleChildScrollView(
        // В кинотеатре сверху и снизу пустое место: и первая, и последняя строки могут встать на середину высоты
        padding: EdgeInsets.fromLTRB(
            14,
            widget.big && box.maxHeight.isFinite ? math.max(4.0, box.maxHeight * 0.5 - 31) : 4,
            14,
            widget.big && box.maxHeight.isFinite ? math.max(200.0, box.maxHeight * 0.5) : 200),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var i = 0; i < ly.lines.length; i++)
            _LyricLine(
              key: ValueKey('${t.id}:$i'),
              index: i,
              active: _active,
              ly: ly,
              big: widget.big,
              karaoke: widget.karaoke || _options.enabled,
              options: _options,
              right: _options.has('duet') && agents.length > 1 && ly.lines[i].speaker != null && agents.indexOf(ly.lines[i].speaker!) % 2 == 1,
              player: app.player,
              itemKey: _keys[i],
              onTap: () {
                _userScrolledAt = DateTime(0); // клик по строке — снова следим за песней
                app.player.seek(ly.lines[i].at!);
              },
            ),
        ]),
      ))),
    ))),
    ]);
  }
}

/// Одна строка текста. Подписана на номер текущей строки и перестраивается, только когда её положение относительно
/// текущей изменилось в пределах окна ±5; дальние строки не перестраиваются совсем.
/// Размытие — только у строк в окне ±4, у остальных одна прозрачность; каждая строка в своём RepaintBoundary
class _LyricLine extends StatefulWidget {
  final int index;
  final _ActiveLine active;
  final Lyrics ly;
  final bool big;
  final bool karaoke;
  final LiveLyricsOptions options;
  final bool right;
  final PlayerController player;
  final GlobalKey itemKey;
  final VoidCallback onTap;
  const _LyricLine({
    super.key,
    required this.index,
    required this.active,
    required this.ly,
    required this.big,
    required this.karaoke,
    required this.options,
    required this.right,
    required this.player,
    required this.itemKey,
    required this.onTap,
  });

  @override
  State<_LyricLine> createState() => _LyricLineState();
}

class _LyricLineState extends State<_LyricLine> {
  late int _bucket;

  int _bucketOf() => widget.active.singing.contains(widget.index) ? 0 :
      widget.active.settling.contains(widget.index) ? 6 :
      (widget.index == widget.active.idx ? -1 : math.max(-5, math.min(5, widget.index - widget.active.idx)));

  @override
  void initState() {
    super.initState();
    _bucket = _bucketOf();
    widget.active.addListener(_onActive);
  }

  @override
  void didUpdateWidget(_LyricLine old) {
    super.didUpdateWidget(old);
    if (!identical(old.active, widget.active)) {
      old.active.removeListener(_onActive);
      widget.active.addListener(_onActive);
    }
    _bucket = _bucketOf();
  }

  @override
  void dispose() {
    widget.active.removeListener(_onActive);
    super.dispose();
  }

  void _onActive() {
    final b = _bucketOf();
    if (b == _bucket || !mounted) return;
    setState(() => _bucket = b);
  }

  /// К2: текущая строка в полный размер, остальные тем меньше, прозрачнее и размытее, чем дальше от неё
  Widget _focus(int offset, Widget child) {
    // Размываются все строки, кроме текущей: дальние — так же, как четвёртая (раньше дальше четвёртой размытие пропадало)
    final d = math.min(offset.abs(), 4).toDouble();
    if (offset.abs() > 5) return Opacity(opacity: 0.85, child: child);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: d),
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutBack,
      child: child,
      builder: (context, v, child) {
        final k = v.clamp(0.0, 4.0);
        final strength = widget.options.intensity;
        final scale = 1 - (k <= 0 ? 0.0 : (0.06 + 0.005 * math.min(k, 4)) * strength);
        final sigma = k < 1 ? 0.0 : math.min(3.0, 0.8 + 0.7 * (k - 1)) * strength;
        Widget w = Transform.scale(scale: scale, alignment: widget.right ? Alignment.centerRight : Alignment.centerLeft, child: child);
        if (sigma > 0.05) {
          w = ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.decal), child: w);
        }
        return w;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.index;
    final off = i - widget.active.idx;
    final line = widget.ly.lines[i];
    final words = line.words ?? const <KWord>[];
    final big = widget.big;
    final now = widget.active.singing.contains(i);
    final tail = widget.active.settling.contains(i);
    final Widget row = InkWell(
      key: widget.itemKey,
      borderRadius: BorderRadius.circular(8),
      onTap: widget.onTap,
      child: Padding(
        padding: EdgeInsets.fromLTRB(widget.right ? 8 : (line.background ? 26 : 8), big ? 10 : 6, widget.right && line.background ? 26 : 8, big ? 10 : 6),
        child: AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 250),
          style: TextStyle(
            fontSize: line.background ? (big ? 25 : 15) : (big ? 34 : 19),
            fontStyle: line.background ? FontStyle.italic : FontStyle.normal,
            height: big ? 1.25 : 1.35,
            fontWeight: big ? FontWeight.w700 : FontWeight.w600,
            letterSpacing: big ? -0.4 : null,
            color: now || tail ? C.text : (off < 0 ? (big ? const Color(0x4DFFFFFF) : C.faint) : (big ? const Color(0x80FFFFFF) : C.muted)),
          ),
          child: widget.karaoke && (now || tail) && line.text.isNotEmpty && words.isNotEmpty
              ? KaraokeText(text: line.text, words: words, player: widget.player, options: widget.options, right: widget.right, background: line.background)
              : Text(line.text.isEmpty ? '♪' : line.text, textAlign: widget.right ? TextAlign.right : TextAlign.left),
        ),
      ),
    );
    final lines = widget.ly.lines;
    return RepaintBoundary(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        widget.options.has('depth') ? _focus(now || tail ? 0 : (off == 0 ? 1 : off), row) : row,
        // К4: долгий проигрыш между строками — три дышащие точки
        if (widget.options.has('breaks') && widget.karaoke && i == widget.active.idx && !line.background && i + 1 < lines.length && lines[i + 1].at != null)
          _BreakDots(words: words, end: line.vocalEnd, next: lines[i + 1].at!, player: widget.player, intensity: widget.options.intensity, gapSeconds: widget.options.has('adaptive') ? widget.options.tuning.get('gap') : 4),
      ]),
    );
  }
}

/// К4: если до следующей строки больше 4 секунд без слов, показываем три точки, которые заполняются к её началу.
/// Время берёт с общих часов плеера и обновляется на каждый кадр, пока песня играет
class _BreakDots extends StatefulWidget {
  final List<KWord> words;
  final Duration next;
  final PlayerController player;
  final Duration? end;
  final double intensity;
  final double gapSeconds;
  const _BreakDots({required this.words, required this.end, required this.next, required this.player, required this.intensity, required this.gapSeconds});

  @override
  State<_BreakDots> createState() => _BreakDotsState();
}

class _BreakDotsState extends State<_BreakDots> with CappedTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);

  @override
  void initState() {
    super.initState();
    widget.player.addListener(_wake);
    widget.player.position.addListener(_wake);
    if (widget.player.playing) _ticker.start();
  }

  @override
  void dispose() {
    widget.player.removeListener(_wake);
    widget.player.position.removeListener(_wake);
    _ticker.dispose();
    super.dispose();
  }

  void _wake() {
    if (!mounted) return;
    if (widget.player.playing && !_ticker.isActive) _ticker.start();
    setState(() {});
  }

  void _onTick(Duration _) {
    if (!mounted) return;
    setState(() {});
    if (!widget.player.playing) _ticker.stop();
  }

  @override
  Widget build(BuildContext context) {
    final words = widget.words;
    final from = widget.end ?? (words.isEmpty ? null : words.last.end);
    if (from == null) return const SizedBox.shrink();
    final next = widget.next;
    if (next - from < Duration(milliseconds: (widget.gapSeconds * 1000).round())) return const SizedBox.shrink();
    final p = widget.player.now();
    if (p < from) return const SizedBox.shrink();
    final prog = ((p - from).inMilliseconds / (next - from).inMilliseconds).clamp(0.0, 1.0);
    final breathe = 1 + 0.15 * widget.intensity * math.sin(p.inMilliseconds / 350);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: Row(children: [
        for (var k = 0; k < 3; k++)
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Transform.scale(
              scale: breathe,
              child: Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.25 + 0.75 * (prog * 3 - k).clamp(0.0, 1.0)),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// Строка в режиме караоке: тусклый текст, поверх — яркий, слова (или слоги) открываются каждое
/// в своё время. Перенос на несколько строк учитывается. Время берётся с общих часов плеера
/// (PlayerController.now), поэтому заливка движется плавно между событиями позиции и совпадает со сменой строки
class KaraokeText extends StatefulWidget {
  final String text;
  final List<KWord> words;
  final PlayerController player;
  final int shiftMs; // Ж7: поправка времени
  final LiveLyricsOptions? options;
  final bool right, background;
  const KaraokeText({super.key, required this.text, required this.words, required this.player, this.shiftMs = 0, this.options, this.right = false, this.background = false});

  @override
  State<KaraokeText> createState() => _KaraokeTextState();
}

class _KaraokeTextState extends State<KaraokeText> with CappedTickerProviderStateMixin {
  // И5: раскладку текста и прямоугольники слов считаем один раз на текст, стиль и ширину;
  // каждый кадр меняется только степень заливки, а перерисовывается один CustomPaint
  final ValueNotifier<int> _frame = ValueNotifier(0);
  late final Ticker _ticker = createTicker(_onTick);
  Duration _lastFrame = Duration.zero;

  _Layout? _layout;
  String? _layoutKey;
  List<KWord>? _layoutWords;

  @override
  void initState() {
    super.initState();
    widget.player.position.addListener(_wake);
    widget.player.addListener(_wake);
    _ticker.start();
  }

  /// Перемотали назад внутри строки или сняли с паузы — заливка снова должна двигаться
  void _wake() {
    if (_ticker.isActive || !mounted) return;
    _lastFrame = Duration.zero; // после остановки счёт времени тикера начинается с нуля
    _ticker.start();
  }

  @override
  void dispose() {
    widget.player.position.removeListener(_wake);
    widget.player.removeListener(_wake);
    _ticker.dispose();
    _frame.dispose();
    _layout?.dispose();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    // не чаще 60 кадров в секунду, даже на мониторе 144 Гц
    if (elapsed - _lastFrame < const Duration(milliseconds: 16)) return;
    _lastFrame = elapsed;
    _frame.value++;
    // На паузе после последней перерисовки кадры больше не нужны: нагрузка на процессор падает до нуля
    if (!widget.player.playing) _ticker.stop();
  }

  Duration _now() => widget.player.now() + Duration(milliseconds: widget.shiftMs);

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style;
    return LayoutBuilder(builder: (context, box) {
      final scaler = MediaQuery.textScalerOf(context);
      final key = '${widget.text}|${box.maxWidth}|${style.fontSize}|${style.fontWeight}|${style.height}|${style.letterSpacing}|${scaler.hashCode}|${widget.options?.signature}|${widget.right}|${widget.background}|${style.color}|${style.fontStyle}';
      if (_layoutKey != key || _layout == null || !identical(_layoutWords, widget.words)) {
        _layout?.dispose();
        _layout = _Layout.build(widget.text, widget.words, style, box.maxWidth, Directionality.of(context), scaler, widget.right, widget.options, widget.background);
        _layoutKey = key;
        _layoutWords = widget.words;
        _wake();
      }
      final l = _layout!;
      return CustomPaint(
        size: Size(box.maxWidth, l.height),
        painter: _KaraokePainter(l, widget.words, _now, _frame, widget.options, () => BeatTracker.of(widget.player).now(), () {
          final track = widget.player.current;
          return track == null ? null : widget.player.tempoOf?.call(track);
        }, () {
          if (_ticker.isActive) _ticker.stop();
        }),
      );
    });
  }
}

/// Раскладка строки: тексты (тусклый, яркий, свечение, мягкий край) и прямоугольники каждого слова
class _Layout {
  final TextPainter dim, bright, glow, edge;
  final List<List<Rect>> wordBoxes;
  final Map<int, List<(AdaptiveGlyph, List<Rect>)>> glyphs;
  final double height, fontSize;

  /// Ширина мягкого края заливки (около полбуквы)
  final double edgeWidth;

  /// Когда спето последнее слово
  final Duration endAll;

  /// Готовая картинка полностью спетой строки: когда строка спета целиком, она больше не пересчитывается
  ui.Picture? finished;
  _Layout(this.dim, this.bright, this.glow, this.edge, this.wordBoxes, this.glyphs, this.height, this.fontSize, this.edgeWidth, this.endAll);

  static _Layout build(String text, List<KWord> words, TextStyle style, double maxWidth, TextDirection dir, TextScaler scaler, bool right, LiveLyricsOptions? options, bool background) {
    TextPainter make(TextStyle st) => TextPainter(text: TextSpan(text: text, style: st), textDirection: dir, textScaler: scaler, textAlign: right ? TextAlign.right : TextAlign.left)
      ..layout(minWidth: maxWidth, maxWidth: maxWidth);
    final fontSize = style.fontSize ?? 20;
    final tuning = options?.has('adaptive') == true ? options!.tuning : null;
    final edgeWidth = fontSize * (tuning == null ? 0.35 : tuning.get('edge') / 100); // К1: мягкий край заливки шириной около полбуквы
    final dim = make(style.copyWith(color: style.color?.withValues(alpha: 0.35)));
    final bright = make(style.copyWith(color: Colors.white));
    final glow = make(style.copyWith(
      foreground: Paint()
        ..color = Colors.white.withValues(alpha: tuning == null ? 0.4 : (tuning.get('glow') / 100 * (options?.intensity ?? 1)).clamp(0.0, 1.0).toDouble())
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, tuning == null ? 7 : math.max(1.0, fontSize * 0.17)),
    ));
    // Мягкий край без saveLayer: яркий текст с градиентной прозрачностью в шейдере. Градиент задан у нуля (от -edgeWidth до 0),
    // а при рисовании холст сдвигается на положение края, так что шейдер едет вместе с ним
    final edge = make(style.copyWith(
      foreground: Paint()..shader = ui.Gradient.linear(Offset(-edgeWidth, 0), Offset.zero, [Colors.white, const Color(0x00FFFFFF)]),
    ));
    final boxes = <List<Rect>>[];
    var end = Duration.zero;
    for (final w in words) {
      if (w.end > end) end = w.end;
      if (w.start > end) end = w.start;
      final from = w.from.clamp(0, text.length), to = w.to.clamp(0, text.length);
      if (to <= from) {
        boxes.add(const []);
        continue;
      }
      boxes.add([
        for (final b in bright.getBoxesForSelection(TextSelection(baseOffset: from, extentOffset: to)))
          Rect.fromLTRB(b.left, b.top - 2, b.right, b.bottom + 2),
      ]);
    }
    final glyphs = <int, List<(AdaptiveGlyph, List<Rect>)>>{};
    if (tuning != null) {
      for (final entry in planAdaptiveGlyphs(text, words, tuning, background: background).entries) {
        final planned = <(AdaptiveGlyph, List<Rect>)>[];
        for (final g in entry.value) {
          final rects = bright.getBoxesForSelection(TextSelection(baseOffset: g.from, extentOffset: g.to));
          if (rects.isEmpty) { planned.clear(); break; }
          planned.add((g, [for (final b in rects) Rect.fromLTRB(b.left,b.top-2,b.right,b.bottom+2)]));
        }
        if (planned.isNotEmpty) glyphs[entry.key] = planned;
      }
    }
    return _Layout(dim, bright, glow, edge, boxes, glyphs, bright.height, fontSize, edgeWidth, end);
  }

  void dispose() {
    dim.dispose();
    bright.dispose();
    glow.dispose();
    edge.dispose();
    finished?.dispose();
    finished = null;
  }
}

class _KaraokePainter extends CustomPainter {
  final _Layout l;
  final List<KWord> words;
  final Duration Function() now;
  final VoidCallback onDone;
  final LiveLyricsOptions? options;
  final (double, double) Function() audio;
  final double? Function() bpm;
  bool has(String effect) => options?.has(effect) ?? false;
  double get strength => options?.intensity ?? 0;
  _KaraokePainter(this.l, this.words, this.now, Listenable repaint, this.options, this.audio, this.bpm, this.onDone) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    final t = now();
    // Строка спета целиком: рисуем записанную картинку, ничего не пересчитывая
    final tuning = has('adaptive') ? options!.tuning : null;
    final settle = tuning == null || l.glyphs.isEmpty ? Duration.zero : Duration(milliseconds: tuning.release.round());
    if (words.isNotEmpty && t >= l.endAll + settle) {
      canvas.drawPicture(l.finished ??= _record());
      WidgetsBinding.instance.addPostFrameCallback((_) => onDone());
      return;
    }
    final animated = <int>{};
    final bloom = <int>{};
    if (tuning != null && (has('scale') || has('emphasis') || has('glow'))) {
      for (final e in l.glyphs.entries) {
        final g = e.value.first.$1;
        if (t >= g.groupStart && t < g.groupEnd + settle) { bloom.add(e.key); animated.add(e.key); }
      }
    }
    if (has('scale') || has('emphasis') || has('rhythm')) {
      for (var k = 0; k < words.length; k++) {
        final w = words[k];
        if (!bloom.contains(k) && t >= w.start && t < w.end && (has('rhythm') || (tuning == null && (w.end - w.start).inMilliseconds >= 650))) animated.add(k);
      }
    }
    // Leave animated segments blank in the base pass; paint transformed glyphs separately.
    canvas.save();
    if (animated.isNotEmpty) {
      final animatedArea = Path();
      for (final k in animated) {
        if (bloom.contains(k)) {
          for (final item in l.glyphs[k]!) { for (final r in item.$2) { animatedArea.addRect(r); } }
        } else { for (final r in l.wordBoxes[k]) { animatedArea.addRect(r); } }
      }
      canvas.clipPath(Path.combine(ui.PathOperation.difference, Path()..addRect(Offset.zero & size), animatedArea));
    }
    l.dim.paint(canvas, Offset.zero);
    canvas.restore();
    // Все целиком спетые слова и их твёрдая часть — в один путь: один clipPath и одна отрисовка яркого текста
    final bright = Path();
    final glowArea = Path(); // целиком спетое — для свечения
    final soft = <Rect>[]; // мягкий край у слова, которое поют сейчас
    var hasBright = false, hasGlow = false;
    for (var k = 0; k < words.length; k++) {
      final w = words[k];
      final f = w.end <= w.start ? (t >= w.start ? 1.0 : 0.0) : ((t - w.start).inMilliseconds / (w.end - w.start).inMilliseconds).clamp(0.0, 1.0);
      if (f <= 0 || animated.contains(k)) continue;
      final boxes = l.wordBoxes[k];
      var left = boxes.fold<double>(0, (a, b) => a + b.width) * f;
      for (final r in boxes) {
        if (left <= 0) break;
        final bw = math.min(left, r.width);
        left -= r.width;
        if (bw >= r.width - 0.5) {
          bright.addRect(r);
          glowArea.addRect(r.inflate(2));
          hasBright = hasGlow = true;
        } else {
          final x = r.left + bw;
          if (!has('fluid') && options?.enabled == true) {
            bright.addRect(Rect.fromLTRB(r.left, r.top, x, r.bottom));
            hasBright = true;
            continue;
          }
          final solidTo = x - l.edgeWidth;
          if (solidTo > r.left) {
            bright.addRect(Rect.fromLTRB(r.left, r.top, solidTo, r.bottom));
            hasBright = true;
          }
          soft.add(Rect.fromLTRB(math.max(r.left, solidTo), r.top, x, r.bottom));
        }
      }
    }
    if (hasBright) {
      canvas.save();
      canvas.clipPath(bright);
      l.bright.paint(canvas, Offset.zero);
      canvas.restore();
    }
    for (final r in soft) {
      if (r.width <= 0) continue;
      canvas.save();
      canvas.clipRect(r);
      canvas.translate(r.right, 0);
      l.edge.paint(canvas, Offset(-r.right, 0));
      canvas.restore();
    }
    if (bloom.isNotEmpty && tuning != null) {
      for (final k in bloom) {
        for (final (g, boxes) in l.glyphs[k]!) {
          final envelope = g.envelopeAt(t, tuning) * strength;
          final force = tuning.strength(g.groupMs);
          final scale = has('scale') ? 1 + tuning.get('scale') / 100 * force * envelope : 1.0;
          final lift = has('emphasis') ? -l.fontSize * tuning.get('lift') / 100 * envelope : 0.0;
          final fill = g.fillAt(t);
          for (final r in boxes) {
            final offset = (g.ordinal - (g.count - 1) / 2) * (scale - 1) * l.fontSize * 0.3;
            canvas.save();
            canvas.translate(r.center.dx + offset, r.center.dy + lift);
            canvas.scale(scale);
            canvas.translate(-r.center.dx, -r.center.dy);
            if (has('glow') && fill > 0 && envelope > 0.01) {
              canvas.save();
              canvas.clipRect(r.inflate(l.fontSize * 0.12));
              canvas.saveLayer(r.inflate(l.fontSize * 0.2), Paint()..color = Colors.white.withValues(alpha: envelope.clamp(0.0, 1.0).toDouble()));
              l.glow.paint(canvas, Offset.zero);
              canvas.restore();
              canvas.restore();
            }
            canvas.clipRect(r);
            l.dim.paint(canvas, Offset.zero);
            if (fill > 0) {
              canvas.save();
              final x = r.left + r.width * fill;
              if (has('fluid') && fill < 1) {
                final hard = math.max(r.left, x - l.edgeWidth);
                if (hard > r.left) {
                  canvas.save(); canvas.clipRect(Rect.fromLTRB(r.left,r.top,hard,r.bottom));
                  l.bright.paint(canvas, Offset.zero); canvas.restore();
                }
                canvas.clipRect(Rect.fromLTRB(hard,r.top,x,r.bottom));
                canvas.translate(x, 0); l.edge.paint(canvas, Offset(-x,0));
              } else {
                canvas.clipRect(Rect.fromLTRB(r.left,r.top,x,r.bottom)); l.bright.paint(canvas, Offset.zero);
              }
              canvas.restore();
            }
            canvas.restore();
          }
        }
      }
    }
    if (animated.any((k) => !bloom.contains(k))) {
      final rhythm = has('rhythm');
      final (hit, level) = rhythm ? audio() : (0.0, 0.0);
      final actual = hit > 0.001 || level > 0.001;
      final tempo = rhythm && !actual ? bpm() : null;
      final beat = actual ? t.inMilliseconds / 95.0 : (tempo != null && tempo.isFinite && tempo > 20 && tempo < 350
          ? t.inMilliseconds * tempo / 60000 * 2 * math.pi : null);
      final amplitude = actual ? (0.3 * level + 0.7 * hit).clamp(0.0, 1.0).toDouble() : (beat != null ? 0.35 : 0.0);
      for (final k in animated) {
        if (bloom.contains(k)) continue;
        final w = words[k];
        final duration = (w.end - w.start).inMilliseconds;
        if (duration <= 0) continue;
        final phase = ((t - w.start).inMilliseconds / duration).clamp(0.0, 1.0).toDouble();
        final pulse = duration >= 650 ? math.sin(math.pi * phase) * strength : 0.0;
        final scale = has('scale') ? 1 + 0.08 * pulse : 1.0;
        final lift = has('emphasis') ? -3.0 * pulse : 0.0;
        var left = l.wordBoxes[k].fold<double>(0, (a, r) => a + r.width) * phase;
        for (final r in l.wordBoxes[k]) {
          final width = math.min(math.max(left, 0.0), r.width);
          left -= r.width;
          // Slice into small glyph-width regions for a travelling wave. No timing is changed.
          final slices = beat == null ? 1 : math.max(1, math.min(48, (r.width / (l.fontSize * 0.5)).ceil()));
          for (var j = 0; j < slices; j++) {
            final x = r.left + r.width * j / slices;
            final right = r.left + r.width * (j + 1) / slices;
            final section = Rect.fromLTRB(x, r.top, right, r.bottom);
            final wave = beat == null ? 0.0 : math.sin(beat - x / l.fontSize * 0.8) * 4.0 * strength * amplitude;
            canvas.save();
            canvas.translate(r.center.dx, r.center.dy + lift + wave);
            canvas.scale(scale);
            canvas.translate(-r.center.dx, -r.center.dy);
            canvas.clipRect(section);
            l.dim.paint(canvas, Offset.zero);
            if (r.left + width > x) {
              canvas.clipRect(Rect.fromLTRB(x, r.top, math.min(right, r.left + width), r.bottom));
              l.bright.paint(canvas, Offset.zero);
              if (has('glow') || (has('emphasis') && pulse > 0)) l.glow.paint(canvas, Offset.zero);
            }
            canvas.restore();
          }
        }
      }
    }
    // К1: спетое слегка светится
    if (has('glow') && hasGlow) {
      canvas.save();
      canvas.clipPath(glowArea);
      l.glow.paint(canvas, Offset.zero);
      canvas.restore();
    }
  }

  /// Полностью спетая строка, записанная в картинку: тусклый текст, яркие слова и свечение
  ui.Picture _record() {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    l.dim.paint(c, Offset.zero);
    final bright = Path(), glowArea = Path();
    for (final boxes in l.wordBoxes) {
      for (final r in boxes) {
        bright.addRect(r);
        glowArea.addRect(r.inflate(2));
      }
    }
    c.save();
    c.clipPath(bright);
    l.bright.paint(c, Offset.zero);
    c.restore();
    if (has('glow')) {
      c.save();
      c.clipPath(glowArea);
      l.glow.paint(c, Offset.zero);
      c.restore();
    }
    return rec.endRecording();
  }

  @override
  bool shouldRepaint(_KaraokePainter old) => !identical(old.l, l) || old.words != words || old.options?.signature != options?.signature;
}

/// Л4: текст есть, а времени нет — предложить расставить время строк по звуку (Whisper)
class _PlainTiming extends StatefulWidget {
  final Track track;
  final Lyrics lyrics;
  const _PlainTiming({required this.track, required this.lyrics});

  @override
  State<_PlainTiming> createState() => _PlainTimingState();
}

class _PlainTimingState extends State<_PlainTiming> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: app.karaoke,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('У этого текста нет времени строк.', style: TextStyle(color: C.faint, fontSize: 12)),
          TextButton.icon(
            onPressed: _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    try {
                      final ok = await app.karaoke.timePlain(widget.track, widget.lyrics, app.lyrics);
                      if (!ok && mounted) app.lib.messages.add('Не получилось расставить время строк');
                    } catch (e) {
                      app.lib.messages.add('Не получилось: ${'$e'.replaceFirst('Exception: ', '')}');
                    } finally {
                      if (mounted) setState(() => _busy = false);
                    }
                  },
            icon: _busy
                ? const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.timer_outlined, size: 16),
            label: Text(_busy && app.karaoke.status.isNotEmpty ? app.karaoke.status : 'Расставить время по звуку'),
          ),
        ]),
      ),
    );
  }
}

