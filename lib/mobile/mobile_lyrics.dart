import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../core/lyrics.dart';
import '../core/smooth_position.dart';
import '../core/models.dart';
import '../mobile_main.dart';
import '../ui/theme.dart';

/// Тексты песен в полноэкранном плеере: синхронные подсвечиваются по ходу трека
/// (если у строки есть слова с таймингом — подсвечиваются слова, как в караоке),
/// нажатие на строку перематывает к ней. Несинхронные показываются просто текстом.
// Режим текста песни: Inter Display. Семейство задано явно — AnimatedDefaultTextStyle заменяет стиль темы целиком,
// и без него строки уходили в системный шрифт, а текущая строка караоке — в Golos.
// Пропорции из макета (50 / 28 / 24) ужаты под ширину телефона (~411 логических пикселей) коэффициентом 0,64.
// letterSpacing в пикселях: доля em × размер.
const lyricsLineStyle = TextStyle(
  fontFamily: 'Inter Display',
  fontSize: 32,
  height: 1.3,
  letterSpacing: -0.025 * 32,
  fontWeight: FontWeight.w700,
);
const lyricsTitleStyle = TextStyle(
  fontFamily: 'Inter Display',
  fontSize: 18,
  height: 1.2,
  letterSpacing: -0.03 * 18,
  fontWeight: FontWeight.w700,
  color: Color(0xFFFFFFFF),
);
const lyricsSubtitleStyle = TextStyle(
  fontFamily: 'Inter Display',
  fontSize: 15,
  height: 1.2,
  letterSpacing: -0.025 * 15,
  fontWeight: FontWeight.w600,
  color: Color(0xB3FFFFFF), // 70 %
);

class LyricsView extends StatefulWidget {
  const LyricsView({super.key, required this.services, required this.track});
  final MobileServices services;
  final Track track;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  Lyrics? lyrics;
  bool loading = true;
  bool failed = false;
  final ValueNotifier<int> current = ValueNotifier(-1);
  final ValueNotifier<Set<int>> singing = ValueNotifier(const <int>{});
  final List<GlobalKey> keys = [];
  final ScrollController scroll = ScrollController();
  int gen = 0;
  Timer? loadTimer;

  @override
  void initState() {
    super.initState();
    widget.services.player.position.addListener(tick);
    load();
  }

  @override
  void didUpdateWidget(LyricsView old) {
    super.didUpdateWidget(old);
    if (old.track.id != widget.track.id) load();
  }

  @override
  void dispose() {
    widget.services.player.position.removeListener(tick);
    loadTimer?.cancel();
    current.dispose();
    singing.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> load({bool refresh = false}) async {
    final g = ++gen;
    setState(() {
      loading = true;
      failed = false;
      lyrics = null;
      current.value = -1;
      singing.value = const <int>{};
    });
    final p = widget.services.player;
    final t = widget.track;
    var d = p.duration;
    if (d == Duration.zero && (t.durationMs ?? 0) > 0) d = Duration(milliseconds: t.durationMs!);
    try {
      final ly = await widget.services.lyrics.forTrack(t, d, refresh: refresh);
      if (!mounted || g != gen) return;
      setState(() {
        lyrics = ly;
        loading = false;
        keys
          ..clear()
          ..addAll(List.generate(ly?.lines.length ?? 0, (_) => GlobalKey()));
      });
    } catch (_) {
      if (!mounted || g != gen) return;
      setState(() {
        loading = false;
        failed = true;
      });
    }
  }

  void tick() {
    final ly = lyrics;
    if (ly == null || !ly.synced || ly.lines.isEmpty) return;
    final pos = widget.services.player.position.value;
    final active = ly.activeIndicesAt(pos);
    if (active.length != singing.value.length || !active.containsAll(singing.value)) singing.value = active;
    final i = ly.indexAt(pos);
    if (i == current.value) return;
    current.value = i;
    if (i < 0 || i >= keys.length) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = i < keys.length ? keys[i].currentContext : null;
      if (ctx == null || !mounted) return;
      Scrollable.ensureVisible(ctx, alignment: 0.22, duration: const Duration(milliseconds: 380), curve: Curves.easeOutCubic);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ly = lyrics;
    if (loading) return const Center(child: CircularProgressIndicator());
    if (failed) {
      return _Note(
        text: 'Не удалось загрузить текст. Проверьте интернет.',
        action: 'Повторить',
        onAction: () => load(refresh: true),
      );
    }
    if (ly == null) {
      return _Note(text: 'Текст этой песни не найден', action: 'Поискать ещё раз', onAction: () => load(refresh: true));
    }
    if (ly.instrumental || ly.lines.isEmpty) return const _Note(text: 'Инструментальный трек');
    // Тик нужен сразу: строка могла стать текущей, пока текст грузился
    WidgetsBinding.instance.addPostFrameCallback((_) => tick());
    return LayoutBuilder(builder: (context, box) {
      // Как в режиме кинотеатра на ПК: активная строка ближе к верху, края плавно гаснут
      return ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00FFFFFF), Color(0xFFFFFFFF), Color(0xFFFFFFFF), Color(0x00FFFFFF)],
          stops: [0.0, 0.14, 0.82, 1.0],
        ).createShader(r),
        child: SingleChildScrollView(
          controller: scroll,
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(10, box.maxHeight * 0.2, 10, box.maxHeight * 0.6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (ly.approx)
              const Padding(
                padding: EdgeInsets.only(bottom: 14, left: 8),
                child: Text('Версия текста может немного отличаться от трека', style: TextStyle(color: C.faint, fontSize: 12)),
              ),
            for (var i = 0; i < ly.lines.length; i++)
              KeyedSubtree(
                key: keys[i],
                // Строка перерисовывается сама: караоке-заливка не заставляет перерисовывать весь текст
                child: RepaintBoundary(
                  child: _Line(
                  line: ly.lines[i],
                  index: i,
                  synced: ly.synced,
                  current: current,
                  singing: singing,
                  // Позиция досчитывается по часам между сообщениями движка: слова заливаются плавно, без шагов
                  position: SmoothPosition.of(widget.services.player),
                  onTap: ly.synced && ly.lines[i].at != null ? () => widget.services.player.seek(ly.lines[i].at!) : null,
                ),
                ),
              ),
          ]),
        ),
      );
    });
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.text, this.action, this.onAction});
  final String text;
  final String? action;
  final VoidCallback? onAction;
  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: C.muted)),
          if (action != null) TextButton(onPressed: onAction, child: Text(action!, style: TextStyle(color: C.accent))),
        ]),
      );
}

