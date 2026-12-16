import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;

import '../app.dart';
import '../core/covers.dart' show CoverService;
import '../core/library.dart';
import '../core/log.dart';
import '../core/models.dart';
import '../core/social.dart';
import 'ambient.dart';
import 'company_view.dart';
import 'shell.dart';
import 'playlists_view.dart';
import 'profile_edit.dart';
import 'theme.dart';
import 'tracks_view.dart';
import 'web_pages.dart';
import 'web_views.dart';
import 'widgets.dart';
import 'glass_popup.dart';
import 'smooth_scroll.dart';

// Страницы исполнителя и пользователя: общая раскладка — цветной фон, круглое фото,
// имя, кнопки «i», «играть» и ещё одна, сетка «Топ-песни» и ряды плиток.

// ---------- цвет фона по обложке ----------

final Map<String, Color> _tintCache = {};

Future<Color?> _tintOf(Uint8List bytes, String key) async {
  final cached = _tintCache[key];
  if (cached != null) return cached;
  try {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 24);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    frame.image.dispose();
    codec.dispose();
    if (data == null) return null;
    var r = 0.0, g = 0.0, b = 0.0, w = 0.0;
    for (var i = 0; i + 3 < data.lengthInBytes; i += 4) {
      final pr = data.getUint8(i), pg = data.getUint8(i + 1), pb = data.getUint8(i + 2), pa = data.getUint8(i + 3);
      if (pa < 128) continue;
      final spread = (math.max(pr, math.max(pg, pb)) - math.min(pr, math.min(pg, pb))) / 255.0;
      final weight = 0.2 + spread; // яркие цвета важнее серых
      r += pr * weight;
      g += pg * weight;
      b += pb * weight;
      w += weight;
    }
    if (w == 0) return null;
    final avg = Color.fromARGB(255, (r / w).round(), (g / w).round(), (b / w).round());
    return _tintCache[key] = _darken(avg);
  } catch (_) {
    return null;
  }
}

Color _darken(Color c) {
  final hsl = HSLColor.fromColor(c);
  return hsl.withLightness(0.32).withSaturation(math.min(hsl.saturation, 0.5)).toColor();
}

/// Цвет обложки, если уже посчитан (без ожидания)
Color? trackTintNow(AppServices app, Track t) => _tintCache[app.covers.keyOf(t)];

Future<Color?> trackTint(AppServices app, Track t) async {
  final key = app.covers.keyOf(t);
  final cached = _tintCache[key];
  if (cached != null) return cached;
  final bytes = await app.covers.forTrack(t, px: 160);
  if (bytes == null) return null;
  return _tintOf(bytes, key);
}

// ---------- общая раскладка ----------

class ProfileLayout extends StatefulWidget {
  final bool compact;
  final Widget avatar;
  final Future<Color?>? tintFuture;
  final Color? tintNow;
  final String name;
  final String? subtitle;
  final VoidCallback? onPlay;
  final VoidCallback? onInfo;
  final Widget? thirdButton;
  final List<Widget> sections;

  /// Свой баннер человека (id картинки на Диске): показывается сверху и плавно уходит в фон
  final String? bannerFileId;

  /// Сила размытия баннера (сигма); у каждого человека своя, по умолчанию 6
  final double bannerBlur;

  /// Чем красить фон окна, пока открыт этот профиль (важнее обложки текущего трека)
  final AmbientSource? ambient;
  /// Дополнительные кнопки сбоку от шапки (например, «Слушать вместе»); на узком окне уходят под кнопки
  final Widget? extras;

  const ProfileLayout({
    super.key,
    required this.compact,
    required this.avatar,
    required this.name,
    required this.sections,
    this.tintFuture,
    this.tintNow,
    this.subtitle,
    this.onPlay,
    this.onInfo,
    this.thirdButton,
    this.bannerFileId,
    this.bannerBlur = LibraryController.defaultBannerBlur,
    this.ambient,
    this.extras,
  });

  @override
  State<ProfileLayout> createState() => _ProfileLayoutState();
}

class _ProfileLayoutState extends State<ProfileLayout> {
  final _scroll = ScrollController();
  CoverService? _covers;
  String? _stripFor;
  int _stripSeq = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  /// Подкраска верхней полосы гаснет вместе с баннером
  void _onScroll() {
    if (!_scroll.hasClients) return;
    StripTint.fade.value = (1 - _scroll.offset / _fadeAt).clamp(0.0, 1.0).toDouble();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final c = Services.of(context).covers;
    if (!identical(_covers, c)) {
      _covers?.removeListener(_loadStrip);
      _covers = c..addListener(_loadStrip);
    }
    _loadStrip();
  }

  @override
  void didUpdateWidget(covariant ProfileLayout old) {
    super.didUpdateWidget(old);
    if (old.bannerFileId != widget.bannerFileId) _loadStrip();
  }

