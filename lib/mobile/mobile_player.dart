part of 'mobile_home.dart';

// ───────────────────────────── плеер v2 ─────────────────────────────
//
// Плеер не выезжает отдельной шторкой: сам мини-плеер растёт до размера экрана. Его стекло становится
// фоном плеера, полоса обложки в баре — большой обложкой, а экран под ним уменьшается до 90%,
// опускается на 10 px и скругляет углы. Свернуть — тем же путём назад, за пальцем.
// Всё, что двигается от пальца, двигается пружиной: её можно схватить на середине.

/// Пружина как в iOS: отклик (с) и затухание
SpringDescription springOf(double response, [double damping = 1]) => SpringDescription(
      mass: 1,
      stiffness: math.pow(2 * math.pi / response, 2).toDouble(),
      damping: 4 * math.pi * damping / response,
    );

/// Пружина до [to] с текущего значения и скорости; в Android выключены анимации — сразу на место
TickerFuture springTo(AnimationController c, double to, {double response = 0.34, double damping = 1, double velocity = 0, bool reduce = false}) {
  if (reduce) {
    c.value = to;
    return TickerFuture.complete();
  }
  return c.animateWith(SpringSimulation(springOf(response, damping), c.value, to, velocity, tolerance: const Tolerance(distance: 0.0005, velocity: 0.01)));
}

/// Резинка за краем: чем дальше тянешь, тем туже
double rubber(double over, double dim, [double c = 0.55]) => over.sign * (over.abs() * dim * c) / (dim + c * over.abs());

/// Насколько открыт плеер с учётом пальца (0 — бар, 1 — весь экран): по нему двигается экран под плеером
final ValueNotifier<double> playerReveal = ValueNotifier(0);

/// Плеер на экране: мини-плеер в это время прячется, его место занимает сам плеер
final ValueNotifier<bool> playerShown = ValueNotifier(false);

/// Вид обложки в плеере: квадрат под ручкой или полотно во всю ширину, которое растворяется в фон
final ValueNotifier<String> playerCoverMode = ValueNotifier('square');
final ValueNotifier<bool> mobileDockPinned = ValueNotifier(false);

/// Где сейчас мини-плеер на экране: из этого места плеер раскрывается и в него же сворачивается
class MiniBarSpot {
  static Rect? rect;
  static bool compact = false;
}

/// Плеер — обычная страница поверх приложения (как раньше), без своего навигатора: так у него есть
/// Material, кнопка «Назад» и меню трека работают как везде. Прозрачная: под ней видно приложение,
/// а сам бар растёт в плеер уже внутри неё
void showPlayer(BuildContext context, MobileServices services, {bool follow = false}) {
  if (services.player.current == null || playerShown.value) return;
  HapticFeedback.selectionClick();
  playerShown.value = true;
  PlayerFollow._following = follow;
  PlayerFollow._pending = 0;
  Navigator.of(context, rootNavigator: true).push(_PlayerRoute(services));
}

/// Плеер, который тянут вверх за мини-бар: он идёт за пальцем, а не открывается сам.
/// Пока страница плеера строится, смещение копится и применяется на первом кадре
class PlayerFollow {
  static bool _following = false;
  static double _pending = 0;
  static _PlayerSheetState? _live;

  /// Путь бара до верха экрана: на него приходится раскрытие от 0 до 1
  static double get _travel => math.max(200.0, MiniBarSpot.rect?.top ?? 600);

  static void update(double dy) {
    if (!_following) return;
    final d = -dy / _travel;
    final s = _live;
    if (s == null || !s.mounted) {
      _pending = (_pending + d).clamp(0.0, 1.0);
      return;
    }
    s.p.value = (s.p.value + d).clamp(0.0, 1.05);
  }

  static void end(double velocity) {
    if (!_following) return;
    _following = false;
    final s = _live;
    if (s == null || !s.mounted) {
      // Страница ещё не успела появиться: решаем по скорости, она откроется сама
      if (velocity > 200 && _pending < 0.3) s?.collapse();
      return;
    }
    final v = -velocity / _travel;
    if (s.p.value + v * 0.2 > 0.3) {
      springTo(s.p, 1, response: 0.36, damping: 0.86, velocity: v, reduce: s.reduce);
    } else {
      s.collapse(v);
    }
  }
}

class _PlayerRoute extends PageRoute<void> {
  _PlayerRoute(this.services);
  final MobileServices services;
  final GlobalKey<_PlayerSheetState> sheet = GlobalKey();

  @override
  bool get opaque => false;
  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;
  @override
  bool get maintainState => true;
  @override
  Duration get transitionDuration => Duration.zero;
  @override
  Duration get reverseTransitionDuration => Duration.zero;

  void _closed() {
    playerReveal.value = 0;
    playerShown.value = false;
    if (isActive) navigator?.removeRoute(this);
  }

  @override
  void dispose() {
    playerReveal.value = 0;
    playerShown.value = false;
    super.dispose();
  }

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) sheet.currentState?.handleBack();
        },
        child: Material(
          type: MaterialType.transparency,
          child: DefaultTextStyle(
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Colors.white),
            child: PlayerSheet(key: sheet, services: services, onClosed: _closed),
          ),
        ),
      );

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) => child;
}

/// Переход страниц приложения: обычный переход Android, а поверх — экран под плеером. Пока плеер
/// раскрывается, страница уменьшается до 90%, опускается на 10 px и скругляет углы, как в Apple Music.
/// Плеер сам — не такая страница, поэтому его это не касается
class RevealPageTransitionsBuilder extends PageTransitionsBuilder {
  const RevealPageTransitionsBuilder(this.base);
  final PageTransitionsBuilder base;

  // Под каждой страницей своя подложка (дыра до нативного фона): новая страница закрывает старую
  // с первого кадра, и в конце перехода нижний слой не промигивает
  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) =>
      PlayerReveal(
        child: base.buildTransitions(
          route,
          context,
          animation,
          secondaryAnimation,
          Stack(fit: StackFit.expand, children: [const AmbientHole(), child]),
        ),
      );
}

/// Обёртка страницы под плеером. Дерево не меняется, пока плеер закрыт: иначе страница пересоздавалась бы
class PlayerReveal extends StatelessWidget {
  const PlayerReveal({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
        valueListenable: playerReveal,
        // Страница рисуется один раз, а дальше только уменьшается как готовая картинка
        child: RepaintBoundary(child: child),
        builder: (context, q0, child) {
          final q = q0.clamp(0.0, 1.0);
          final double r = 22.0 * math.min(1.0, q * 4);
          return Transform(
            alignment: Alignment.topCenter,
            transform: Matrix4.translationValues(0, 10 * q, 0)..scale(1 - 0.1 * q, 1 - 0.1 * q, 1),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(r),
              clipBehavior: q > 0 ? Clip.antiAlias : Clip.none,
              child: child,
            ),
          );
        },
      );
}

