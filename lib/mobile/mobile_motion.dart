part of 'mobile_home.dart';

// ───────────────────────────── переходы ─────────────────────────────
//
// Общий принцип: ничего не появляется из ниоткуда. Альбом раскрывается из своей плитки,
// профиль — из аватара, «Добавить музыку» — из жёлтого плюса; назад тем же путём.

/// Откуда открывают следующую страницу: плитка запоминает себя при касании
class ZoomSource {
  static Rect? rect;
  static double radius = 12;
  static DateTime at = DateTime(2000);

  /// Обложка, которая перелетит из плитки на страницу (альбом, плейлист)
  static Track? track;
  static String? file;
  static MobileServices? services;

  /// Источник свежий (касание только что было) — с него и раскрываемся
  static Rect? take() {
    final r = rect;
    if (r == null || DateTime.now().difference(at) > const Duration(milliseconds: 900)) return null;
    rect = null;
    return r;
  }

  static ({Track track, String? file, MobileServices services})? takeCover() {
    final t = track, s = services, f = file;
    track = null;
    file = null;
    services = null;
    return t == null || s == null ? null : (track: t, file: f, services: s);
  }
}

/// Запомнить элемент как точку, из которой откроется страница
/// [cover] — квадрат обложки внутри элемента (отступ и сторона): страница раскрывается из обложки,
/// а не из всей плитки с подписью, и при закрытии садится ровно на неё
void markZoom(BuildContext context, {double radius = 12, Offset inset = Offset.zero, double? cover, Track? track, String? file, MobileServices? services}) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return;
  final at = box.localToGlobal(inset);
  ZoomSource.rect = cover == null ? box.localToGlobal(Offset.zero) & box.size : Rect.fromLTWH(at.dx, at.dy, cover, cover);
  ZoomSource.radius = radius;
  ZoomSource.at = DateTime.now();
  ZoomSource.track = track;
  ZoomSource.file = file;
  ZoomSource.services = services;
  // Фон альбома готовим с касания: к началу перехода он уже есть
  if (track != null && services != null) unawaited(MobileAmbient.prepare(services, track));
}

/// Страница раскрывается из места касания, если оно было; иначе обычный переход
Route<T> zoomableRoute<T>(Widget page, {bool sheet = false}) {
  final r = ZoomSource.take();
  final c = ZoomSource.takeCover();
  if (r != null) return ZoomPageRoute<T>(source: r, radius: ZoomSource.radius, sheet: sheet, cover: c, builder: (_) => page);
  if (sheet) return ZoomPageRoute<T>(source: null, radius: 22, sheet: true, builder: (_) => page);
  return MaterialPageRoute<T>(builder: (_) => page);
}

/// Страница, которая растёт из прямоугольника [source] (плитки, аватара, кнопки) до полного экрана
/// или до листа ([sheet]) и сжимается в него обратно. Если источника нет — лист выезжает снизу.
class ZoomPageRoute<T> extends PageRoute<T> {
  ZoomPageRoute({required this.builder, required this.source, this.radius = 12, this.sheet = false, this.cover});
  final WidgetBuilder builder;

  /// Обложка, которая сама перелетает из плитки в шапку альбома и обратно — как в Apple Music и на ПК.
  /// Страница растёт вслед за ней; место обложки в плитке закрыто страницей, а при закрытии обложка
  /// садится ровно в него, без растворения
  final ({Track track, String? file, MobileServices services})? cover;
  final Rect? source;
  final double radius;
  final bool sheet;

  @override
  bool get opaque => !sheet;

  @override
  bool get barrierDismissible => sheet;

  @override
  String? get barrierLabel => sheet ? 'Закрыть' : null;