  /// Цвета верхней кромки баннера → верхняя полоса окна. Ждём ту же копию баннера, что показывает страница
  /// (не отдельную маленькую): раньше отдельная копия часто не успевала, и полоса оставалась серой
  Future<void> _loadStrip() async {
    final id = widget.bannerFileId;
    final covers = _covers;
    if (id == null || covers == null) {
      _stripFor = null;
      _stripSeq++;
      WidgetsBinding.instance.addPostFrameCallback((_) => StripTint.release(this));
      return;
    }
    if (_stripFor == id) return; // уже взяли или берём
    _stripFor = id;
    final seq = ++_stripSeq;
    final bytes = await waitBannerBytes(covers, id);
    if (!mounted || seq != _stripSeq) return;
    if (bytes == null) {
      AppLog.info('Верхняя полоса: баннер $id не загрузился');
      _stripFor = null; // следующий сигнал обложек попробует снова
      return;
    }
    // Рамка баннера: ширина как у страницы, высота — треть ширины в пределах 300…620 (см. _Banner)
    final span = StripTint.span.value;
    final width = span == null ? 1200.0 : span.$2 - span.$1;
    Color? tone;
    final list = await StripTint.sample(bytes, boxAspect: width / (width / 3).clamp(300.0, 620.0), onTone: (c) => tone = c);
    if (!mounted || seq != _stripSeq) return;
    if (list == null) {
      AppLog.info('Верхняя полоса: не удалось взять цвета баннера $id');
      return;
    }
    StripTint.claim(this, list, tone: tone);
    _onScroll();
  }

  /// На какой высоте прокрутки баннер исчезает совсем
  static const _fadeAt = 360.0;

  @override
  void dispose() {
    _covers?.removeListener(_loadStrip);
    _stripSeq++;
    final me = this;
    WidgetsBinding.instance.addPostFrameCallback((_) => StripTint.release(me));
    _scroll.dispose();
    super.dispose();
  }

  /// Баннер (или градиент) уезжает вверх медленнее страницы, растворяется и чуть увеличивается
  Widget _backdrop(Widget child) => Positioned.fill(
        // Увеличенная картинка не должна выезжать за вкладку на левую панель
        child: ClipRect(
         child: AnimatedBuilder(
          animation: _scroll,
          builder: (context, c) {
            final off = _scroll.hasClients ? _scroll.offset.clamp(0.0, 4000.0).toDouble() : 0.0;
            final t = (off / _fadeAt).clamp(0.0, 1.0);
            return Opacity(
              opacity: 1 - t,
              child: Transform.translate(
                offset: Offset(0, -off * 0.5),
                child: Transform.scale(scale: 1 + 0.08 * t, alignment: Alignment.topCenter, child: c),
              ),
            );
          },
          child: child,
         ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final compact = widget.compact;
    final avatar = widget.avatar;
    final name = widget.name;
    final subtitle = widget.subtitle;
    final onPlay = widget.onPlay;
    final onInfo = widget.onInfo;
    final thirdButton = widget.thirdButton;
    final sections = widget.sections;
    final bannerFileId = widget.bannerFileId;
    final tintFuture = widget.tintFuture;
    final tintNow = widget.tintNow;
    final pad = compact ? 20.0 : 40.0;
    final photo = compact ? 160.0 : 220.0;
    Widget page(Color? tint) {
      return Stack(children: [
        if (bannerFileId != null)
          _backdrop(Align(alignment: Alignment.topCenter, child: _Banner(fileId: bannerFileId, blur: widget.bannerBlur)))
        else
          // Свечение цветом профиля — на всё окно, плавное, медленно «дышит»
          AmbientGlow(color: tint?.withValues(alpha: 0.4)),
        CustomScrollView(controller: _scroll, slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad, 56, pad, 0),
              child: Column(children: [
                SizedBox.square(dimension: photo, child: ClipOval(child: avatar)),
                const SizedBox(height: 26),
                SelectionArea(
                  child: Text(name,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: display(compact ? 28 : 40, weight: FontWeight.w700)),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 10),
                  SelectionArea(
                    child: Text(subtitle!, textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 15)),
                  ),
                ],
                const SizedBox(height: 22),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  _roundButton(Icons.info_outline_rounded, onInfo, tooltip: 'О странице'),
                  const SizedBox(width: 16),
                  _playButton(onPlay),
                  const SizedBox(width: 16),
                  thirdButton ?? const SizedBox.square(dimension: 42),
                ]),
                if (widget.extras != null && compact) ...[const SizedBox(height: 16), widget.extras!],
              ]),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad, 40, pad, 48),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: sections),
            ),
          ),
        ]),
        if (widget.extras != null && !compact)
          Positioned(
            right: pad,
            top: 56 + photo / 2 - 40,
            width: 220,
            child: AnimatedBuilder(
              animation: _scroll,
              builder: (context, c) => Transform.translate(offset: Offset(0, -(_scroll.hasClients ? _scroll.offset : 0.0)), child: c),
              child: widget.extras!,
            ),
          ),
      ]);
    }

    final body = tintFuture == null
        ? page(tintNow)
        : FutureBuilder<Color?>(
            future: tintFuture,
            initialData: tintNow,
            builder: (context, snap) => page(snap.data ?? tintNow),
          );
    return AmbientOverride(source: widget.ambient, child: body);
  }
}

/// Слабее этого размытия баннер берётся в оригинальном размере, а не в уменьшенной копии 640 px
const _sharpBannerBelow = 9.0;