/// Сам плеер: контейнер, который растёт из бара, обложка, текст и очередь
class PlayerSheet extends StatefulWidget {
  const PlayerSheet({super.key, required this.services, required this.onClosed});
  final MobileServices services;
  final VoidCallback onClosed;

  @override
  State<PlayerSheet> createState() => _PlayerSheetState();
}

enum _Panel { lyrics, queue }

class _PlayerSheetState extends State<PlayerSheet> with TickerProviderStateMixin {
  // p — насколько раскрыт (0 бар, 1 экран); off — сдвиг пальцем вниз; ly — обложка ушла в шапку (текст или очередь)
  late final AnimationController p = AnimationController.unbounded(vsync: this);
  late final AnimationController off = AnimationController.unbounded(vsync: this);
  late final AnimationController ly = AnimationController.unbounded(vsync: this);
  late final AnimationController art = AnimationController.unbounded(vsync: this, value: 1);
  late final AnimationController swipe = AnimationController.unbounded(vsync: this);
  _Panel panel = _Panel.lyrics;
  bool closing = false;
  Completer<void>? _closedDone;
  final GlobalKey _nameKey = GlobalKey();

  MobileServices get s => widget.services;
  bool get reduce => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  @override
  void initState() {
    super.initState();
    // На кадре анимации ничего не перестраивается целиком: AnimatedBuilder в build двигает готовые куски
    p.addListener(_tick);
    off.addListener(_tick);
    s.player.addListener(_playerChanged);
    PlayerFollow._live = this;
    if (PlayerFollow._following) {
      // Тянут пальцем: стоим там, куда его довели, дальше ведёт PlayerFollow
      p.value = PlayerFollow._pending;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) springTo(p, 1, response: 0.34, reduce: reduce);
      });
    }
    // Состояние паузы запоминаем сразу: иначе плеер, открытый на паузе, после пуска оставлял обложку
    // уменьшенной (как на паузе) — и это было видно, например, при выходе из текста
    _wasPlaying = s.player.playing;
    art.value = _wasPlaying ? 1 : 0.8;
  }

  @override
  void dispose() {
    if (PlayerFollow._live == this) PlayerFollow._live = null;
    s.player.removeListener(_playerChanged);
    for (final c in [p, off, ly, art, swipe]) {
      c.dispose();
    }
    super.dispose();
  }

  late bool _wasPlaying;
  String? _shownId;
  void _playerChanged() {
    if (s.player.current == null) {
      collapse();
      return;
    }
    // Трек или пауза сменились — перестраиваемся один раз (обложка, кнопка)
    final id = '${s.player.current?.id}|${s.player.playing}';
    if (id != _shownId) {
      _shownId = id;
      if (mounted) setState(() {});
    }
    final now = s.player.playing;
    if (now != _wasPlaying) {
      _wasPlaying = now;
      // На паузе обложка чуть уменьшается, на пуске возвращается: упругая пружина
      springTo(art, now ? 1 : 0.8, response: 0.45, damping: 0.7, reduce: reduce);
    }
  }

  double _h = 800;
  void _tick() {
    final q = p.value.clamp(0.0, 1.0) * math.max(0.0, 1 - off.value / _h);
    playerReveal.value = q;
    if (closing && p.value <= 0.002 && !p.isAnimating) _finish();
  }

  void _finish() {
    if (!closing) return;
    closing = false;
    // Страницу убираем после кадра, а не из обработчика анимации, которая её же и двигает
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onClosed());
    _closedDone?.complete();
    _closedDone = null;
  }

  Future<void> collapse([double velocity = 0]) {
    if (closing) return _closedDone?.future ?? Future<void>.value();
    closing = true;
    final done = _closedDone = Completer<void>();
    springTo(ly, 0, response: 0.34, reduce: reduce);
    springTo(off, 0, response: 0.34, reduce: reduce);
    springTo(p, 0, response: 0.34, velocity: velocity, reduce: reduce).then((_) {
      if (closing) _finish();
    });
    if (reduce) _finish();
    return done.future;
  }

  void handleBack() {
    if (ly.value > 0.5) {
      springTo(ly, 0, response: 0.42, damping: 0.9, reduce: reduce);
    } else {
      collapse();
    }
  }

  void openPanel(_Panel which) {
    HapticFeedback.selectionClick();
    if (ly.value > 0.5 && panel != which) {
      setState(() => panel = which);
      return;
    }
    if (ly.value <= 0.5) setState(() => panel = which);
    springTo(ly, ly.value > 0.5 ? 0 : 1, response: 0.42, damping: 0.9, reduce: reduce);
  }

  // ── жесты ──
  double? _dragStartOff;
  void _vStart(DragStartDetails d) {
    if (closing) return;
    off.stop();
    _dragStartOff = off.value;
  }

  void _vUpdate(DragUpdateDetails d) {
    if (closing || _dragStartOff == null) return;
    var y = off.value + d.delta.dy;
    if (y < 0) y = rubber(y, _h);
    off.value = y;
  }

  void _vEnd(DragEndDetails d) {
    if (closing || _dragStartOff == null) return;
    _dragStartOff = null;
    final v = d.velocity.pixelsPerSecond.dy;
    // Как в Apple Music: смещение плюс пятая часть скорости больше 30% высоты — сворачиваем
    if (off.value + v / 5 > _h * 0.3) {
      collapse(-v / _h);
    } else {
      springTo(off, 0, response: 0.34, velocity: v, reduce: reduce);
    }
  }

  void _hUpdate(DragUpdateDetails d) => swipe.value += d.delta.dx;

  void _hEnd(DragEndDetails d, double width) {
    final v = d.velocity.pixelsPerSecond.dx;
    final x = swipe.value;
    final dir = (x < -width * 0.28 || v < -500) ? 1 : ((x > width * 0.28 || v > 500) ? -1 : 0);
    if (dir == 0) {
      springTo(swipe, 0, response: 0.3, velocity: v, reduce: reduce);
      return;
    }
    HapticFeedback.selectionClick();
    // Обложка уезжает, трек меняется, новая въезжает с другой стороны
    springTo(swipe, -dir * width * 1.2, response: 0.3, velocity: v, reduce: reduce).then((_) {
      if (!mounted) return;
      unawaited(dir > 0 ? s.player.next() : s.player.previous());
      swipe.value = dir * width * 0.6;
      springTo(swipe, 0, response: 0.38, reduce: reduce);
    });
  }

  void _artTap() {
    if (ly.value > 0.5) {
      springTo(ly, 0, response: 0.42, damping: 0.9, reduce: reduce);
    } else {
      HapticFeedback.lightImpact();
      s.player.toggle();
    }
  }

  // ── переход к исполнителю или альбому по нажатию на название ──
  Future<void> goMenu(Track t) async {
    final box = _nameKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final pick = await showGeneralDialog<_GoTarget>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Закрыть',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (_, __, ___) => _GoMenu(rect: rect, track: t, library: s.library),
      transitionBuilder: (_, a, __, child) => FadeTransition(
        opacity: a,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.92, end: 1).animate(CurvedAnimation(parent: a, curve: Curves.easeOut)),
          alignment: Alignment.topLeft,
          child: child,
        ),
      ),
    );
    if (pick == null || !mounted) return;
    final nav = Navigator.of(context, rootNavigator: true);
    await collapse();
    nav.push(MaterialPageRoute<void>(
        builder: (_) => pick.artist != null ? LocalArtistPage(services: s, keyName: pick.artist!.key, fallback: pick.artist!) : CollectionPage(services: s, title: pick.title, tracks: pick.tracks, cover: pick.cover)));
  }

  static String time(Duration d) {
    final seconds = d.inSeconds.clamp(0, 999999);
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final size = mq.size;
    final w = size.width, h = size.height;
    _h = h;
    final top = mq.padding.top, bottom = mq.padding.bottom;
    final t = s.player.current;
    if (t == null) return const SizedBox.shrink();
    double L(double a, double b, double k) => a + (b - a) * k;
    Rect lr(Rect a, Rect b, double k) => Rect.lerp(a, b, k)!;

    // Тяжёлое строится один раз (на смену трека, паузы, режима), а на кадрах анимации только двигается.
    // RepaintBoundary: нарисованная картинка берётся готовой, а не рисуется заново
    final compact = MiniBarSpot.compact;
    final stripW = compact ? 88.0 : 108.0;
    final wide = playerCoverMode.value == 'full';
    final controlsBottom = bottom + 18;
    final bgLayer = RepaintBoundary(child: Backdrop(services: s, overlay: true, preferTrack: true, child: const SizedBox.expand()));
    final coverImg = RepaintBoundary(
      child: SizedBox.expand(
        child: FittedBox(
          fit: BoxFit.cover,
          clipBehavior: Clip.hardEdge,
          child: TrackCover(services: s, track: t, size: w, radius: 0, fullscreen: true, animate: true),
        ),
      ),
    );
    final barLayer = RepaintBoundary(child: _barContent(t, compact, stripW));
    final topLayer = RepaintBoundary(
      child: AnimatedBuilder(
        animation: Listenable.merge([ly, s.library, s.wave]),
        builder: (_, __) => _regular(t, w, h, top, bottom, controlsBottom, ly.value.clamp(0.0, 1.0), wide),
      ),
    );
    final controlsLayer = RepaintBoundary(
      child: AnimatedBuilder(
        animation: Listenable.merge([ly, s.library, s.wave]),
        builder: (_, __) => _regular(t, w, h, top, bottom, controlsBottom, ly.value.clamp(0.0, 1.0), wide, controlsOnly: true),
      ),
    );

    return AnimatedBuilder(
      animation: Listenable.merge([p, off, ly, art, swipe]),
      builder: (context, _) {

    final pv = p.value, pc = pv.clamp(0.0, 1.0);
    final o = off.value;
    final lv = ly.value.clamp(0.0, 1.0);
    final full = pv >= 0.999 && o.abs() < 0.5;
    final bar = MiniBarSpot.rect ?? Rect.fromLTWH(12, h - bottom - 160, w - 24, 60);

    // Контейнер: бар ↔ весь экран
    final box = lr(bar, Offset.zero & size, pv).translate(0, o * pc);
    final radius = full ? 0.0 : L(30, 38, pc);

    // Нижний блок управления: высота нужна, чтобы обложка в квадрате не налезала на него
    final controlsH = s.wave.active && w < 390 ? 324.0 : 284.0;
    // Квадрат — по центру места между ручкой и блоком управления, а не прижат к ручке
    final sqAvail = h - top - 40 - controlsH - controlsBottom - 12;
    final sqSide = math.max(0.0, math.min(w - 48, sqAvail));
    final sqTop = top + 40 + math.max(0.0, (sqAvail - sqSide) / 2);
    final Rect sq = wide ? Rect.fromLTWH(0, 0, w, math.max(0.0, math.min(w * 1.3, math.min(h * 0.62, h - controlsH - controlsBottom + 20)))) : Rect.fromLTWH((w - sqSide) / 2, sqTop, sqSide, sqSide);
    final small = Rect.fromLTWH(24, top + 30, 56, 56);
    final target = lr(sq, small, lv);
    final strip = Rect.fromLTWH(bar.left, bar.top, stripW, bar.height);
    final artRect = lr(strip, target, pv).translate(0, o * pc);
    final rTarget = L(wide ? 0 : 12, 8, lv);
    final rl = L(30, rTarget, pc), rr = L(0, rTarget, pc);
    final hFade = L(0.5, 1.0, math.min(1.0, pc * 1.6));
    final vFade = wide ? L(1.0, L(0.58, 1.0, lv), pc) : 1.0;
    final artScale = wide ? 1.0 : 1 + (art.value - 1) * (1 - lv) * pc;
    final tilt = (swipe.value / w).clamp(-1.0, 1.0);

    final compactO = (1 - pv * 4).clamp(0.0, 1.0);
    final regO = ((pv - 0.35) / 0.65).clamp(0.0, 1.0);

    return Stack(children: [
        // ── контейнер ──
        Positioned.fromRect(
          rect: box,
          child: GestureDetector(
            onVerticalDragStart: _vStart,
            onVerticalDragUpdate: _vUpdate,
            onVerticalDragEnd: _vEnd,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: Stack(clipBehavior: Clip.none, children: [
                // Фон плеера стоит на месте экрана, поверх — стекло бара, которое тает по мере раскрытия
                // (прозрачность цвета, а не слой Opacity: так не нужно перерисовывать фон)
                Positioned.fill(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: w,
                    maxWidth: w,
                    minHeight: h,
                    maxHeight: h,
                    child: Transform.translate(offset: Offset(-box.left, -(box.top - o * pc)), child: bgLayer),
                  ),
                ),
                // Ровно то стекло, что у мини-плеера (Glass: C.glass плотностью 0.93 и светлая обводка):
                // свернувшись, плеер выглядит как бар, и подмена на настоящий бар не видна
                if (pc < 1)
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xFF14141B).withValues(alpha: 0.93 * (1 - pc)),
                        borderRadius: BorderRadius.circular(radius),
                        border: Border.all(color: C.line.withValues(alpha: C.line.a * (1 - pc)), width: 0.6),
                      ),
                    ),
                  ),
                // Подсветка бара цветом акцента (под полосой обложки, как в мини-плеере)
                if (compactO > 0)
                  Positioned(
                    left: 0,
                    top: 0,
                    width: bar.width,
                    height: bar.height,
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: compactO,
                        child: DecoratedBox(
                          decoration: BoxDecoration(gradient: LinearGradient(colors: [C.accent.withValues(alpha: 0.16), Colors.transparent], stops: const [0, 0.7])),
                        ),
                      ),
                    ),
                  ),
                // Содержимое плеера во весь экран. Строится с первого кадра (невидимым), а не на середине
                // раскрытия: иначе вся сборка плеера приходилась на кадр посреди анимации и она дёргалась
                // Шапка и текст/очередь есть только в режиме текста: в обычном режиме слоя нет вовсе
                if (lv > 0)
                  Positioned(
                    left: 0,
                    top: 0,
                    width: w,
                    height: h,
                    child: IgnorePointer(ignoring: pv < 0.9 || closing, child: Opacity(opacity: regO, child: topLayer)),
                  ),
                Positioned(
                  left: 24,
                  right: 24,
                  bottom: controlsBottom - (1 - pc) * 60,
                  child: IgnorePointer(ignoring: pv < 0.9 || closing, child: Opacity(opacity: regO, child: controlsLayer)),
                ),
              ]),
            ),
          ),
        ),
        // ── обложка: полоса в баре ↔ квадрат или полотно ↔ маленькая в шапке ──
        Positioned.fromRect(
          rect: artRect,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: pv > 0.9 ? _artTap : null,
            onHorizontalDragStart: pv > 0.9 && lv < 0.5 ? (_) => swipe.stop() : null,
            onHorizontalDragUpdate: pv > 0.9 && lv < 0.5 ? _hUpdate : null,
            onHorizontalDragEnd: pv > 0.9 && lv < 0.5 ? (d) => _hEnd(d, w) : null,
            onVerticalDragStart: _vStart,
            onVerticalDragUpdate: _vUpdate,
            onVerticalDragEnd: _vEnd,
            child: Transform.translate(
              offset: Offset(swipe.value * pc * (wide ? 0.6 : 1), 0),
              child: Transform.rotate(
                angle: wide ? 0 : tilt * 0.05 * pc,
                child: Transform.scale(
                  scale: artScale,
                  child: Opacity(
                    opacity: (1 - tilt.abs() * 0.4 * pc).clamp(0.2, 1.0),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.horizontal(left: Radius.circular(rl), right: Radius.circular(rr)),
                        boxShadow: wide || pc < 0.99 || p.isAnimating || off.isAnimating
                            ? null
                            : [BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.35 * pc), blurRadius: 40 * (artScale - 0.6), offset: Offset(0, 12 * artScale))],
                      ),
                      child: _fadedArt(coverImg, artRect.size, rl, rr, hFade, vFade),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        // Название, кнопки и прогресс бара — над полосой обложки, как в настоящем мини-плеере
        if (compactO > 0)
          Positioned(
            left: box.left,
            top: box.top,
            width: bar.width,
            height: bar.height,
            child: IgnorePointer(child: Opacity(opacity: compactO, child: barLayer)),
          ),
        // Ручка сверху: в режиме во всю ширину лежит поверх обложки
        if (regO > 0 && lv < 1)
          Positioned(
            top: box.top + top + 6,
            left: 0,
            right: 0,
            child: Opacity(
              opacity: regO * (1 - lv),
              child: Center(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => collapse(),
                  onVerticalDragStart: _vStart,
                  onVerticalDragUpdate: _vUpdate,
                  onVerticalDragEnd: _vEnd,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 40, vertical: 8),
                    child: SizedBox(width: 36, height: 5, child: DecoratedBox(decoration: BoxDecoration(color: Color(0x99FFFFFF), borderRadius: BorderRadius.all(Radius.circular(3))))),
                  ),
                ),
              ),
            ),
          ),
      ]);
      },
    );
  }

  /// Обложка с растворением: вправо (полоса в баре) и вниз (полотно во всю ширину)
  Widget _fadedArt(Widget cover, Size sz, double rl, double rr, double hFade, double vFade) {
    final side = math.max(sz.width, sz.height);
    Widget img = ClipRRect(
      borderRadius: BorderRadius.horizontal(left: Radius.circular(rl), right: Radius.circular(rr)),
      child: cover,
    );
    if (side <= 0) return const SizedBox.shrink();
    if (hFade < 0.999) {
      img = ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => LinearGradient(colors: const [Colors.black, Colors.black, Colors.transparent], stops: [0, hFade, 1]).createShader(r),
        child: img,
      );
    }
    if (vFade < 0.999) {
      img = ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [Colors.black, Colors.black, Colors.transparent],
          stops: [0, vFade, 1],
        ).createShader(r),
        child: img,
      );
    }
    return img;
  }

  /// То, что видно в баре, пока он ещё не вырос: название, пауза, полоска прогресса
  Widget _barContent(Track t, bool compact, double stripW) {
    final pl = s.player;
    // Как в настоящем мини-плеере: подсветка — под полосой обложки (она в контейнере), а название,
    // кнопки и полоска прогресса — над ней (этот слой лежит выше обложки)
    return Stack(children: [
      Row(children: [
        SizedBox(width: stripW - 26),
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16, color: Colors.white)),
            Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, color: Color(0xB8FFFFFF))),
          ]),
        ),
        SizedBox(width: 46, child: Icon(pl.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 30, color: Colors.white)),
        if (!compact) const SizedBox(width: 46, child: Icon(Icons.fast_forward_rounded, size: 32, color: Colors.white)),
        SizedBox(width: compact ? 8 : 10),
      ]),
      Positioned(left: 26, right: 26, bottom: 0, height: 2, child: _PixelProgress(player: pl)),
    ]);
  }

  /// Плеер во весь экран: шапка режима текста, текст или очередь, блок управления внизу
  Widget _regular(Track t, double w, double h, double top, double bottom, double controlsBottom, double lv, bool wide, {bool controlsOnly = false}) {
    final pl = s.player;
    final liked = s.library.isLiked(t.id);
    final likeBtn = _PressCircle(
      size: 48,
      bg: const Color(0x29FFFFFF),
      onTap: () {
        HapticFeedback.lightImpact();
        s.library.toggleLike(t.id);
      },
      child: Icon(liked ? Icons.favorite_rounded : Icons.favorite_border_rounded, size: 20, color: liked ? C.accent : Colors.white),
    );
    final moreBtn = _PressCircle(
      size: 48,
      bg: const Color(0x29FFFFFF),
      onTap: () => showTrackMenu(context, s, t, onToast: (m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)))),
      child: const Icon(Icons.more_horiz_rounded, size: 20, color: Colors.white),
    );
    final panelTop = top + 104;
    final panelBottom = controlsBottom + controlsHFor(lv);
    final topParts = <Widget>[
      // Шапка режима текста и очереди: рядом с маленькой обложкой
      if (lv > 0)
        Positioned(
          left: 92,
          right: 20,
          top: top + 34,
          child: Opacity(
            opacity: lv,
            child: Row(children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => goMenu(t),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                    Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, color: Color(0xB8FFFFFF))),
                  ]),
                ),
              ),
              likeBtn,
              const SizedBox(width: 8),
              moreBtn,
            ]),
          ),
        ),
      if (lv > 0)
        Positioned(
          left: 0,
          right: 0,
          top: panelTop,
          bottom: panelBottom,
          child: IgnorePointer(
            ignoring: lv < 0.5,
            child: Opacity(
              opacity: lv,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: panel == _Panel.lyrics
                    ? Padding(key: const ValueKey('lyr'), padding: const EdgeInsets.symmetric(horizontal: 8), child: RepaintBoundary(child: LyricsView(services: s, track: t)))
                    : _QueuePanel(key: const ValueKey('queue'), services: s),
              ),
            ),
          ),
        ),
    ];
    // Блок управления — отдельным слоем своего размера: при раскрытии плеера прозрачность меняется только
    // у него, а не у целого экрана (слой прозрачности во весь экран на каждом кадре и давал рывки)
    final controls = Column(mainAxisSize: MainAxisSize.min, children: [
            // Название и звезда: в режиме текста уезжают в шапку
            ClipRect(
              child: Align(
                alignment: Alignment.topCenter,
                heightFactor: 1 - lv,
                child: Opacity(
                  opacity: 1 - lv,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(children: [
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => goMenu(t),
                          child: Column(key: _nameKey, crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700, letterSpacing: -0.2)),
                            Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 19, color: Color(0xB8FFFFFF))),
                          ]),
                        ),
                      ),
                      if (s.wave.active && w >= 390) ...[
                        _PressCircle(size: 34, bg: const Color(0x29FFFFFF), onTap: s.wave.dislike, child: const Icon(Icons.thumb_down_alt_outlined, size: 18, color: Colors.white)),
                        const SizedBox(width: 8),
                        _PressCircle(
                            size: 34,
                            bg: const Color(0x29FFFFFF),
                            onTap: s.wave.upvote,
                            child: Icon(s.wave.isUpvoted(t.id) ? Icons.thumb_up_alt_rounded : Icons.thumb_up_alt_outlined,
                                size: 18, color: s.wave.isUpvoted(t.id) ? C.accent : Colors.white)),
                        const SizedBox(width: 8),
                      ],
                      likeBtn,
                      const SizedBox(width: 8),
                      moreBtn,
                    ]),
                  ),
                ),
              ),
            ),
            // Время и полоска меняются несколько раз в секунду: перерисовываются только они
            RepaintBoundary(
              child: _EverySecond(
              player: pl,
              builder: (position) {
                final max = pl.duration.inMilliseconds.toDouble();
                final value = max <= 0 ? 0.0 : (position.inMilliseconds / max).clamp(0.0, 1.0).toDouble();
                return _ElasticSeek(
                  value: value,
                  elapsed: time(position),
                  remain: '−${time(pl.duration - position < Duration.zero ? Duration.zero : pl.duration - position)}',
                  onSeek: max <= 0 ? null : (v) => pl.seek(Duration(milliseconds: (v * max).round())),
                );
              },
            ),
            ),
            const SizedBox(height: 6),
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              Tooltip(message: switch (pl.repeat) { RepeatSetting.off => 'Повтор выключен', RepeatSetting.all => 'Повтор очереди', RepeatSetting.one => 'Повтор трека' },
                child: _PressCircle(size: 40, onTap: pl.cycleRepeat, child: Icon(pl.repeat == RepeatSetting.one ? Icons.repeat_one_rounded : Icons.repeat_rounded, size: 24, color: pl.repeat == RepeatSetting.off ? C.muted : C.accent))),
              _PressCircle(size: 56, onTap: pl.previous, child: const Icon(Icons.fast_rewind_rounded, size: 38, color: Colors.white)),
              _PressCircle(
                size: 76,
                onTap: () {
                  HapticFeedback.lightImpact();
                  pl.toggle();
                },
                child: Icon(pl.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 58, color: Colors.white),
              ),
              _PressCircle(size: 56, onTap: pl.next, child: const Icon(Icons.fast_forward_rounded, size: 38, color: Colors.white)),
              Tooltip(message: pl.shuffle ? 'Случайное воспроизведение включено' : 'Случайное воспроизведение выключено',
                child: _PressCircle(size: 40, onTap: pl.toggleShuffle, child: Icon(Icons.shuffle_rounded, size: 24, color: pl.shuffle ? C.accent : C.muted))),
            ]),
            const SizedBox(height: 8),
            if (s.wave.active && w < 390 && lv < 0.5) Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _PressCircle(size: 44, onTap: s.wave.dislike, child: const Icon(Icons.thumb_down_alt_outlined, size: 20)),
              _PressCircle(size: 44, onTap: s.wave.upvote, child: Icon(Icons.thumb_up_alt_rounded, size: 20, color: s.wave.isUpvoted(t.id) ? C.accent : C.text)),
            ]),
            Row(children: [
              _PressCircle(
                size: 44,
                bg: lv > 0.5 && panel == _Panel.lyrics ? const Color(0xE6FFFFFF) : Colors.transparent,
                onTap: () => openPanel(_Panel.lyrics),
                child: Icon(Icons.chat_bubble_outline_rounded, size: 22, color: lv > 0.5 && panel == _Panel.lyrics ? const Color(0xFF1A1A1A) : const Color(0xC0FFFFFF)),
              ),
              const Expanded(child: Center(child: _OutputPill())),
              _PressCircle(
                size: 44,
                bg: lv > 0.5 && panel == _Panel.queue ? const Color(0xE6FFFFFF) : Colors.transparent,
                onTap: () => openPanel(_Panel.queue),
                child: Icon(Icons.queue_music_rounded, size: 24, color: lv > 0.5 && panel == _Panel.queue ? const Color(0xFF1A1A1A) : const Color(0xC0FFFFFF)),
              ),
            ]),
          ]);
    return controlsOnly ? controls : Stack(children: topParts);
  }

  /// Высота блока управления: в режиме текста строка с названием уходит в шапку
  double controlsHFor(double lv) => 198 + 86 * (1 - lv);
}

