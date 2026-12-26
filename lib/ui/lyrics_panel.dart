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
import 'karaoke_render.dart';
import 'accounts_view.dart' show GlassSelect;
import 'glass_popup.dart';
import 'theme.dart';

/// Панель справа с текстом песни. Синхронный текст подсвечивается по ходу трека,
/// клик по строке перематывает к ней.
class LyricsPanel extends StatefulWidget {
  const LyricsPanel({super.key});
  @override
  State<LyricsPanel> createState()=>_LyricsPanelState();
}
class _LyricsPanelState extends State<LyricsPanel>{
  var body=GlobalKey<_LyricsBodyState>(); String? bodyId;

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
          if(bodyId!=t?.id){bodyId=t?.id;body=GlobalKey<_LyricsBodyState>();}
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 18, 8, 8),
              child: Row(children: [
                Expanded(child: Text('Текст песни', style: display(16))),
                if(t!=null)Builder(builder:(anchor)=>IconButton(tooltip:'Настройки текста',icon:const Icon(Icons.more_horiz_rounded),onPressed:()=>body.currentState?._openLyricsMenu(anchor))),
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
                  : KeyedSubtree(key:ValueKey(t.id),child:LyricsBody(key:body,track:t,inPanel:true)),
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
  final bool inPanel;
  const LyricsBody({super.key, required this.track,this.inPanel=false, this.big = false, this.karaoke = false});
  @override
  State<LyricsBody> createState() => _LyricsBodyState();
}

class _LyricsBodyState extends State<LyricsBody> {
  PlayerController? _player;
  LyricsService? _lyrics;
  Lyrics? _synced;
  List<GlobalKey> _keys = [];
  String? _keysTrack;
  int _shown = -2;
  bool _initialFollow = true;
  DateTime _userScrolledAt = DateTime(0);
  final _active = _ActiveLine();
  Lyrics? _builtFor;
  LiveLyricsOptions _options = LiveLyricsOptions(false, 'cavey', 0.65, LiveLyricsOptions.defaults('cavey'));
  Timer? _lineTimer;
  bool _visible = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.of(context);
    if (_player != null) {
      _syncLineTimer();
      return;
    }
    final app = Services.of(context);
    // Line checks use a clock timer, not vsync. An unchanged line must not
    // cause a new Flutter/GPU frame. Real seek and pause events still wake it.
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
    _lineTimer?.cancel();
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

  void _wake() {
    if (!mounted) return;
    if (_visible) _updateIndex();
    _syncLineTimer();
  }

  void _syncLineTimer() {
    final run = mounted && _visible && _synced != null &&
        _player?.playing == true && _player?.buffering == false;
    if (!run) {
      _lineTimer?.cancel();
      _lineTimer = null;
    } else {
      _lineTimer ??= Timer.periodic(const Duration(milliseconds: 33), (_) {
        if (mounted && _visible) _updateIndex();
        _syncLineTimer();
      });
    }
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
    final lyrics = _builtFor;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(lyrics, _builtFor) || idx != _shown || idx >= _keys.length) return;
      final ctx = _keys[idx].currentContext;
      if (ctx == null) {
        _shown = -2;
        return;
      }
      // Opening the panel or loading a different lyric should position it
      // immediately. Only subsequent line changes animate.
      final initial = _initialFollow;
      unawaited(Scrollable.ensureVisible(ctx,
          alignment: widget.big ? 0.5 : 0.35,
          duration: initial ? Duration.zero : Duration(milliseconds: _options.has('spring') ? (350 + 350 * _options.intensity).round() : 350),
          curve: _options.has('spring') ? LyricsSpringCurve(_options.has('adaptive') ? _options.tuning.get('spring') : 6) : Curves.easeOutCubic));
      if (initial) setState(() => _initialFollow = false);
    });
    // The first follow may be requested from a post-frame callback while
    // playback is paused. Ensure that its own callback gets a frame.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _onScroll(UserScrollNotification n) {
    if (n.depth == 0 && n.direction != ScrollDirection.idle &&
        (!_initialFollow || math.max(_active.idx, _active.lead) < 0)) {
      _userScrolledAt = DateTime.now();
      _initialFollow = false;
    }
    return false;
  }

  LiveLyricsOptions? _preview;
  Future<void> _configure() async {
    final app = Services.of(context);
    var draft = LiveLyricsOptions.read(app.settings.view);
    var custom=LiveLyricsOptions.read({...app.settings.view,'lyrics.preset':'custom'}).selected;
    final value = await showDialog<LiveLyricsOptions>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, change) {
        void set({bool? enabled, String? preset, double? intensity, Set<String>? selected, AdaptiveLyricsTuning? tuning, double? waveAmplitude, double? waveSmoothing}) {
          change(() => draft = LiveLyricsOptions(enabled ?? draft.enabled, preset ?? draft.preset,
              intensity ?? draft.intensity, selected ?? draft.selected, tuning: tuning ?? draft.tuning, waveAmplitude: waveAmplitude ?? draft.waveAmplitude,
              waveSmoothing: waveSmoothing ?? draft.waveSmoothing));
          if(mounted)setState(()=>_preview=draft);
        }
        return AlertDialog(
          backgroundColor:const Color(0xfa202029),title: const Text('Cavey Live Lyrics'),
          content: SizedBox(width: 380, child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Живые тексты'),
                  value: draft.enabled, onChanged: (v) => set(enabled: v)),
              const SizedBox(height: 8),
              IgnorePointer(ignoring:!draft.enabled,child:GlassSelect<String>(width:360,value:draft.preset,
                options:const [('classic','Classic'),('fluid','Fluid'),('cavey','Cavey Live'),('cinema','Cinema'),('pulse','Pulse'),('bloom','Adaptive Bloom'),('custom','Custom')],
                onChanged:(v){if(draft.preset=='custom')custom=draft.selected;set(preset:v,selected:v=='custom'?custom:LiveLyricsOptions.defaults(v));})),
              const SizedBox(height: 14),
              Text('Интенсивность: ${(draft.intensity * 100).round()}%'),
              Slider(value: draft.intensity, onChanged: draft.enabled ? (v) => set(intensity: v) : null),
              const Text('Наведите на текст для демонстрации эффекта',style:TextStyle(color:C.muted,fontSize:12)),
              for (final effect in LiveLyricsOptions.effects.entries) ...[
                CheckboxListTile(contentPadding: EdgeInsets.zero, dense: true,
                  title: _EffectDemo(effect.key,effect.value), value: draft.selected.contains(effect.key),
                  onChanged: !draft.enabled ? null : (v) {
                    final selected = {...draft.selected};
                    if (v == true) { selected.add(effect.key); } else { selected.remove(effect.key); }
                    set(preset: 'custom', selected: selected);
                  }),
              if (effect.key == 'rhythm' && draft.selected.contains('rhythm')) ...[
                const Divider(),
                Text('Амплитуда волны: ${draft.waveAmplitude.toStringAsFixed(1)} px'),
                Slider(min: 0, max: 5, divisions: 20, value: draft.waveAmplitude,
                  onChanged: draft.enabled ? (v) => set(waveAmplitude: v) : null),
                Text('Сглаживание волны: ${draft.waveSmoothing.round()} мс'),
                Slider(min: 60, max: 400, divisions: 34, value: draft.waveSmoothing,
                  onChanged: draft.enabled ? (v) => set(waveSmoothing: v) : null),
              ],
              if (effect.key == 'adaptive' && draft.selected.contains('adaptive')) ...[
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
    if(!mounted)return;
    setState(()=>_preview=null);
    if(value==null)return;
    value.write(app.settings.view);
    if(value.preset!='custom')app.settings.view['lyrics.effects']=custom.join(',');
    app.lib.viewChanged();
    setState(() {});
  }

  Widget _fade(Widget child) {
    // Do not display the old/top position during the initial layout frame.
    final waitingForPosition = _synced != null && _initialFollow &&
        math.max(_active.idx, _active.lead) >= 0;
    // Keep the wrapper mounted; replacing it would remount the Scrollable.
    child = Opacity(opacity: waitingForPosition ? 0 : 1, child: child);
    return !widget.big ? child : ShaderMask(
      shaderCallback: (r) => const LinearGradient(
        begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
        stops: [0.0, 0.18, 0.82, 1.0],
      ).createShader(r), blendMode: BlendMode.dstIn, child: child,
    );
  }

  Widget _again()=>widget.inPanel?const SizedBox.shrink():Align(alignment:Alignment.centerRight,child:Builder(builder:(anchor)=>IconButton(
    tooltip:'Настройки текста',icon:const Icon(Icons.more_horiz,color:C.faint),onPressed:()=>_openLyricsMenu(anchor))));
  Future<void> _openLyricsMenu(BuildContext anchor)async{
    final app=Services.of(context);
    final live=app.settings.viewOf('lyrics.live','0')=='1';
    final box=anchor.findRenderObject() as RenderBox;
    final overlay=Overlay.of(anchor).context.findRenderObject() as RenderBox;
    final result=await showGlassMenu<String>(context:anchor,position:RelativeRect.fromRect(box.localToGlobal(Offset.zero,ancestor:overlay)&box.size,Offset.zero&overlay.size),items:[
      PopupMenuItem(value:'live',child:Row(children:[const Expanded(child:Text('Живые тексты')),if(live)Icon(Icons.check_rounded,color:C.accent,size:18)])),
      const PopupMenuItem(value:'settings',child:Text('Настроить эффекты…')),
      const PopupMenuItem(value:'retry',child:Text('Искать текст заново')),
      if(_synced?.approx==true)const PopupMenuItem(enabled:false,child:Text('Версия текста может отличаться')),
    ]);
    if(!mounted)return;
    if(result=='retry')_retry();
    if(result=='settings')await _configure();
    if(result=='live'){app.settings.view['lyrics.live']=live?'0':'1';app.lib.viewChanged();setState((){});}
  }

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    final lyrics = app.lyrics;
    _options = MediaQuery.of(context).disableAnimations ? LiveLyricsOptions.read(app.settings.view,reducedMotion:true) : (_preview??LiveLyricsOptions.read(app.settings.view));
    final t = widget.track;
    if (!lyrics.known(t)) {
      _synced = null;
      _syncLineTimer();
      if (lyrics.failed(t) && !lyrics.loading(t)) {
        return _Note('Сервисы текстов сейчас недоступны.', onRetry: _retry);
      }
      return const Padding(
        padding: EdgeInsets.fromLTRB(22, 12, 22, 0),
        child: Align(alignment: Alignment.topLeft, child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    final ly = lyrics.cached(t);
    _synced = (ly != null && ly.synced && !ly.instrumental) ? ly : null;
    if (_synced == null) _syncLineTimer();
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
      _initialFollow = true;
      _userScrolledAt = DateTime(0);
      final pos = app.player.now();
      final active = ly.activeIndicesAt(pos);
      _active.reset(_lineAt(ly), widget.karaoke ? _lineAt(ly, leadMs: 180) : _lineAt(ly), active, _settling(ly, pos, active));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _wake();
    });

    final counts = <String, int>{};
    for (final l in ly.lines) {
      if (!l.background && l.speaker != null && l.text.trim().isNotEmpty) {
        counts.update(l.speaker!, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final agents = counts.keys.toList();
    final order = {for (var i = 0; i < agents.length; i++) agents[i]: i};
    agents.sort((a, b) {
      final n = counts[b]!.compareTo(counts[a]!);
      return n != 0 ? n : order[a]!.compareTo(order[b]!);
    });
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
      (widget.index == widget.active.idx ? 7 : math.max(-5, math.min(5, widget.index - widget.active.idx)));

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
    // Saturate at distance four. Keep the same widget tree for every distance:
    // dropping the filter on distant rows caused a visible sharp/large band.
    final d = LyricsDepth.distance(offset);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: d),
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeInOutCubic,
      child: child,
      builder: (context, v, child) {
        final strength = widget.options.intensity;
        final scale = LyricsDepth.scale(v, strength);
        final sigma = LyricsDepth.sigma(v, strength);
        Widget w = Transform.scale(scale: scale, alignment: widget.right ? Alignment.centerRight : Alignment.centerLeft, child: child);
        // Keep the layer identity stable across the zero-blur boundary.
        return ImageFiltered(
          enabled: sigma > 0.01,
          imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.decal),
          child: w,
        );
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
          child: widget.karaoke && widget.options.usesWordPainter &&
                  (now || tail) && line.text.isNotEmpty && words.isNotEmpty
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
        if (widget.options.has('breaks') && widget.karaoke && (i == widget.active.idx || i == widget.active.idx - 1) && !line.background && i + 1 < lines.length && lines[i + 1].at != null)
          _BreakDots(words: words, end: line.vocalEnd, next: lines[i + 1].at!, player: widget.player, intensity: widget.options.intensity, gapSeconds: widget.options.has('adaptive') ? widget.options.tuning.get('gap') : 4, active: i == widget.active.idx, right: widget.right, big: big),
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
  final bool active, right, big;
  const _BreakDots({required this.words, required this.end, required this.next, required this.player, required this.intensity, required this.gapSeconds, required this.active, required this.right, required this.big});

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
    final visible = widget.active && p >= from && p < next;
    final prog = ((p - from).inMilliseconds / (next - from).inMilliseconds).clamp(0.0, 1.0);
    final breathe = 1 + 0.15 * widget.intensity * math.sin(p.inMilliseconds / 350);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: visible ? 1.0 : 0.0),
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeInOut,
      builder: (context, amount, child) => ClipRect(child: Align(
        heightFactor: amount, alignment: Alignment.topCenter,
        child: Opacity(opacity: amount, child: child),
      )),
      child: Padding(
      padding: const EdgeInsets.fromLTRB(8, 3, 8, 5),
      child: Row(mainAxisAlignment: widget.right ? MainAxisAlignment.end : MainAxisAlignment.start, children: [
        for (var k = 0; k < 3; k++)
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Transform.scale(
              scale: breathe,
              child: Container(
                width: widget.big ? 9 : 6,
                height: widget.big ? 9 : 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.25 + 0.75 * (prog * 3 - k).clamp(0.0, 1.0)),
                ),
              ),
            ),
          ),
      ]),
      ),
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
  // Limiting only paint in _onTick still requested a vsync on every monitor
  // refresh. Cap requests as well, even in the native desktop render mode.
  @override
  Duration get tickInterval => const Duration(microseconds: 16666);
  // И5: раскладку текста и прямоугольники слов считаем один раз на текст, стиль и ширину;
  // каждый кадр меняется только степень заливки, а перерисовывается один CustomPaint
  final ValueNotifier<int> _frame = ValueNotifier(0);
  late final Ticker _ticker = createTicker(_onTick);
  Duration _lastFrame = Duration.zero;
  bool _firstFrame = true;
  double _waveEnergy = 0;
  Duration? _wavePosition;
  String? _waveTrack;

  KaraokeLayout? _layout;
  (String, double, TextStyle, TextDirection, TextScaler, String?, bool, bool)? _layoutKey;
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
    _lastFrame = Duration.zero;
    _firstFrame = true;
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
    final delta = _firstFrame ? 16.67 : (elapsed - _lastFrame).inMicroseconds / 1000;
    _firstFrame = false;
    _lastFrame = elapsed;
    _updateWave(delta);
    _frame.value++;
    // На паузе после последней перерисовки кадры больше не нужны: нагрузка на процессор падает до нуля
    if (!widget.player.playing) _ticker.stop();
  }

  Duration _now() => widget.player.now() + Duration(milliseconds: widget.shiftMs);

  void _updateWave(double deltaMs) {
    if (widget.options?.has('rhythm') != true) { _waveEnergy = 0; return; }
    final pos = _now(), track = widget.player.current;
    if (track == null) { _waveEnergy = 0; return; }
    final previous = _wavePosition;
    if (_waveTrack != track.id || (previous != null &&
        ((pos - previous).inMilliseconds.abs() > 350 || pos < previous - const Duration(milliseconds: 80)))) {
      _waveEnergy = 0;
    }
    _waveTrack = track.id;
    _wavePosition = pos;
    if (!widget.player.playing) return;
    final energy = BeatTracker.of(widget.player).lyricsEnergyAt(pos);
    final tempo = energy == null ? widget.player.tempoOf?.call(track) : null;
    final fallback = tempo != null && tempo.isFinite && tempo > 20 && tempo < 350
        ? 0.12 + 0.18 * (1 + math.cos(pos.inMicroseconds * tempo * 2 * math.pi / 60000000)) / 2 : 0.0;
    _waveEnergy = LyricsMotion.approach(_waveEnergy, energy ?? fallback,
        deltaMs.clamp(0.0, 50.0).toDouble(), widget.options!.waveSmoothing);
  }

  @override
  Widget build(BuildContext context) {
    // Karaoke owns fill colors; do not re-shape paragraphs for row color fades.
    final style = DefaultTextStyle.of(context).style.copyWith(color: Colors.white);
    return LayoutBuilder(builder: (context, box) {
      final scaler = MediaQuery.textScalerOf(context);
      final direction = Directionality.of(context);
      final key = (widget.text, box.maxWidth, style, direction, scaler,
          widget.options?.signature, widget.right, widget.background);
      if (_layoutKey != key || _layout == null || !identical(_layoutWords, widget.words)) {
        _layout?.dispose();
        _layout = KaraokeLayout.build(widget.text, widget.words, style, box.maxWidth, direction, scaler, widget.right, widget.options, widget.background);
        _layoutKey = key;
        _layoutWords = widget.words;
        _wake();
      }
      final l = _layout!;
      return CustomPaint(
        size: Size(box.maxWidth, l.height),
        painter: KaraokePainter(l, widget.words, _now, _frame, widget.options, () => _waveEnergy, () {
          if (mounted && identical(_layout, l) && _now() >= l.finishAt &&
              _ticker.isActive) _ticker.stop();
        }),
      );
    });
  }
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


class _EffectDemo extends StatefulWidget {
  final String effect,label;
  const _EffectDemo(this.effect,this.label);
  @override
  State<_EffectDemo> createState()=>_EffectDemoState();
}
class _EffectDemoState extends State<_EffectDemo> with SingleTickerProviderStateMixin {
  late final anim=AnimationController(vsync:this,duration:const Duration(milliseconds:1500));
  @override
  void dispose(){anim.dispose();super.dispose();}
  @override
  Widget build(BuildContext context)=>MouseRegion(
    onEnter:(_){if(!MediaQuery.of(context).disableAnimations)anim.repeat();},
    onExit:(_)=>anim.reset(),child:AnimatedBuilder(animation:anim,builder:(_,__){
      final v=anim.value;final k=widget.effect;final label=widget.label;
      if(v==0)return Text(label);
      final pulse=1-(2*v-1).abs();
      if(k=='fluid')return ShaderMask(blendMode:BlendMode.srcIn,shaderCallback:(r)=>LinearGradient(colors:[C.accent,C.text],stops:[v,v]).createShader(r),child:Text(label));
      if(k=='spring')return Transform.translate(offset:Offset(0,5*Curves.elasticOut.transform(v)-5),child:Text(label));
      if(k=='breaks')return Text(label+'.'*(1+(v*3).floor()));
      if(k=='glow')return Text(label,style:TextStyle(shadows:[Shadow(color:C.accent,blurRadius:18*pulse)]));
      if(k=='depth')return Opacity(opacity:1-.6*pulse,child:Text(label));
      final parts=k=='rhythm'||k=='adaptive'?label.split(''):label.split(' ');
      return Wrap(spacing:parts.length==label.length?0:4,children:[for(var i=0;i<parts.length;i++)
        Transform.translate(offset:Offset(0,k=='rhythm'?-5*(1-((v*2+i*.18)%2-1).abs()):0),
          child:Text(parts[i],style:TextStyle(color:(k=='duet'?i.isEven:i==(v*parts.length).floor())?C.accent:null,
            fontSize:k=='scale'&&i==(v*parts.length).floor()?16:null,fontWeight:k=='emphasis'&&i==parts.length-1?FontWeight.bold:null)))]);
    }));
}