/// Баннер профиля вместо градиента: немного затемнён и размыт, чтобы текст поверх читался; низ плавно уходит в фон
class _Banner extends StatelessWidget {
  final String fileId;
  final double blur;
  const _Banner({required this.fileId, required this.blur});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      // Карточка со скруглёнными углами и отступом от краёв: раньше баннер упирался в панель и шапку окна
      const margin = 12.0;
      final w = box.maxWidth - margin * 2;
      final h = (w / 3).clamp(300.0, 620.0).toDouble();
      // Края растворяются в фон окна по плавной кривой — без резкой границы и без «лесенки»
      List<Color> fade(int n, {bool reverse = false}) => [
            for (var i = 0; i <= n; i++)
              () {
                final t = i / n;
                final e = t * t * (3 - 2 * t);
                return Colors.white.withValues(alpha: reverse ? 1 - e : e);
              }(),
          ];
      final steps = [for (var i = 0; i <= 12; i++) i / 12];
      // Свой слой: баннер не перерисовывается заново от прокрутки страницы, и нижний край не мерцает
      return RepaintBoundary(
       child: Padding(
        // Сверху без отступа и скругления: баннер упирается в верхнюю полосу окна, а та подкрашена его цветами
        padding: const EdgeInsets.fromLTRB(margin, 0, margin, 0),
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
          child: ShaderMask(
            // снизу: плавно в прозрачность с середины; к 96 % высоты баннер уже полностью прозрачен,
            // чтобы у самого края не оставалась тонкая линия
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.white, Colors.white, ...fade(12, reverse: true), const Color(0x00FFFFFF)],
              stops: [0.0, 0.45, for (final s in steps) 0.45 + s * 0.51, 1.0],
            ).createShader(r),
            child: ShaderMask(
              // по бокам: мягко растворяется у левого и правого края
              blendMode: BlendMode.dstIn,
              shaderCallback: (r) => LinearGradient(
                colors: [...fade(12), ...fade(12, reverse: true)],
                stops: [for (final s in steps) s * 0.12, for (final s in steps) 0.88 + s * 0.12],
              ).createShader(r),
              // ClipRect: размытие рисует и за краем своего прямоугольника, это и давало линию на нижней границе
              child: ClipRect(
               child: _SpanReport(
               child: SizedBox(
                width: w,
                height: h,
                child: Stack(fit: StackFit.expand, children: [
                  bannerPicture(
                    blur: blur,
                    // Сильно размытому баннеру хватает копии в 640 px (грузится мгновенно). При слабом размытии копия
                    // растягивается и сквозь блюр видны «лесенки», поэтому берём оригинал
                    child: CoverImage(track: null, fileId: fileId, label: '', size: w, height: h, radius: 0, maxPx: blur < _sharpBannerBelow ? null : 640),
                  ),
                  ColoredBox(color: Colors.black.withValues(alpha: 0.4)),
                ]),
               ),
               ),
              ),
            ),
          ),
        ),
       ),
      );
    });
  }
}

/// Картинка баннера (или аватарки) для фона окна и верхней полосы: любая уже загруженная копия, иначе ждём ту, что грузит
/// страница (сигнал сервиса обложек или проверка раз в 400 мс), не дольше [limit]
Future<Uint8List?> waitBannerBytes(CoverService covers, String id, {Duration limit = const Duration(seconds: 30)}) async {
  Uint8List? peek() => covers.peekFile(id, px: 160) ?? covers.peekFile(id, px: 640) ?? covers.peekFile(id);
  final now = peek();
  if (now != null) return now;
  final done = Completer<Uint8List?>();
  void check() {
    final b = peek();
    if (b != null && !done.isCompleted) done.complete(b);
  }

  covers.forFile(id, px: 640).then((b) {
    if (b != null && !done.isCompleted) done.complete(b);
  });
  covers.addListener(check);
  final timer = Timer.periodic(const Duration(milliseconds: 400), (_) => check());
  try {
    return await done.future.timeout(limit, onTimeout: () => null);
  } finally {
    covers.removeListener(check);
    timer.cancel();
  }
}

/// Сообщает верхней полосе окна, где по горизонтали стоит баннер
class _SpanReport extends SingleChildRenderObjectWidget {
  const _SpanReport({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSpanReport();
}

class _RenderSpanReport extends RenderProxyBox {
  (double, double)? _last;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (!attached || !hasSize) return;
    final left = localToGlobal(Offset.zero).dx;
    final span = (left, left + size.width);
    if (span == _last) return;
    _last = span;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (StripTint.span.value != span) StripTint.span.value = span;
    });
  }
}

/// Баннер с размытием: mirror, а не clamp — у краёв clamp тянет крайний ряд пикселей в полосы, тот самый «шов».
/// Одинаково выглядит на странице профиля и в предпросмотре окна «Мой профиль»
Widget bannerPicture({required double blur, required Widget child}) =>
    blur < 0.3 ? child : ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur, tileMode: TileMode.mirror), child: child);

Widget _roundButton(IconData icon, VoidCallback? onTap, {String tooltip = '', Color? color}) => Tooltip(
      message: tooltip,
      child: Material(
        color: const Color(0x33FFFFFF),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox.square(dimension: 42, child: Icon(icon, size: 20, color: color ?? Colors.white)),
        ),
      ),
    );

Widget _playButton(VoidCallback? onTap) => Tooltip(
      message: 'Слушать',
      child: Material(
        color: Colors.white,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: const SizedBox.square(dimension: 66, child: Icon(Icons.play_arrow_rounded, size: 38, color: Colors.black)),
        ),
      ),
    );