/// Кнопка плеера: сжимается до 85% сразу при касании, за ней проявляется мягкий круг
class _PressCircle extends StatefulWidget {
  const _PressCircle({required this.size, required this.onTap, required this.child, this.bg = Colors.transparent});
  final double size;
  final VoidCallback? onTap;
  final Widget child;
  final Color bg;

  @override
  State<_PressCircle> createState() => _PressCircleState();
}

class _PressCircleState extends State<_PressCircle> {
  bool down = false;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => down = true),
        onTapCancel: () => setState(() => down = false),
        onTapUp: (_) => setState(() => down = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: down ? 0.85 : 1,
          duration: Duration(milliseconds: down ? 100 : 220),
          curve: down ? Curves.easeOut : Curves.easeOutBack,
          child: SizedBox(
            width: widget.size,
            height: widget.size,
            child: Stack(alignment: Alignment.center, children: [
              DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: widget.bg), child: const SizedBox.expand()),
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: AnimatedOpacity(
                    opacity: down ? 1 : 0,
                    duration: Duration(milliseconds: down ? 80 : 260),
                    child: const DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: Color(0x29FFFFFF))),
                  ),
                ),
              ),
              widget.child,
            ]),
          ),
        ),
      );
}

/// Ползунок перемотки: под пальцем толще и шире, за краем тянется до 9 px и пружинит обратно
class _ElasticSeek extends StatefulWidget {
  const _ElasticSeek({required this.value, required this.elapsed, required this.remain, required this.onSeek});
  final double value;
  final String elapsed;
  final String remain;
  final ValueChanged<double>? onSeek;