  @override
  Color? get barrierColor => sheet ? const Color(0x73000000) : null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 520);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 400);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    final page = builder(context);
    if (!sheet) return page;
    // Лист: сверху отступ, скругление, тёмный фон; закрыть — смахнуть вниз или нажать мимо
    final top = MediaQuery.paddingOf(context).top + 10;
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        child: Material(color: const Color(0xFF1C1C1E), child: _SheetDrag(child: page)),
      ),
    );
  }

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    // Под страницей своя подложка: нижняя страница не просвечивает и не мигает под этой.
    // Дерево одинаковое и во время перехода, и после: иначе в конце перехода страница пересоздавалась бы
    // (заново грузились аватары, фон не перекрашивался, экран мигал)
    final page = Stack(fit: StackFit.expand, children: [
      if (!sheet) const AmbientHole(),
      RepaintBoundary(child: child),
    ]);
    if (reduce) return PlayerReveal(child: FadeTransition(opacity: animation, child: page));
    return PlayerReveal(child: AnimatedBuilder(
      animation: animation,
      child: page,
      builder: (context, page) {
        final size = MediaQuery.sizeOf(context);
        final w = size.width;
        const ease = Cubic(0.32, 0.72, 0, 1);
        final v = animation.value;
        // Открытие: быстро трогается и мягко доезжает. Закрытие: то же в обратную сторону —
        // сразу уходит быстро и мягко садится в плитку
        final closingNow = animation.status == AnimationStatus.reverse;
        final t = closingNow ? 1 - ease.transform(1 - v) : ease.transform(v);
        final done = t >= 0.999;
        final top = sheet ? MediaQuery.paddingOf(context).top + 10 : 0.0;
        final target = Rect.fromLTWH(0, top, w, size.height - top);
        // Лист закрывается вниз, как в iOS, а не сжимается обратно в кнопку (так он «уменьшался и резко пропадал»)
        final down = Rect.fromLTWH(0, size.height, w, size.height - top);
        final from = (sheet && closingNow) ? down : (source ?? down);
        final clip = done ? target : Rect.lerp(from, target, t)!;
        final rad = done ? (sheet ? 22.0 : 0.0) : ui.lerpDouble(source == null || (sheet && closingNow) ? 22 : radius, sheet ? 22 : 0, t)!;
        final c = cover;
        // Где страница и какого масштаба. С обложкой — так, чтобы обложка страницы (шапка альбома:
        // квадрат 1,13 ширины по центру сверху) совпадала с летящей обложкой
        double s;
        Offset origin;
        Rect? fly;
        // Куда садится обложка на странице: квадрат по центру или полотно во всю ширину (по настройке)
        final spot = CollectionPage.coverSpot(size, MediaQuery.paddingOf(context));
        if (c != null && !sheet && source != null) {
          final art = spot.rect;
          fly = done ? art : Rect.lerp(source, art, t)!;
          s = fly.width / art.width;
          origin = Offset(fly.left - art.left * s, fly.top - art.top * s);
        } else {
          s = done ? 1.0 : clip.width / w;
          origin = Offset(clip.left, clip.top - top * s);
        }
        final pageInClip = Positioned.fromRect(
          rect: clip,
          child: ClipRRect(
            borderRadius: sheet ? BorderRadius.vertical(top: Radius.circular(rad)) : BorderRadius.circular(rad),
            clipBehavior: done && !sheet ? Clip.none : Clip.antiAlias,
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: w,
              maxWidth: w,
              minHeight: size.height,
              maxHeight: size.height,
              child: Transform(
                transform: Matrix4.translationValues(origin.dx - clip.left, origin.dy - clip.top, 0)..scale(s, s, 1),
                child: page,
              ),
            ),
          ),
        );
        if (fly == null || done) return Stack(children: [pageInClip]);
        // Летящая обложка поверх страницы: в начале и в конце пути она ровно на месте обложки в плитке,
        // а наверху — ровно как шапка альбома (растворение снизу появляется по ходу)
        final fade = spot.wide ? ui.lerpDouble(1.0, 0.58, t)! : 1.0;
        final coverRad = ui.lerpDouble(radius, spot.radius, t)!;
        Widget art = ClipRRect(
          borderRadius: BorderRadius.circular(coverRad),
          child: SizedBox.expand(
            child: FittedBox(
              fit: BoxFit.cover,
              clipBehavior: Clip.hardEdge,
              child: TrackCover(services: c!.services, track: c.track, file: c.file, size: w, radius: 0, fullscreen: true, animate: true),
            ),
          ),
        );
        if (fade < 0.999) {
          art = ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [Colors.black, Colors.black, Colors.transparent],
              stops: [0, fade, 1],
            ).createShader(r),
            child: art,
          );
        }
        return Stack(children: [
          pageInClip,
          Positioned.fromRect(rect: fly.intersect(clip.inflate(1)), child: IgnorePointer(child: _CoverCrop(full: fly, shown: fly.intersect(clip.inflate(1)), child: art))),
        ]);
      },
    ));
  }
}