/// Заголовок раздела; со стрелкой «›», если раздел открывается целиком
class SectionTitle extends StatelessWidget {
  final String text;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// Рядом с заголовком (например, «обновление»)
  final Widget? badge;
  const SectionTitle(this.text, {super.key, this.onTap, this.trailing, this.badge});

  @override
  Widget build(BuildContext context) {
    final title = Row(mainAxisSize: MainAxisSize.min, children: [
      Text(text, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      if (onTap != null) const Icon(Icons.chevron_right_rounded, size: 22, color: C.muted),
    ]);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(children: [
        onTap == null ? title : InkWell(borderRadius: BorderRadius.circular(6), onTap: onTap, child: title),
        if (badge != null) ...[const SizedBox(width: 12), badge!],
        const Spacer(),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

// ---------- сетка «Топ-песни» ----------

/// Треки столбцами по три: слева направо, сверху вниз, как в Apple Music
class TrackGrid extends StatelessWidget {
  final List<Track> tracks;
  const TrackGrid({super.key, required this.tracks});

  static const _rows = 3;
  static const _cell = 70.0;

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return LayoutBuilder(builder: (context, box) {
      final cols = box.maxWidth >= 1150 ? 4 : (box.maxWidth >= 850 ? 3 : (box.maxWidth >= 560 ? 2 : 1));
      final shown = tracks.take(cols * _rows).toList();
      return ListenableBuilder(
        listenable: app.player,
        builder: (context, _) {
          final currentId = app.player.current?.id;
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (var c = 0; c < cols; c++) ...[
              if (c > 0) const SizedBox(width: 24),
              Expanded(
                child: Column(children: [
                  for (var r = 0; r < _rows; r++)
                    c * _rows + r < shown.length
                        ? _cellFor(context, app, shown, c * _rows + r, currentId)
                        : const SizedBox(height: _cell),
                ]),
              ),
            ],
          ]);
        },
      );
    });
  }

  Widget _cellFor(BuildContext context, AppServices app, List<Track> shown, int i, String? currentId) {
    final t = shown[i];
    final current = t.id == currentId;
    return SizedBox(
      height: _cell,
      child: TrackMenuHighlight(key: ValueKey(t.id), builder: (context, menuOpen, changed) => InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          if (current) {
            app.player.toggle();
          } else {
            app.player.playTracks(shown, i);
          }
        },
        onSecondaryTapUp: (d) => showTrackMenu(context, t, null, d.globalPosition, onMenuOpenChanged: changed),
        child: Container(
          decoration: BoxDecoration(color: menuOpen ? C.hoverOverlay : null, border: const Border(bottom: BorderSide(color: C.divider))),
          padding: const EdgeInsets.only(left: 4),
          child: Row(children: [
            CoverImage(track: t, size: 46, radius: 4),
            const SizedBox(width: 14),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: current ? C.accent : C.text)),
                const SizedBox(height: 3),
                // Название альбома — ссылка на альбом
                Links(
                  parts: [
                    LinkPart(t.displayAlbum, () => NavScope.of(context).go(Nav('album', t.albumKey))),
                    if (t.year.isNotEmpty) LinkPart(' · ${t.year}'),
                  ],
                  style: const TextStyle(color: C.muted, fontSize: 13),
                ),
              ]),
            ),
            TrackMenu(track: t, onMenuOpenChanged: changed),
          ]),
        ),
      )),
    );
  }
}

// ---------- ряд плиток с прокруткой ----------

class TileRow extends StatefulWidget {
  final String title;
  final List<Widget> tiles;
  final double tileWidth;
  final double height;

  /// «›» у заголовка — открыть раздел целиком
  final VoidCallback? onMore;

  /// Идёт обновление: плитки слегка затемнены (но нажимаются), рядом с заголовком значок «обновление»
  final bool updating;
  /// Stable, independent PageStorage identity for shelves nested in a vertical list.
  final String? storageId;
  const TileRow({super.key, required this.title, required this.tiles, this.tileWidth = 220, this.height = 270, this.onMore, this.updating = false, this.storageId});

  @override
  State<TileRow> createState() => _TileRowState();
}

class _TileRowState extends State<TileRow> {
  final _ctl = ScrollController();

  @override
  void dispose() {
    for (final position in _ctl.positions.toList()) {
      SmoothScroll.stopFor(position);
    }
    _ctl.dispose();
    super.dispose();
  }

  void _scroll(int dir) {
    if (!_ctl.hasClients) return;
    final to = (_ctl.offset + dir * (widget.tileWidth + 20) * 2).clamp(0.0, _ctl.position.maxScrollExtent).toDouble();
    _ctl.animateTo(to, duration: const Duration(milliseconds: 260), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final many = widget.tiles.length * (widget.tileWidth + 20) > 600;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(
        widget.title,
        onTap: widget.onMore,
        badge: widget.updating ? const UpdatingBadge() : null,
        trailing: many
            ? Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(onPressed: () => _scroll(-1), icon: const Icon(Icons.chevron_left_rounded), tooltip: 'Назад'),
                IconButton(onPressed: () => _scroll(1), icon: const Icon(Icons.chevron_right_rounded), tooltip: 'Вперёд'),
              ])
            : null,
      ),
      AnimatedOpacity(
        opacity: widget.updating ? 0.75 : 1,
        duration: const Duration(milliseconds: 220),
        child: SizedBox(
          height: widget.height,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(dragDevices: {PointerDeviceKind.touch, PointerDeviceKind.mouse}),
            child: ListView.separated(
              key: widget.storageId == null ? null : PageStorageKey('tile-row:${widget.storageId}'),
              controller: _ctl,
              primary: false,
              scrollDirection: Axis.horizontal,
              itemCount: widget.tiles.length,
              separatorBuilder: (_, __) => const SizedBox(width: 20),
              itemBuilder: (_, i) => SizedBox(width: widget.tileWidth, child: widget.tiles[i]),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// «Обновление» рядом с заголовком полки: вращающийся значок и подпись
class UpdatingBadge extends StatefulWidget {
  const UpdatingBadge({super.key});

  @override
  State<UpdatingBadge> createState() => _UpdatingBadgeState();
}

class _UpdatingBadgeState extends State<UpdatingBadge> with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      RotationTransition(turns: _spin, child: const Icon(Icons.sync_rounded, size: 16, color: C.muted)),
      const SizedBox(width: 6),
      const Text('обновление', style: TextStyle(color: C.muted, fontSize: 13)),
    ]);
  }
}