  @override
  State<_ElasticSeek> createState() => _ElasticSeekState();
}

class _ElasticSeekState extends State<_ElasticSeek> with TickerProviderStateMixin {
  late final AnimationController active = AnimationController.unbounded(vsync: this)..addListener(() => setState(() {}));
  late final AnimationController stretch = AnimationController.unbounded(vsync: this)..addListener(() => setState(() {}));
  double? dragValue;
  double width = 1;

  // Куда перемотали: держим это место, пока плеер не дошёл до него сам. Иначе после отпускания
  // полоса на миг возвращалась на старое место (позиция от движка приходит чуть позже)
  double? pending;
  DateTime pendingAt = DateTime(2000);

  void _seekTo(double f) {
    pending = f;
    pendingAt = DateTime.now();
    widget.onSeek!(f);
  }

  bool get reduce => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  @override
  void dispose() {
    active.dispose();
    stretch.dispose();
    super.dispose();
  }

  void _at(double x) {
    final f = x / width;
    final over = f < 0 ? f * width : (f > 1 ? (f - 1) * width : 0.0);
    stretch.value = rubber(over, 60).clamp(-9.0, 9.0);
    setState(() => dragValue = f.clamp(0.0, 1.0));
  }

  @override
  Widget build(BuildContext context) {
    final a = active.value.clamp(0.0, 1.2);
    final p = pending;
    if (p != null && ((widget.value - p).abs() < 0.01 || DateTime.now().difference(pendingAt) > const Duration(milliseconds: 1500))) pending = null;
    final v = dragValue ?? pending ?? widget.value;
    final inset = 9 * (1 - a.clamp(0.0, 1.0));
    final st = stretch.value;
    final hgt = 6 + 6 * a - st.abs() * 0.3;
    const small = TextStyle(fontSize: 12, fontWeight: FontWeight.w500, fontFeatures: [ui.FontFeature.tabularFigures()]);
    return LayoutBuilder(builder: (context, c) {
      width = c.maxWidth;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: widget.onSeek == null
            ? null
            : (d) {
                springTo(active, 1, response: 0.3, damping: 0.75, reduce: reduce);
                _at(d.localPosition.dx);
              },
        onHorizontalDragUpdate: widget.onSeek == null ? null : (d) => _at(d.localPosition.dx),
        onHorizontalDragEnd: widget.onSeek == null
            ? null
            : (_) {
                final f = dragValue;
                if (f != null) _seekTo(f);
                setState(() => dragValue = null);
                springTo(active, 0, response: 0.35, damping: 0.7, reduce: reduce);
                springTo(stretch, 0, response: 0.3, damping: 0.6, reduce: reduce);
              },
        onTapUp: widget.onSeek == null ? null : (d) => setState(() => _seekTo((d.localPosition.dx / width).clamp(0.0, 1.0))),
        child: Column(children: [
          SizedBox(
            height: 28,
            child: Stack(children: [
              Positioned(
                left: inset - math.min(0.0, st),
                right: inset - math.max(0.0, st),
                top: (28 - hgt) / 2,
                height: hgt,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Stack(children: [
                    const Positioned.fill(child: ColoredBox(color: Color(0x40FFFFFF))),
                    FractionallySizedBox(
                      widthFactor: v.clamp(0.0, 1.0),
                      heightFactor: 1,
                      child: ColoredBox(color: a > 0.5 ? Colors.white : const Color(0xD9FFFFFF)),
                    ),
                  ]),
                ),
              ),
            ]),
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: inset),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(widget.elapsed, style: small.copyWith(color: a > 0.5 ? const Color(0xF2FFFFFF) : const Color(0x99FFFFFF))),
              Text(widget.remain, style: small.copyWith(color: a > 0.5 ? const Color(0xF2FFFFFF) : const Color(0x99FFFFFF))),
            ]),
          ),
        ]),
      );
    });
  }
}