/// Обложка целиком размером [full], видна только её часть [shown] (внутри границ растущей страницы)
class _CoverCrop extends StatelessWidget {
  const _CoverCrop({required this.full, required this.shown, required this.child});
  final Rect full;
  final Rect shown;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: full.width,
          maxWidth: full.width,
          minHeight: full.height,
          maxHeight: full.height,
          child: Transform.translate(offset: full.topLeft - shown.topLeft, child: child),
        ),
      );
}

/// Лист закрывается смахиванием вниз: едет за пальцем, отпустил дальше четверти или быстро — закрылся
class _SheetDrag extends StatefulWidget {
  const _SheetDrag({required this.child});
  final Widget child;

  @override
  State<_SheetDrag> createState() => _SheetDragState();
}

class _SheetDragState extends State<_SheetDrag> with SingleTickerProviderStateMixin {
  late final AnimationController dy = AnimationController.unbounded(vsync: this)..addListener(() => setState(() {}));

  @override
  void dispose() {
    dy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Transform.translate(
        offset: Offset(0, math.max(0.0, dy.value)),
        child: Column(children: [
          // Ручка: за неё тянут вниз, содержимое ниже прокручивается само
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate: (d) => dy.value = math.max(0.0, dy.value + d.delta.dy),
            onVerticalDragEnd: (d) {
              final v = d.velocity.pixelsPerSecond.dy;
              final h = context.size?.height ?? 600;
              if (dy.value + v / 5 > h * 0.25) {
                Navigator.of(context).maybePop();
              } else {
                springTo(dy, 0, response: 0.34, velocity: v);
              }
            },
            child: const SizedBox(
              height: 22,
              width: double.infinity,
              child: Center(child: SizedBox(width: 36, height: 5, child: DecoratedBox(decoration: BoxDecoration(color: Color(0x4DFFFFFF), borderRadius: BorderRadius.all(Radius.circular(3)))))),
            ),
          ),
          Expanded(child: widget.child),
        ]),
      );
}

// ───────────────────────────── потянуть, чтобы обновить ─────────────────────────────

/// Потянуть вниз наверху ленты: сверху собирается знак Cavey — две его части сходятся по мере
/// натяжения. Отпустил после порога — знак пульсирует, пока грузится, потом лента возвращается.
class CaveyRefresh extends StatefulWidget {
  const CaveyRefresh({super.key, required this.onRefresh, required this.child});
  final Future<void> Function() onRefresh;
  final Widget child;

  @override
  State<CaveyRefresh> createState() => _CaveyRefreshState();
}

class _CaveyRefreshState extends State<CaveyRefresh> with TickerProviderStateMixin {
  static const threshold = 72.0;
  late final AnimationController pull = AnimationController.unbounded(vsync: this);
  late final AnimationController pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  double raw = 0;
  bool dragging = false;
  bool refreshing = false;
  bool armed = false;