String _trackWhen(Track t) => t.added.isNotEmpty ? t.added : t.modified;

/// Треки исполнителя в порядке «Топ-песен»: чаще слушали, потом чаще лайкали, потом новее
List<Track> topTracksOf(AppServices app, Artist a) => List<Track>.of(a.tracks)
  ..sort((x, y) {
    final p = app.social.playsOf(y.id).compareTo(app.social.playsOf(x.id));
    if (p != 0) return p;
    final l = (app.lib.data.likes[y.id]?.length ?? 0).compareTo(app.lib.data.likes[x.id]?.length ?? 0);
    if (l != 0) return l;
    return _trackWhen(y).compareTo(_trackWhen(x));
  });

/// Плитка: квадратная обложка, название и подпись
Widget _tile(BuildContext context,
    {required Widget cover, required String title, required String subtitle, required VoidCallback onTap, VoidCallback? onPlay}) {
  return TileInk(
    onTap: onTap,
    onPlay: onPlay,
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      AspectRatio(aspectRatio: 1, child: cover),
      const SizedBox(height: 10),
      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
      const SizedBox(height: 3),
      Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
    ]),
  );
}

Widget _albumTile(BuildContext context, Album a) => _tile(
      context,
      cover: LayoutBuilder(builder: (context, box) => CoverImage(track: a.coverTrack, size: box.maxWidth, radius: 10)),
      title: a.title,
      subtitle: a.year.isEmpty ? countTracks(a.tracks.length) : '${a.year} · ${countTracks(a.tracks.length)}',
      onTap: () => NavScope.of(context).go(Nav('album', a.key)),
      onPlay: () => Services.of(context).player.playTracks(a.tracks, 0, inOrder: true),
    );

// ---------- страница исполнителя ----------

/// Страница исполнителя — одна и для библиотеки, и для поиска: шапка профиля,
/// дальше полная дискография из интернета, а в ней раздел «Скачанное» — что есть у вас
class ArtistProfilePage extends StatelessWidget {
  final String artistKey;
  final bool compact;

  /// id исполнителя на Deezer, если уже известен (пришли из поиска)
  final int? webId;
  const ArtistProfilePage({super.key, required this.artistKey, required this.compact, this.webId});

  static String _when(Track t) => _trackWhen(t);