class _Line extends StatelessWidget {
  const _Line({required this.line, required this.index, required this.synced, required this.current, required this.singing, required this.position, this.onTap});
  final LyricLine line;
  final int index;
  final bool synced;
  final ValueNotifier<int> current;
  final ValueNotifier<Set<int>> singing;
  final ValueListenable<Duration> position;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (line.text.trim().isEmpty) return const SizedBox(height: 18);
    return ListenableBuilder(
      listenable: Listenable.merge([current, singing]),
      builder: (context, _) {
        final now = current.value;
        final active = synced && singing.value.contains(index);
        final past = synced && now > index;
        final dist = synced && !active ? (now - index).abs() : 0;
        final base = lyricsLineStyle.copyWith(
          fontSize: line.background ? 24 : lyricsLineStyle.fontSize,
          fontStyle: line.background ? FontStyle.italic : FontStyle.normal,
          color: !synced || active ? Colors.white : Colors.white.withValues(alpha: past ? 0.32 : (dist <= 2 ? 0.45 : (dist <= 4 ? 0.3 : 0.22))),
        );
        final words = line.words;
        Widget text;
        if (active && words != null && words.isNotEmpty) {
          text = ValueListenableBuilder<Duration>(
            valueListenable: position,
            builder: (_, pos, __) => Text.rich(_karaoke(line.text, words, pos, base)),
          );
        } else {
          text = AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOut,
            style: base,
            child: Text(line.text),
          );
          // Как в макете: соседние строки чуть размыты, чем дальше — тем сильнее. Размытие дорогое
          // (каждая строка — отдельная картинка, которую перерисовывают при каждой смене строки),
          // поэтому только у трёх строк по обе стороны от текущей; дальше строки просто бледнее.
          // Выключенные в Android анимации — без размытия
          final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
          final sigma = (!synced || calm || dist == 0 || dist > 3) ? 0.0 : const [0.0, 1.2, 2.0, 3.0][dist];
          // Размытие меняется плавно, вместе с цветом строки, а не скачком при смене строки
          final plain = text;
          text = TweenAnimationBuilder<double>(
            tween: Tween(end: sigma),
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOut,
            child: plain,
            builder: (_, v, child) =>
                v < 0.05 ? child! : ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: v, sigmaY: v, tileMode: TileMode.decal), child: child),
          );
        }
        return InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(padding: EdgeInsets.fromLTRB(line.background ? 26 : 8, 13, 8, 13), child: text),
        );
      },
    );
  }

  /// Слова заливаются плавно по мере пения: спетые — белые, ещё не спетые — приглушённые
  static TextSpan _karaoke(String text, List<KWord> words, Duration pos, TextStyle base) {
    final dim = Colors.white.withValues(alpha: 0.38);
    final spans = <InlineSpan>[];
    var at = 0;
    for (final w in words) {
      final from = w.from.clamp(0, text.length);
      final to = w.to.clamp(from, text.length);
      if (from > at) spans.add(TextSpan(text: text.substring(at, from), style: base.copyWith(color: dim)));
      final span = (w.end - w.start).inMilliseconds;
      final k = pos <= w.start ? 0.0 : (pos >= w.end || span <= 0 ? 1.0 : (pos - w.start).inMilliseconds / span);
      spans.add(TextSpan(text: text.substring(from, to), style: base.copyWith(color: Color.lerp(dim, Colors.white, k))));
      at = to;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at), style: base.copyWith(color: dim)));
    return TextSpan(children: spans);
  }
}