/// Очередь внутри плеера: перемешать, повтор, таймер сна и что играет дальше
class _QueuePanel extends StatelessWidget {
  const _QueuePanel({super.key, required this.services});
  final MobileServices services;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: Listenable.merge([services.player, SleepTimer.of(services.player)]),
        builder: (context, _) {
          final p = services.player;
          final timer = SleepTimer.of(p);
          final ids = p.queue;
          final next = [for (var i = p.index + 1; i < ids.length; i++) i];
          Widget pill(IconData icon, String label, bool on, VoidCallback onTap) => Expanded(
                child: _PillButton(icon: icon, label: label, on: on, onTap: onTap),
              );
          return ReorderableListView.builder(
            buildDefaultDragHandles: false,
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
            itemCount: next.length,
            proxyDecorator: (child, _, __) => Material(color: Colors.transparent, child: child),
            onReorder: (from, to) {
              if (to > from) to--;
              p.moveInQueue(next[from], next[to]);
            },
            header: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                pill(Icons.shuffle_rounded, 'Перемешать', p.shuffle, () {
                  HapticFeedback.selectionClick();
                  p.toggleShuffle();
                }),
                const SizedBox(width: 8),
                pill(p.repeat == RepeatSetting.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                    switch (p.repeat) { RepeatSetting.off => 'Повтор', RepeatSetting.all => 'Повтор всего', RepeatSetting.one => 'Повтор трека' },
                    p.repeat != RepeatSetting.off, () {
                  HapticFeedback.selectionClick();
                  p.cycleRepeat();
                }),
                const SizedBox(width: 8),
                pill(Icons.bedtime_outlined, timer.active ? timer.label : 'Таймер', timer.active, () => showSleepTimer(context, timer)),
              ]),
              Padding(
                padding: const EdgeInsets.only(top: 18, bottom: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                  const Expanded(child: Text('Далее', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
                  if (next.isNotEmpty)
                    GestureDetector(
                      onTap: () {
                        for (var i = ids.length - 1; i > p.index; i--) {
                          p.removeAt(i);
                        }
                      },
                      child: Text('Очистить', style: TextStyle(fontSize: 14, color: C.accent, fontWeight: FontWeight.w600)),
                    ),
                ]),
              ),
              if (next.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: Text('Дальше ничего нет', style: TextStyle(color: Color(0x99FFFFFF)))),
            ]),
            itemBuilder: (_, k) {
              final qi = next[k];
              final t = services.library.data.tracks[ids[qi]];
              if (t == null) return SizedBox.shrink(key: ValueKey('q$k${ids[qi]}'));
              return Dismissible(
                key: ValueKey('q${ids[qi]}$qi'),
                direction: DismissDirection.endToStart,
                onDismissed: (_) => p.removeAt(qi),
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 16),
                  color: const Color(0x33FF453A),
                  child: const Icon(Icons.remove_circle_outline_rounded, color: Color(0xFFFF8A80)),
                ),
                child: InkWell(
                  onTap: () => p.jumpTo(qi),
                  child: Container(
                    height: 58,
                    decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0x1FFFFFFF), width: 0.5))),
                    child: Row(children: [
                      TrackCover(services: services, track: t, size: 44, radius: 6),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                          Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: Color(0xA6FFFFFF))),
                        ]),
                      ),
                      ReorderableDragStartListener(
                        index: k,
                        child: const SizedBox(width: 36, height: 44, child: Icon(Icons.drag_handle_rounded, size: 22, color: Color(0x80FFFFFF))),
                      ),
                    ]),
                  ),
                ),
              );
            },
          );
        },
      );
}