  /// Главный ли исполнитель трека (первый в списке, у альбома — исполнитель альбома)
  static bool _primary(Track t, String key) {
    final names = t.albumArtist.isNotEmpty ? splitArtists(t.albumArtist) : t.artists;
    return names.isNotEmpty && names.first.toLowerCase() == key;
  }

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([app.lib, app.social]),
      builder: (context, _) {
        final lib = app.lib;
        final a = lib.artist(artistKey);
        if (a == null) {
          return const EmptyState(icon: Icons.mic_none_rounded, title: 'Исполнитель пропал', text: 'Его треки удалили из библиотеки.');
        }
        // Топ: чаще слушали, потом чаще лайкали, потом новее
        final ranked = topTracksOf(app, a);

        final own = <Album>[];
        final guest = <Album>[];
        for (final al in lib.albums) {
          if (!al.tracks.any((t) => t.artists.any((n) => n.toLowerCase() == a.key))) continue;
          (al.tracks.any((t) => _primary(t, a.key)) ? own : guest).add(al);
        }
        int byYear(Album x, Album y) {
          final r = y.year.compareTo(x.year);
          return r != 0 ? r : x.title.toLowerCase().compareTo(y.title.toLowerCase());
        }

        own.sort(byYear);
        guest.sort(byYear);

        final fav = lib.isFavArtist(a.key);
        final albumsN = a.albums;
        return ProfileLayout(
          compact: compact,
          // Фото из интернета; пока его нет — обложка одного из треков
          avatar: ArtistPhoto(name: a.name, size: 220, fallback: CoverImage(track: a.coverTrack, size: 220, radius: 0)),
          // Фон окна — по фото исполнителя; нет фото — по обложке одного из его треков
          ambient: AmbientSource(
            'artist:${a.key}',
            url: () async => (app.web.artistCached(a.name) ?? await app.web.artist(a.name))?.picture,
            fallback: AmbientSource(app.covers.keyOf(a.coverTrack), bytes: () => app.covers.forTrack(a.coverTrack)),
          ),
          tintFuture: trackTint(app, a.coverTrack),
          tintNow: _tintCache[app.covers.keyOf(a.coverTrack)],
          name: a.name,
          subtitle: '${countTracks(a.tracks.length)}, $albumsN ${plural(albumsN, 'альбом', 'альбома', 'альбомов')} на Диске',
          onPlay: () {
            if (app.player.shuffle) app.player.toggleShuffle();
            app.player.playTracks(ranked, 0);
          },
          onInfo: () => _showInfo(context, app, a, ranked),
          thirdButton: Row(mainAxisSize: MainAxisSize.min, children: [
            _roundButton(
              fav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              () => lib.toggleFavArtist(a.key),
              tooltip: fav ? 'Убрать из любимых исполнителей' : 'В любимые исполнители',
              color: fav ? C.accent : null,
            ),
            const SizedBox(width: 10),
            _roundButton(Icons.waves_rounded, () {
              app.wave.startFromArtist(a.name);
              NavScope.of(context).go(const Nav('wave'));
            }, tooltip: 'Моя волна по исполнителю'),
          ]),
          sections: [
            WebArtistSections(
              key: ValueKey('web:${a.key}'),
              artistId: webId,
              name: a.name,
              compact: compact,
              // «Скачанное» — сразу после «Топ-песен» из интернета: это играет целиком
              library: [
                SectionTitle('Скачанное', onTap: () => NavScope.of(context).go(Nav('artistTracks', a.key))),
                TrackGrid(tracks: ranked),
                if (own.isNotEmpty) ...[
                  const SizedBox(height: 36),
                  TileRow(
                    title: 'Скачанные альбомы',
                    tileWidth: compact ? 180 : 240,
                    height: compact ? 252 : 312,
                    tiles: [for (final al in own) _albumTile(context, al)],
                  ),
                ],
              ],
              guest: [
                if (guest.isNotEmpty) ...[
                  const SizedBox(height: 36),
                  TileRow(
                    title: 'Участвует в',
                    tileWidth: compact ? 180 : 240,
                    height: compact ? 252 : 312,
                    tiles: [for (final al in guest) _albumTile(context, al)],
                  ),
                ],
              ],
            ),
          ],
        );
      },
    );
  }

  void _showInfo(BuildContext context, AppServices app, Artist a, List<Track> tracks) {
    final lib = app.lib;
    final byWho = <String, int>{};
    var ms = 0;
    var known = 0;
    var plays = 0;
    for (final t in tracks) {
      byWho[t.by] = (byWho[t.by] ?? 0) + 1;
      if ((t.durationMs ?? 0) > 0) {
        ms += t.durationMs!;
        known++;
      }
      plays += app.social.playsOf(t.id);
    }
    final who = byWho.entries.toList()..sort((x, y) => y.value.compareTo(x.value));
    showGlassDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(a.name, style: display(18)),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            _infoRow('Треков на Диске', '${tracks.length}'),
            _infoRow('Альбомов', '${a.albums}'),
            if (known > 0) _infoRow('Общая длительность', _humanDuration(Duration(milliseconds: ms)) + (known < tracks.length ? ' (по $known трекам)' : '')),
            _infoRow('Прослушано за две недели', '$plays'),
            const SizedBox(height: 10),
            const Text('Загрузили', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            for (final e in who.take(8)) _infoRow(e.key.isEmpty ? 'Неизвестно' : lib.nameOf(e.key), '${e.value}'),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть'))],
      ),
    );
  }
}

Widget _infoRow(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Expanded(child: Text(label, style: const TextStyle(color: C.muted))),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
      ]),
    );

String _humanDuration(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes % 60;
  if (h > 0) return '$h ч $m мин';
  return '${d.inMinutes} мин';
}

// ---------- страница пользователя ----------

class UserProfilePage extends StatelessWidget {
  final String email;
  final bool compact;
  const UserProfilePage({super.key, required this.email, required this.compact});

  static String _when(Track t) => t.added.isNotEmpty ? t.added : t.modified;

  /// Любимые треки человека: чаще слушаемые им — выше
  static List<Track> likedBy(AppServices app, String email) {
    final lib = app.lib;
    final list = [for (final t in lib.allTracks) if (lib.data.likes[t.id]?.contains(email) ?? false) t];
    list.sort((x, y) {
      final p = app.social.playsOf(y.id, email: email).compareTo(app.social.playsOf(x.id, email: email));
      return p != 0 ? p : _when(y).compareTo(_when(x));
    });
    return list;
  }