  bool get reduce => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  @override
  void dispose() {
    pull.dispose();
    pulse.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical || refreshing) return false;
    if (n is ScrollStartNotification && n.dragDetails != null) {
      dragging = true;
      raw = 0;
    }
    if (n is OverscrollNotification && dragging && n.overscroll < 0 && n.metrics.pixels <= n.metrics.minScrollExtent) {
      raw -= n.overscroll;
      _set();
    } else if (n is ScrollUpdateNotification && dragging && raw > 0 && (n.scrollDelta ?? 0) > 0) {
      // Потянул и повёл обратно вверх: знак уходит вместе с пальцем
      raw = math.max(0, raw - n.scrollDelta!);
      _set();
    } else if (n is ScrollEndNotification || (n is UserScrollNotification && n.direction == ScrollDirection.idle)) {
      if (dragging) _release();
    }
    return false;
  }

  void _set() {
    pull.stop();
    final v = rubber(raw, 844);
    if (v >= threshold && !armed) {
      armed = true;
      HapticFeedback.lightImpact();
    } else if (v < threshold) {
      armed = false;
    }
    pull.value = v;
  }

  Future<void> _release() async {
    dragging = false;
    raw = 0;
    if (pull.value >= threshold) {
      setState(() => refreshing = true);
      if (!reduce) unawaited(pulse.repeat(reverse: true));
      springTo(pull, 56, response: 0.35, reduce: reduce);
      try {
        await widget.onRefresh();
      } catch (_) {}
      if (!mounted) return;
      pulse.stop();
      setState(() => refreshing = false);
    }
    armed = false;
    springTo(pull, 0, response: 0.4, reduce: reduce);
  }

  @override
  Widget build(BuildContext context) {
    // Лента строится один раз; на кадрах меняются только её сдвиг и знак сверху
    final list = RepaintBoundary(
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
        child: widget.child,
      ),
    );
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: AnimatedBuilder(
        animation: pull,
        builder: (context, _) => _frame(list),
      ),
    );
  }

  Widget _frame(Widget list) {
    final v = math.max(0.0, pull.value);
    final pr = (v / threshold).clamp(0.0, 1.0);
    return Stack(children: [
        if (v > 0)
          Positioned(
            top: v / 2 - 18,
            left: 0,
            right: 0,
            child: Center(
              child: Opacity(
                opacity: (v / 30).clamp(0.0, 1.0),
                child: AnimatedBuilder(
                  animation: pulse,
                  builder: (_, __) => CustomPaint(
                    size: const Size(36, 36),
                    painter: _MarkPainter(gather: pr, pulse: refreshing ? pulse.value : 0, ready: v >= threshold || refreshing),
                  ),
                ),
              ),
            ),
          ),
        // Список сам на Android не тянется за край: двигаем его целиком
        Transform.translate(offset: Offset(0, v), child: list),
      ]);
  }
}

/// Знак Cavey из двух частей: [gather] — насколько части сошлись, [pulse] — пульс во время загрузки
class _MarkPainter extends CustomPainter {
  _MarkPainter({required this.gather, required this.pulse, required this.ready});
  final double gather;
  final double pulse;
  final bool ready;

  static const _a = [Offset(372, 162), Offset(616, 394), Offset(512, 474), Offset(372, 352)];
  static const _b = [Offset(372, 676), Offset(674, 446), Offset(772, 532), Offset(372, 858)];

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.height / 780;
    final paint = Paint()..color = ready ? C.accent : C.accent.withValues(alpha: 0.55);
    final spread = (1 - gather) + pulse * 0.25;
    void shard(List<Offset> pts, Offset away) {
      final path = Path();
      for (var i = 0; i < pts.length; i++) {
        final p = (pts[i] - const Offset(300, 120) + away * spread) * k;
        i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      path.close();
      canvas.drawPath(path, paint);
    }

    shard(_a, const Offset(-120, -160));
    shard(_b, const Offset(90, 140));
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.gather != gather || old.pulse != pulse || old.ready != ready;
}