class _PillButton extends StatelessWidget {
  const _PillButton({required this.icon, required this.label, required this.on, required this.onTap});
  final IconData icon;
  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: on ? const Color(0xEBFFFFFF) : const Color(0x24FFFFFF),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            height: 44,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 18, color: on ? const Color(0xFF1A1A1A) : Colors.white),
              const SizedBox(width: 6),
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: on ? const Color(0xFF1A1A1A) : Colors.white)),
              ),
            ]),
          ),
        ),
      );
}

/// Вид плеера из настроек: обложка и фон. Читается при запуске и после смены в настройках
void loadPlayerLook(MobileServices s) {
  mobileDockPinned.value = s.settings.viewOf('mobile.dockPinned', '0') == '1';
  playerCoverMode.value = s.settings.viewOf('mobile.cover', 'square') == 'full' ? 'full' : 'square';
  final bg = s.settings.viewOf('mobile.bg', 'live');
  MobileAmbient.mode.value = const ['live', 'soft', 'reactive'].contains(bg) ? bg : 'live';
}

/// Настройки «Плеер»: какой обложка и как ведёт себя фон
class PlayerLookPage extends StatefulWidget {
  const PlayerLookPage({super.key, required this.services});
  final MobileServices services;

  @override
  State<PlayerLookPage> createState() => _PlayerLookPageState();
}