  static List<Track> uploadedBy(AppServices app, String email) {
    final list = [for (final t in app.lib.allTracks) if (t.by.toLowerCase() == email.toLowerCase()) t];
    list.sort((x, y) => _when(y).compareTo(_when(x)));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([app.lib, app.social]),
      builder: (context, _) {
        final lib = app.lib;
        final name = lib.nameOf(email);
        final liked = likedBy(app, email);
        final uploads = uploadedBy(app, email);
        final lists = [for (final p in lib.visiblePlaylists) if (p.by == email) p];
        final m = app.social.members[email];
        String? subtitle;
        if (m != null && m.inJam) {
          subtitle = 'Сейчас ${jamStatusText(app, m)}';
        } else if (m != null && m.live && m.now != null) {
          subtitle = 'Сейчас слушает: ${m.now!.title} — ${m.now!.artist}';
        } else if (email == lib.me) {
          subtitle = 'Это ваша страница';
        }
        final favs = lib.favoritesOf(email);
        final nothing = liked.isEmpty && uploads.isEmpty && lists.isEmpty;
        return ProfileLayout(
          compact: compact,
          avatar: Avatar(email: email, name: name, size: 220),
          bannerFileId: lib.profileBanner(email),
          bannerBlur: lib.profileBannerBlur(email),
          // Фон — по баннеру человека, иначе по аватару, иначе его цветом
          ambient: AmbientSource(
            'user:$email:${lib.profileBanner(email)}:${lib.profileAvatar(email)}',
            bytes: () async {
              final id = lib.profileBanner(email) ?? lib.profileAvatar(email);
              if (id == null) return null;
              // Ждём ту же копию, что грузит сама страница (и сигнал о ней от сервиса обложек), до 30 секунд.
              // Раньше фон ждал отдельную маленькую копию 6 секунд и при первом заходе на страницу не дожидался
              final hit = await waitBannerBytes(app.covers, id);
              if (hit == null) AppLog.info('Фон профиля: картинка $id не загрузилась за 30 секунд');
              return hit;
            },
            color: friendColor(email),
          ),
          extras: email == lib.me ? null : ListenActions(email: email),
          thirdButton: email == lib.me
              ? _roundButton(Icons.edit_rounded, () => editProfileDialog(context), tooltip: 'Изменить профиль')
              : null,
          tintNow: _darken(friendColor(email)),
          name: name,
          subtitle: subtitle,
          onPlay: (liked.isEmpty && uploads.isEmpty)
              ? null
              : () {
                  if (app.player.shuffle) app.player.toggleShuffle();
                  app.player.playTracks(liked.isNotEmpty ? liked : uploads, 0);
                },
          onInfo: () => _showInfo(context, app, name, liked.length, uploads.length, lists.length),
          sections: [
            if (m != null && (m.timeTotals.isNotEmpty || m.totals.isNotEmpty || m.plays.isNotEmpty)) ...[
              ListenStats(email: email),
              const SizedBox(height: 36),
            ],
            if (nothing)
              const Padding(
                padding: EdgeInsets.only(top: 20),
                child: Text('Пока ничего: ни любимых треков, ни загрузок, ни плейлистов.',
                    textAlign: TextAlign.center, style: TextStyle(color: C.muted)),
              ),
            if (liked.isNotEmpty) ...[
              SectionTitle('Любимые треки', onTap: () => NavScope.of(context).go(Nav('userLikes', email))),
              TrackGrid(tracks: liked),
            ],
            if (uploads.isNotEmpty) ...[
              SizedBox(height: liked.isEmpty ? 0 : 36),
              SectionTitle('Загрузки: ${countTracks(uploads.length)}',
                  onTap: () => NavScope.of(context).go(Nav('userUploads', email))),
              TrackGrid(tracks: uploads),
            ],
            if (lists.isNotEmpty) ...[
              const SizedBox(height: 36),
              TileRow(
                title: 'Плейлисты',
                tileWidth: compact ? 180 : 220,
                height: compact ? 252 : 292,
                tiles: [
                  for (final p in lists)
                    _tile(
                      context,
                      cover: LayoutBuilder(builder: (context, box) => PlaylistCover(playlist: p, size: box.maxWidth, radius: 10)),
                      title: p.name,
                      subtitle: countTracks(p.items.length),
                      onTap: () => NavScope.of(context).go(Nav('playlist', p.id)),
                      onPlay: () {
                        final list = lib.playlistTracks(p.id);
                        if (list.isNotEmpty) app.player.playTracks(list, 0);
                      },
                    ),
                ],
              ),
            ],
            // Что человек отметил сердечком: плейлисты друзей, альбомы и исполнители
            if (favs.playlists.isNotEmpty || favs.albums.isNotEmpty || favs.artists.isNotEmpty) ...[
              const SizedBox(height: 36),
              TileRow(
                title: 'Любимое',
                tileWidth: compact ? 160 : 190,
                height: compact ? 232 : 262,
                tiles: [
                  for (final a in favs.albums)
                    _tile(
                      context,
                      cover: LayoutBuilder(builder: (context, box) => CoverImage(track: a.coverTrack, size: box.maxWidth, radius: 10)),
                      title: a.title,
                      subtitle: 'Альбом · ${a.artist}',
                      onTap: () => NavScope.of(context).go(Nav('album', a.key)),
                      onPlay: () => app.player.playTracks(a.tracks, 0, inOrder: true),
                    ),
                  for (final p in favs.playlists)
                    _tile(
                      context,
                      cover: LayoutBuilder(builder: (context, box) => PlaylistCover(playlist: p, size: box.maxWidth, radius: 10)),
                      title: p.name,
                      subtitle: 'Плейлист · ${lib.firstNameOf(p.by)}',
                      onTap: () => NavScope.of(context).go(Nav('playlist', p.id)),
                      onPlay: () {
                        final list = lib.playlistTracks(p.id);
                        if (list.isNotEmpty) app.player.playTracks(list, 0);
                      },
                    ),
                  for (final a in favs.artists)
                    _tile(
                      context,
                      cover: LayoutBuilder(
                        builder: (context, box) => ClipOval(
                          child: ArtistPhoto(
                            name: a.name,
                            size: box.maxWidth,
                            fallback: CoverImage(track: a.coverTrack, size: box.maxWidth, radius: 0),
                          ),
                        ),
                      ),
                      title: a.name,
                      subtitle: 'Исполнитель',
                      onTap: () => NavScope.of(context).go(Nav('artist', a.key)),
                      onPlay: () => app.player.playTracks(topTracksOf(app, a), 0),
                    ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }

  void _showInfo(BuildContext context, AppServices app, String name, int likes, int uploads, int lists) {
    var week = 0;
    final m = app.social.members[email];
    if (m != null) {
      final since = DateTime.now().subtract(const Duration(days: 6));
      final key = '${since.year.toString().padLeft(4, '0')}-${since.month.toString().padLeft(2, '0')}-${since.day.toString().padLeft(2, '0')}';
      m.plays.forEach((day, tracks) {
        if (day.compareTo(key) >= 0) week += tracks.values.fold(0, (a, b) => a + b);
      });
    }
    showGlassDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(name, style: display(18)),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _infoRow('Загружено треков', '$uploads'),
            _infoRow('Любимых треков', '$likes'),
            _infoRow('Плейлистов', '$lists'),
            _infoRow('Прослушано за неделю', '$week'),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть'))],
      ),
    );
  }
}

/// Полный список: любимое или загрузки человека
class UserTracksPage extends StatelessWidget {
  final String email;
  final bool uploads;
  final bool compact;
  const UserTracksPage({super.key, required this.email, required this.uploads, required this.compact});

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([app.lib, app.social]),
      builder: (context, _) {
        final tracks = uploads ? UserProfilePage.uploadedBy(app, email) : UserProfilePage.likedBy(app, email);
        final name = app.lib.nameOf(email);
        return TracksPage(
          title: uploads ? 'Загрузки: $name' : 'Любимое: $name',
          subtitle: countTracks(tracks.length),
          tracks: tracks,
          compact: compact,
          empty: const EmptyState(icon: Icons.music_off_rounded, title: 'Пока ничего', text: 'Здесь появятся треки.'),
        );
      },
    );
  }
}

/// «Статистика» в профиле: сколько наслушано всего, за неделю и месяц, график за 14 дней и любимый исполнитель.
/// Время считается по тому, сколько трек реально прослушан
class ListenStats extends StatelessWidget {
  final String email;
  const ListenStats({super.key, required this.email});

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    final s = app.social;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final total = s.listened(email);
    final week = s.listened(email, since: today.subtract(const Duration(days: 6)));
    final month = s.listened(email, since: today.subtract(const Duration(days: 29)));
    // На графике последние 14 дней
    final days = s.listenedByDay(email, days: 14);
    final top = s.topArtist(email);
    final peak = days.fold<int>(0, (a, d) => math.max(a, d.$2.inMinutes));
    Widget tile(String label, String value, {double? width}) => Container(
          width: width,
          height: width == null ? null : 72,
          constraints: width == null ? const BoxConstraints(minWidth: 130) : null,
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
          decoration: BoxDecoration(color: C.surface, border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
            Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: display(18, weight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12, height: 1.2)),
          ]),
        );

    Widget tiles({double? width}) => Wrap(spacing: 8, runSpacing: 8, children: [
          tile('наслушано всего', formatListened(total), width: width),
          tile('за неделю', formatListened(week), width: width),
          tile('за месяц', formatListened(month), width: width),
          if (top != null)
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => NavScope.of(context).go(Nav('artist', top.toLowerCase())),
              child: tile('любимый исполнитель месяца', top, width: width == null ? null : width * 2 + 0),
            ),
        ]);