class _PlayerLookPageState extends State<PlayerLookPage> {
  MobileServices get s => widget.services;

  void _set(String key, String value) {
    HapticFeedback.selectionClick();
    s.settings.view[key] = value;
    loadPlayerLook(s);
    unawaited(s.library.saveSettings());
    setState(() {});
  }

  Widget _group(String label, List<Widget> rows, {String? foot}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [KitSection(label), KitGroup(glass: true, children: rows, footer: foot)],
      );

  Widget _row(IconData icon, String title, String sub, bool on, VoidCallback onTap) => Semantics(
        selected: on,
        child: KitRow(
          leading: _SettingsIcon(icon, accent: on),
          title: title,
          subtitle: sub,
          onTap: onTap,
          chevron: false,
          trailing: SizedBox(width: 24, child: on ? Icon(Icons.check_rounded, color: C.accent, size: 22) : null),
        ),
      );

  // Предпросмотр — статическая схема, а не второй экземпляр PlayerSheet:
  // не загружает обложки, не слушает позицию, не запускает таймер или GL-фон.
  Widget _preview(bool wide, bool live) => RepaintBoundary(
        child: Container(
          width: 136,
          height: 208,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(17),
            border: Border.all(color: C.line),
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomRight,
              colors: live
                  ? const [Color(0xFF71453F), Color(0xFF322338), Color(0xFF171722)]
                  : const [Color(0xFF48343E), Color(0xFF322838)],
            ),
          ),
          child: Stack(children: [
            if (wide)
              Positioned(
                left: 0, top: 0, right: 0, height: 128,
                child: DecoratedBox(decoration: BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                    colors: [const Color(0xFFC67C58), const Color(0xFF774253), (live ? const Color(0xFF322338) : const Color(0xFF48343E)).withValues(alpha: 0)]),
                )),
              )
            else
              const Positioned(
                left: 21, right: 21, top: 22, height: 94,
                child: DecoratedBox(decoration: BoxDecoration(
                  borderRadius: BorderRadius.all(Radius.circular(9)),
                  gradient: LinearGradient(colors: [Color(0xFFC67C58), Color(0xFF774253)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                )),
              ),
            const Positioned(left: 51, top: 7, width: 34, height: 3,
                child: DecoratedBox(decoration: BoxDecoration(color: Color(0xA6FFFFFF), borderRadius: BorderRadius.all(Radius.circular(2))))),
            Positioned(left: 12, right: 12, bottom: 12, child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Название трека', maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 10, color: Colors.white)),
                const Text('Исполнитель', style: TextStyle(fontSize: 9, color: C.muted)),
                const SizedBox(height: 8),
                Container(height: 3, decoration: BoxDecoration(color: C.raised, borderRadius: BorderRadius.circular(2)),
                  alignment: Alignment.centerLeft, child: FractionallySizedBox(widthFactor: 0.4,
                    child: Container(color: Colors.white70))),
                const SizedBox(height: 9),
                const Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  Icon(Icons.skip_previous_rounded, size: 17, color: Colors.white),
                  Icon(Icons.pause_rounded, size: 22, color: Colors.white),
                  Icon(Icons.skip_next_rounded, size: 17, color: Colors.white),
                ]),
              ],
            )),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final cover = playerCoverMode.value;
    final bg = MobileAmbient.mode.value;
    return _SettingsScaffold(
      services: s,
      title: 'Плеер',
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Column(children: [
            _preview(cover == 'full', bg == 'live'),
            const SizedBox(height: 8),
            const Text('Предпросмотр компоновки', style: TextStyle(color: C.faint, fontSize: 12)),
          ]),
        ),
        _group('Обложка', [
          _row(Icons.crop_square_rounded, 'Квадрат', 'Обложка под ручкой плеера', cover == 'square', () => _set('mobile.cover', 'square')),
          _row(Icons.fullscreen_rounded, 'Во всю ширину', 'От верхнего края, снизу растворяется в фон', cover == 'full', () => _set('mobile.cover', 'full')),
        ]),
        _group('Фон', [
          _row(Icons.waves_rounded, 'Живой', 'Цвета из обложки медленно плывут', bg == 'live', () => _set('mobile.bg', 'live')),
          _row(Icons.image_outlined, 'Спокойный', 'Неподвижный фон. Меньше расход батареи', bg != 'live', () => _set('mobile.bg', 'soft')),
        ], foot: 'Если в Android выключены анимации, фон всегда спокойный.'),
        _group('Нижняя панель', [
          SwitchListTile(
            title: const Text('Закрепить мини-плеер'),
            subtitle: const Text('Не сворачивать нижнюю панель при прокрутке'),
            value: mobileDockPinned.value,
            onChanged: (v) => _set('mobile.dockPinned', v ? '1' : '0'),
          ),
        ]),
      ],
    );
  }
}

// ───────────────────────────── запуск ─────────────────────────────

/// Первый кадр приложения повторяет системную заставку Android: чёрный фон, тёмный круг, жёлтый знак.
/// Дальше круг растягивается ровно в стекло мини-плеера, части знака складываются в его кнопку
/// (пауза или пуск), вокруг проявляется Главная, а заставка гаснет — под ней уже настоящий бар.
class LaunchMorph extends StatefulWidget {
  const LaunchMorph({super.key, required this.services});
  final MobileServices services;

  @override
  State<LaunchMorph> createState() => _LaunchMorphState();
}

class _LaunchMorphState extends State<LaunchMorph> with TickerProviderStateMixin {
  // Только при холодном запуске: если процесс жив, заставки нет
  static bool _played = false;
  late bool active = !_played;
  late final AnimationController morph = AnimationController(vsync: this, duration: const Duration(milliseconds: 650));
  late final AnimationController fade = AnimationController(vsync: this, duration: const Duration(milliseconds: 200));
  Rect? target;
  bool compact = false;
  bool playing = false;

  @override
  void initState() {
    super.initState();
    _played = true;
    if (active) unawaited(_run());
  }

  @override
  void dispose() {
    morph.dispose();
    fade.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final start = DateTime.now();
    // Ждём, пока встанет мини-плеер с прошлым треком; нет трека — заставка просто гаснет
    while (mounted) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final waited = DateTime.now().difference(start).inMilliseconds;
      final hasTrack = widget.services.player.current != null;
      if (hasTrack && MiniBarSpot.rect != null) break;
      if (waited > 1500 || (!hasTrack && waited > 700)) break;
    }
    if (!mounted) return;
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    target = widget.services.player.current != null ? MiniBarSpot.rect : null;
    compact = MiniBarSpot.compact;
    playing = widget.services.player.playing;
    if (target != null && !reduce) await morph.forward();
    if (!mounted) return;
    await fade.forward();
    if (mounted) setState(() => active = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!active) return const SizedBox.shrink();
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: Listenable.merge([morph, fade]),
        builder: (_, __) => CustomPaint(
          size: Size.infinite,
          painter: _LaunchPainter(
            t: const Cubic(0.32, 0.72, 0, 1).transform(morph.value),
            fade: fade.value,
            target: target,
            compact: compact,
            playing: playing,
          ),
        ),
      ),
    );
  }
}

class _LaunchPainter extends CustomPainter {
  _LaunchPainter({required this.t, required this.fade, required this.target, required this.compact, required this.playing});
  final double t;
  final double fade;
  final Rect? target;
  final bool compact;
  final bool playing;

  static const _a = [Offset(372, 162), Offset(616, 394), Offset(512, 474), Offset(372, 352)];
  static const _b = [Offset(372, 676), Offset(674, 446), Offset(772, 532), Offset(372, 858)];

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = 1 - fade;
    if (alpha <= 0) return;
    final c = size.center(Offset.zero);
    Offset logo(Offset p) => c + (p - const Offset(512, 512)) * (160 / 1024);
    final tgt = target;
    // Экран вокруг: чёрный, гаснет во второй половине
    final bg = (1 - ((t - 0.4) / 0.6).clamp(0.0, 1.0)) * alpha;
    if (bg > 0) canvas.drawRect(Offset.zero & size, Paint()..color = Color.fromRGBO(0, 0, 0, bg));
    final circle = Rect.fromCircle(center: c, radius: 80);
    final box = tgt == null ? circle : Rect.lerp(circle, tgt, t)!;
    final r = tgt == null ? 80.0 : 80 + (tgt.height / 2 - 80) * t;
    final cap = Color.lerp(const Color(0xFF242424), const Color(0xF01E1E22), t)!;
    canvas.drawRRect(RRect.fromRectAndRadius(box, Radius.circular(r)), Paint()..color = cap.withValues(alpha: cap.a * alpha));
    // Части знака → кнопка мини-плеера: две полоски паузы или две половины треугольника пуска
    List<Offset> icon(List<Offset> pts) {
      if (tgt == null) return pts.map(logo).toList();
      final cx = tgt.right - (compact ? 8 : 10) - (compact ? 0 : 46) - 23;
      final cy = tgt.center.dy;
      return [for (final p in pts) Offset(cx + (p.dx - 12) * 1.25, cy + (p.dy - 12) * 1.25)];
    }
    final a1 = icon(playing ? const [Offset(6, 5), Offset(10, 5), Offset(10, 19), Offset(6, 19)] : const [Offset(8, 6), Offset(18.5, 12), Offset(8, 12), Offset(8, 12)]);
    final b1 = icon(playing ? const [Offset(14, 5), Offset(18, 5), Offset(18, 19), Offset(14, 19)] : const [Offset(8, 12), Offset(18.5, 12), Offset(8, 18), Offset(8, 18)]);
    final ink = Color.lerp(const Color(0xFFE8CD4B), Colors.white, t)!.withValues(alpha: alpha);
    for (final (from, to) in [(_a, a1), (_b, b1)]) {
      final path = Path();
      for (var i = 0; i < 4; i++) {
        final p = Offset.lerp(logo(from[i]), to[i], tgt == null ? 0 : t)!;
        i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      path.close();
      canvas.drawPath(path, Paint()..color = ink);
    }
  }

  @override
  bool shouldRepaint(_LaunchPainter old) => old.t != t || old.fade != fade || old.target != target;
}


/// Перестраивается раз в секунду (когда меняется время на экране) или после перемотки,
/// а не на каждое событие позиции: так время и полоска не будят перерисовку без нужды
class _EverySecond extends StatefulWidget {
  const _EverySecond({required this.player, required this.builder});
  final PlayerController player;
  final Widget Function(Duration position) builder;

  @override
  State<_EverySecond> createState() => _EverySecondState();
}

class _EverySecondState extends State<_EverySecond> {
  int _sec = -1;

  @override
  void initState() {
    super.initState();
    widget.player.position.addListener(_moved);
  }

  @override
  void dispose() {
    widget.player.position.removeListener(_moved);
    super.dispose();
  }

  void _moved() {
    final sec = widget.player.position.value.inSeconds;
    if (sec != _sec) setState(() => _sec = sec);
  }

  @override
  Widget build(BuildContext context) => widget.builder(widget.player.position.value);
}