    // По дням за 14 дней: высота столбика — сколько минут слушали
    Widget chart(double height) => SizedBox(
          height: height,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(
              child: LayoutBuilder(builder: (context, box) {
                final room = math.max(0.0, box.maxHeight - 3);
                return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  for (final (day, d) in days)
                    Expanded(
                      child: Tooltip(
                        message: '${day.day.toString().padLeft(2, '0')}.${day.month.toString().padLeft(2, '0')}: ${formatListened(d)}',
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Container(
                            height: peak == 0 ? 3 : (3 + room * d.inMinutes / peak),
                            decoration: BoxDecoration(
                              color: d.inMinutes == 0 ? C.line : C.accent.withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                      ),
                    ),
                ]);
              }),
            ),
            const SizedBox(height: 6),
            const Row(children: [
              Text('14 дней назад', style: TextStyle(color: C.faint, fontSize: 11)),
              Spacer(),
              Text('сегодня', style: TextStyle(color: C.faint, fontSize: 11)),
            ]),
          ]),
        );

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionTitle('Статистика'),
      LayoutBuilder(builder: (context, box) {
        // Широкое окно: четыре плашки в один ряд и график правее них на том же ряду.
        // Совсем узкое: плашки остаются рядом друг с другом, а график уходит под них
        // Плитка «Любимый исполнитель» вдвое шире остальных, график сжимается под оставшееся место
        const tileW = 132.0;
        final tilesW = tileW * (top == null ? 3 : 5) + 8 * (top == null ? 2 : 3);
        if (box.maxWidth >= tilesW + 16 + 160) {
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: tilesW, child: tiles(width: tileW)),
            const SizedBox(width: 16),
            Expanded(child: chart(72)),
          ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          tiles(),
          const SizedBox(height: 18),
          chart(96),
        ]);
      }),
    ]);
  }
}
