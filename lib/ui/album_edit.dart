import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../app.dart';
import '../core/deezer_art.dart';
import '../core/library.dart';
import '../core/log.dart';
import '../core/models.dart';
import 'cover_picker.dart';
import 'glass_popup.dart';
import 'suggest_field.dart';
import 'theme.dart';
import 'web_pages.dart' show netCover;
import 'widgets.dart';

/// Большая обложка в шапке альбома или плейлиста: клик — посмотреть на весь экран,
/// при наведении в правом нижнем углу кнопка с карандашом — правка
class HeaderCover extends StatefulWidget {
  final Track? track;
  final String? fileId;

  /// Обложка из интернета (альбом, которого нет в библиотеке)
  final String? url;
  final String? label;
  final double size;
  final VoidCallback? onEdit;
  final String editTooltip;

  /// Четыре обложки для сетки 2×2 (плейлист без своей картинки)
  final List<Track> grid;
  const HeaderCover({
    super.key,
    required this.track,
    required this.size,
    this.fileId,
    this.url,
    this.label,
    this.onEdit,
    this.editTooltip = 'Изменить',
    this.grid = const [],
  });

  @override
  State<HeaderCover> createState() => _HeaderCoverState();
}

class _HeaderCoverState extends State<HeaderCover> {
  bool _hover = false;

  /// Пока обложка «улетела» на весь экран, на месте её нет: в шапке она появится, когда вернётся
  bool _flying = false;

  Future<void> _view() async {
    final box = context.findRenderObject() as RenderBox?;
    final from = box != null && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
    setState(() => _flying = true);
    try {
      await showCoverViewer(context, track: widget.track, fileId: widget.fileId, url: widget.url, from: from, fromRadius: 12);
    } finally {
      if (mounted) setState(() => _flying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canView = widget.track != null || widget.fileId != null || (widget.url ?? '').isNotEmpty;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: canView ? SystemMouseCursors.click : MouseCursor.defer,
      child: SizedBox.square(
        dimension: widget.size,
        child: Stack(children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: canView ? _view : null,
              child: Opacity(
                opacity: _flying ? 0 : 1,
                child: (widget.url ?? '').isNotEmpty
                    ? netCover(widget.url!, widget.size, radius: 12)
                    : widget.grid.length == 4 && widget.fileId == null
                    ? CoverGrid(tracks: widget.grid, size: widget.size, radius: 12)
                    : CoverImage(track: widget.track, fileId: widget.fileId, label: widget.label, size: widget.size, radius: 12),
              ),
            ),
          ),
          if (widget.onEdit != null)
            Positioned(
              right: 8,
              bottom: 8,
              child: AnimatedOpacity(
                opacity: _hover ? 1 : 0,
                duration: const Duration(milliseconds: 140),
                child: IgnorePointer(
                  ignoring: !_hover,
                  child: Tooltip(
                    message: widget.editTooltip,
                    child: Material(
                      color: Colors.black.withValues(alpha: 0.55),
                      shape: const CircleBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: widget.onEdit,
                        child: const Padding(
                          padding: EdgeInsets.all(8),
                          child: Icon(Icons.edit_rounded, size: 18, color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Обложка на весь экран: колесо или ползунок под ней — масштаб, зажатая левая кнопка — двигать.
/// Пока картинка не приближена, она слегка наклоняется в сторону курсора. Закрывается по Esc или клику по пустому месту
Future<void> showCoverViewer(BuildContext context, {Track? track, String? fileId, String? url, Rect? from, double fromRadius = 0}) {
  final covers = Services.of(context).covers;
  final Future<Uint8List?> bytes = (url != null && url.isNotEmpty
          ? http.get(Uri.parse(url)).then((r) => r.statusCode == 200 && r.bodyBytes.isNotEmpty ? r.bodyBytes : null)
          : fileId != null
              ? covers.forFile(fileId)
              : (track != null ? covers.forTrack(track) : Future<Uint8List?>.value(null)))
      // Если картинка так и не пришла, окно не должно висеть с крутилкой вечно
      .timeout(const Duration(seconds: 25), onTimeout: () => null)
      .catchError((Object _) => null);
  // Окно лежит под шапкой окна, а прямоугольник обложки измерен на экране: переводим в координаты окна просмотра
  final navBox = Navigator.of(context, rootNavigator: true).context.findRenderObject();
  if (from != null && navBox is RenderBox && navBox.hasSize) from = from.shift(-navBox.localToGlobal(Offset.zero));
  final gone = Completer<void>();
  final shown = showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Закрыть',
    barrierColor: Colors.black.withValues(alpha: 0.86),
    // Обложка вылетает из шапки в центр и так же возвращается; фон темнеет вместе с ней
    transitionDuration: const Duration(milliseconds: 340),
    pageBuilder: (ctx, anim, __) =>
        _CoverViewer(bytes: bytes, fallback: _fallbackCover(context, track, fileId, url), anim: anim, from: from, fromRadius: fromRadius, onGone: () {
      if (!gone.isCompleted) gone.complete();
    }),
    transitionBuilder: (ctx, a, _, child) => child,
  );
  // Future окна завершается в момент нажатия на «закрыть», а не когда обложка долетела: ждём конца полёта,
  // иначе обложка в шапке появляется раньше времени
  return shown.then((_) => gone.future.timeout(const Duration(seconds: 1), onTimeout: () {}));
}

/// Пока крупная картинка грузится (или не загрузилась), показываем ту, что уже есть на экране
Widget? _fallbackCover(BuildContext context, Track? track, String? fileId, [String? url]) {
  if ((url ?? '').isNotEmpty) return netCover(url!, 480, radius: 0);
  if (track == null && fileId == null) return null;
  return CoverImage(track: track, fileId: fileId, size: 480, radius: 0);
}

class _CoverViewer extends StatefulWidget {
  final Future<Uint8List?> bytes;
  final Widget? fallback;

  /// Ход открытия 0…1 (при закрытии идёт обратно), откуда вылетает обложка (на экране) и её скругление там
  final Animation<double> anim;
  final Rect? from;
  final double fromRadius;

  /// Окно полностью убрано с экрана (закрывающий полёт закончился)
  final VoidCallback? onGone;
  const _CoverViewer({required this.bytes, this.fallback, required this.anim, this.from, this.fromRadius = 0, this.onGone});

  @override
  State<_CoverViewer> createState() => _CoverViewerState();
}

class _CoverViewerState extends State<_CoverViewer> with SingleTickerProviderStateMixin {
  static const _maxScale = 12.0;

  /// Наибольший наклон, градусы: «лёгкая» панорама, а не переворот картинки
  static const _maxTiltDeg = 3.5;

  double _scale = 1;
  double _zoomTarget = 1;
  Offset _zoomAnchor = Offset.zero;
  Offset _pan = Offset.zero;

  /// Куда смотрит курсор: от -1 до 1 по каждой оси относительно центра окна — и как далеко наклон дошёл сейчас
  Offset _tiltTarget = Offset.zero;
  Offset _tilt = Offset.zero;
  late final Ticker _ticker = createTicker(_onTick);

  DateTime _lastTap = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    widget.anim.addStatusListener(_onAnimStatus);
  }

  void _onAnimStatus(AnimationStatus st) {
    if (st == AnimationStatus.dismissed) widget.onGone?.call();
  }

  @override
  void dispose() {
    widget.anim.removeStatusListener(_onAnimStatus);
    widget.onGone?.call();
    _ticker.dispose();
    super.dispose();
  }

  void _onTick(Duration _) {
    // Приближенная картинка не наклоняется: наклон плавно возвращается в ноль
    final target = _scale > 1.001 || _zoomTarget > 1.001 ? Offset.zero : _tiltTarget;
    final next = _tilt + (target - _tilt) * 0.16;
    final tiltDone = (next - target).distance < 0.002;
    // Масштаб подтягивается к цели плавно, в логарифме: одинаково и вблизи, и издалека; точка под курсором стоит на месте
    final k = math.log(_zoomTarget / _scale);
    final zoomDone = k.abs() < 0.003;
    final ns = zoomDone ? _zoomTarget : _scale * math.exp(k * 0.2);
    setState(() {
      _tilt = tiltDone ? target : next;
      if (ns != _scale) {
        _pan = ns <= 1.0001 ? Offset.zero : _zoomAnchor - (_zoomAnchor - _pan) * (ns / _scale);
        _scale = ns;
      }
    });
    if (tiltDone && zoomDone) _ticker.stop();
  }

  void _aim(Offset t) {
    _tiltTarget = t;
    if (!_ticker.isActive) _ticker.start();
  }

  /// Колесо: масштаб относительно точки под курсором, чтобы она оставалась на месте
  void _zoom(Offset fromCenter, double factor) {
    final s = (_zoomTarget * factor).clamp(1.0, _maxScale).toDouble();
    if (s == _zoomTarget) return;
    _zoomTarget = s;
    _zoomAnchor = fromCenter;
    if (!_ticker.isActive) _ticker.start();
  }

  void _reset() {
    _zoomTarget = 1;
    _zoomAnchor = Offset.zero;
    if (!_ticker.isActive) _ticker.start();
  }

  Curve get _curve => Curves.easeInOutCubic;

  /// Вылет из шапки в центр и обратно: обложка плавно растёт от размера и места в шапке до полного.
  /// Без известного места (нет исходного прямоугольника) — просто плавное появление
  Widget _fly(Offset center, double side, Widget Function(double u) build) {
    final from = widget.from;
    return AnimatedBuilder(
      animation: widget.anim,
      builder: (context, _) {
        final t = _curve.transform(widget.anim.value.clamp(0.0, 1.0));
        // Наклон и приближение при открытии и закрытии сходят на нет, чтобы обложка садилась точно на своё место
        final c = build(t);
        if (from == null || from.width <= 0) {
          return Opacity(opacity: t, child: Transform.scale(scale: 0.94 + 0.06 * t, child: c));
        }
        final k = from.width / side;
        return Transform.translate(
          offset: (from.center - center) * (1 - t),
          child: Transform.scale(scale: k + (1 - k) * t, child: c),
        );
      },
    );
  }

  /// Скругление у обложки в шапке плавно уходит, пока она растёт на весь экран
  Widget _clipped(double side, Widget picture) {
    final from = widget.from;
    final box = SizedBox.square(dimension: side, child: picture);
    if (from == null || from.width <= 0 || widget.fromRadius <= 0) return box;
    final k = from.width / side;
    return AnimatedBuilder(
      animation: widget.anim,
      child: box,
      builder: (context, c) {
        final t = _curve.transform(widget.anim.value.clamp(0.0, 1.0));
        return ClipRRect(borderRadius: BorderRadius.circular(widget.fromRadius / k * (1 - t)), child: c);
      },
    );
  }

  Widget _controls() {
    // Ползунок логарифмический: каждый шаг даёт одинаковое «во сколько раз» ближе
    final t = math.log(_zoomTarget) / math.log(_maxScale);
    return FadeTransition(
      opacity: CurvedAnimation(parent: widget.anim, curve: const Interval(0.5, 1)),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.search_rounded, size: 20, color: Colors.white70),
        SizedBox(
          width: 260,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(trackHeight: 3, overlayShape: const RoundSliderOverlayShape(overlayRadius: 14)),
            child: Slider(
              value: t.clamp(0.0, 1.0).toDouble(),
              onChanged: (v) => _zoom(Offset.zero, math.pow(_maxScale, v).toDouble() / _zoomTarget),
            ),
          ),
        ),
      ]),
      const Text('Щелкните по пустому месту на экране для выхода', style: TextStyle(color: Colors.white38, fontSize: 13)),
    ]));
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).maybePop()},
      child: Focus(
        autofocus: true,
        child: Material(
          type: MaterialType.transparency,
          // Приближенная или наклонённая обложка рисуется за границами окна просмотра (Overlay такое не обрезает):
          // без обрезки она заезжала бы на верхнюю панель окна, которая лежит выше
          child: ClipRect(
            child: Stack(children: [
            Positioned.fill(
              child: FutureBuilder<Uint8List?>(
                future: widget.bytes,
                builder: (context, snap) {
                  final b = snap.data;
                  return LayoutBuilder(builder: (context, box) {
                    final side = (box.biggest.shortestSide - 190).clamp(120.0, 4000.0).toDouble();
                    final center = box.biggest.center(Offset.zero);
                    final Widget picture;
                    if (b != null) {
                      picture = Image.memory(b, fit: BoxFit.contain, filterQuality: FilterQuality.high, gaplessPlayback: true);
                    } else if (snap.connectionState != ConnectionState.done && widget.fallback != null) {
                      // Пока грузится крупная — видна обычная, без колеса загрузки: оригинал подменит её сам, как придёт
                      picture = widget.fallback!;
                    } else if (snap.connectionState != ConnectionState.done) {
                      picture = const Center(child: SizedBox.square(dimension: 28, child: CircularProgressIndicator(strokeWidth: 2.5)));
                    } else {
                      picture = widget.fallback ??
                          const Center(child: Text('Картинку не получилось загрузить', style: TextStyle(color: Colors.white70)));
                    }
                    final ax = _tilt.dx * _maxTiltDeg * math.pi / 180;
                    final ay = _tilt.dy * _maxTiltDeg * math.pi / 180;
                    return Listener(
                      onPointerSignal: (e) {
                        if (e is PointerScrollEvent && e.scrollDelta.dy != 0) {
                          _zoom(e.localPosition - center, e.scrollDelta.dy < 0 ? 1.18 : 1 / 1.18);
                        }
                      },
                      child: MouseRegion(
                        cursor: _scale > 1 ? SystemMouseCursors.grab : SystemMouseCursors.basic,
                        onHover: (e) {
                          final half = box.biggest / 2;
                          final d = e.localPosition - center;
                          _aim(Offset((d.dx / half.width).clamp(-1.0, 1.0).toDouble(), (d.dy / half.height).clamp(-1.0, 1.0).toDouble()));
                        },
                        onExit: (_) => _aim(Offset.zero),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          // Клик мимо картинки закрывает просмотр сразу: без onDoubleTap, который заставлял ждать
                          // его срок (около трети секунды) перед тем, как одиночный клик сработает
                          onTapUp: (d) {
                            final r = Rect.fromCenter(center: center + _pan, width: side * _scale, height: side * _scale);
                            if (!r.contains(d.localPosition)) {
                              Navigator.of(context).maybePop();
                              return;
                            }
                            final now = DateTime.now();
                            if (now.difference(_lastTap) < const Duration(milliseconds: 320)) {
                              _lastTap = DateTime.fromMillisecondsSinceEpoch(0);
                              _reset();
                            } else {
                              _lastTap = now;
                            }
                          },
                          onPanUpdate: (d) {
                            if (_scale > 1) setState(() => _pan += d.delta);
                          },
                          child: SizedBox.expand(
                            child: Center(
                              child: _fly(
                                center,
                                side,
                                (u) => Transform(
                                  alignment: Alignment.center,
                                  transform: Matrix4.identity()
                                    ..setEntry(3, 2, 0.0011)
                                    // Обложка прогибается под курсором: край, к которому он подведён, уходит вглубь
                                    ..rotateX(ay * u)
                                    ..rotateY(-ax * u)
                                    ..translate(_pan.dx * u, _pan.dy * u)
                                    ..scale(1 + (_scale - 1) * u),
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.black.withValues(alpha: 0.35 * u),
                                          blurRadius: 40,
                                          offset: Offset(_tilt.dx * 14, 14 + _tilt.dy * 10),
                                        ),
                                      ],
                                    ),
                                    child: _clipped(side, picture),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  });
                },
              ),
            ),
            Positioned(left: 0, right: 0, bottom: 16, child: Center(child: _controls())),
          ]),
          ),
        ),
      ),
    );
  }
}

/// «Скачать обложку из Deezer» и «Заполнить из Deezer» в окне альбома. Пока не нажато «Сохранить», ничего не меняется
class _AlbumDeezerActions extends StatefulWidget {
  final Album album;
  final TextEditingController title, artist, year;
  final CoverChoice choice;

  /// Кнопка «Из Deezer» стоит рядом с обложкой, а поиск ведёт это окно
  final DeezerCoverHook hook;
  const _AlbumDeezerActions(
      {required this.album, required this.title, required this.artist, required this.year, required this.choice, required this.hook});

  @override
  State<_AlbumDeezerActions> createState() => _AlbumDeezerActionsState();
}

class _AlbumDeezerActionsState extends State<_AlbumDeezerActions> {
  bool _coverBusy = false, _fillBusy = false;
  String _coverStatus = '', _fillStatus = '';

  @override
  void initState() {
    super.initState();
    widget.hook.run = _cover;
  }

  @override
  void dispose() {
    if (widget.hook.run == _cover) widget.hook.run = null;
    super.dispose();
  }

  /// Исполнитель для поиска: из поля, иначе исполнитель альбома, иначе самый частый из треков
  String get _who {
    final typed = widget.artist.text.trim();
    if (typed.isNotEmpty) return typed;
    final a = widget.album;
    if (a.artist != 'Разные исполнители') return a.artist;
    return a.artists.firstOrNull ?? '';
  }

  Future<void> _cover() async {
    if (_coverBusy) return;
    final query = (_who, widget.title.text.trim());
    if (query.$1.isEmpty || query.$2.isEmpty) {
      setState(() => _coverStatus = 'Нужны название альбома и исполнитель.');
      return;
    }
    widget.hook.busy.value = true;
    setState(() {
      _coverBusy = true;
      _coverStatus = 'Ищу обложку в Deezer…';
    });
    try {
      final art = await DeezerArt.find(artist: query.$1, title: '', album: query.$2).timeout(const Duration(seconds: 14));
      if (!mounted) return;
      if (query != (_who, widget.title.text.trim())) {
        setState(() => _coverStatus = '');
        return;
      }
      if (art == null) {
        setState(() => _coverStatus = 'Обложка в Deezer не найдена.');
        return;
      }
      widget.choice.pick(PickedCover(art.bytes, 'jpg'));
      setState(() => _coverStatus = 'Обложка Deezer подставлена.');
    } on TimeoutException {
      if (mounted) setState(() => _coverStatus = 'Deezer не ответил. Попробуйте ещё раз.');
    } catch (e, st) {
      AppLog.error('Deezer: обложка альбома', e, st);
      if (mounted) setState(() => _coverStatus = 'Не удалось загрузить обложку.');
    } finally {
      widget.hook.busy.value = false;
      if (mounted) setState(() => _coverBusy = false);
    }
  }

  Future<void> _fill() async {
    if (_fillBusy) return;
    final title = widget.title.text.trim();
    if (title.isEmpty) {
      setState(() => _fillStatus = 'Сначала впишите название альбома.');
      return;
    }
    setState(() {
      _fillBusy = true;
      _fillStatus = 'Ищу альбом в Deezer…';
    });
    try {
      final app = Services.of(context);
      final names = [if (_who.isNotEmpty) _who, ...widget.album.artists.where((n) => n != _who)];
      final found = await app.web.findAlbum(title, names, haveTitles: [for (final t in widget.album.tracks) t.title]).timeout(const Duration(seconds: 12));
      if (!mounted) return;
      if (found == null) {
        setState(() => _fillStatus = 'Такой альбом в Deezer не найден.');
        return;
      }
      widget.title.text = found.title;
      if (found.artist.isNotEmpty) widget.artist.text = found.artist;
      if (found.year.isNotEmpty) widget.year.text = found.year;
      setState(() => _fillStatus = 'Название, исполнитель и год заполнены.');
    } on TimeoutException {
      if (mounted) setState(() => _fillStatus = 'Deezer не ответил. Попробуйте ещё раз.');
    } catch (e, st) {
      AppLog.error('Deezer: данные альбома', e, st);
      if (mounted) setState(() => _fillStatus = 'Не удалось получить данные альбома.');
    } finally {
      if (mounted) setState(() => _fillBusy = false);
    }
  }

  Widget _spin() => const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2));

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          OutlinedButton.icon(
            onPressed: _fillBusy ? null : _fill,
            icon: _fillBusy ? _spin() : const Icon(Icons.auto_fix_high_rounded, size: 18),
            label: const Text('Заполнить из Deezer'),
          ),
          if (_coverStatus.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(_coverStatus, style: const TextStyle(color: C.muted, fontSize: 12)),
          ],
          if (_fillStatus.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(_fillStatus, style: const TextStyle(color: C.muted, fontSize: 12)),
          ],
        ]),
      );
}

/// Окно «Альбом»: название, обложка, год, исполнитель альбома. Применяется ко всем трекам альбома
Future<void> editAlbumDialog(BuildContext context, Album a) async {
  final lib = Services.of(context).lib;
  String common(String Function(Track) f) {
    final first = f(a.tracks.first);
    return a.tracks.every((t) => f(t) == first) ? first : '';
  }

  final initTitle = a.title;
  final initYear = a.year;
  final initArtist = common((t) => t.albumArtist).isNotEmpty
      ? common((t) => t.albumArtist)
      : (a.artist == 'Разные исполнители' ? '' : a.artist);
  final title = TextEditingController(text: initTitle);
  final year = TextEditingController(text: initYear);
  final artist = TextEditingController(text: initArtist);
  final choice = CoverChoice();
  final hook = DeezerCoverHook();
  final ok = await showGlassDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Альбом', style: display(18)),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            CoverEditorView(
              choice: choice,
              current: CoverImage(track: a.coverTrack, size: 120, radius: 0),
              canReset: lib.albumCover(a.key) != null,
              deezer: hook,
            ),
            const SizedBox(height: 18),
            const Text('Название', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            TextField(controller: title, autofocus: true),
            const SizedBox(height: 14),
            const Text('Исполнитель альбома', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            SuggestField(
              controller: artist,
              multi: true,
              source: () => libraryArtistSuggestions(lib),
              decoration: const InputDecoration(hintText: 'Например, ATLUS Sound Team'),
            ),
            const SizedBox(height: 14),
            const Text('Год', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            SizedBox(
              width: 120,
              child: TextField(
                controller: year,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
              ),
            ),
            _AlbumDeezerActions(album: a, title: title, artist: artist, year: year, choice: choice, hook: hook),
            const SizedBox(height: 14),
            Text(
              'Обложка изменится у всех ${countTracks(a.tracks.length)} в альбоме. Исполнители отдельных треков не меняются.',
              style: const TextStyle(color: C.faint, fontSize: 12, height: 1.4),
            ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed:()=>pickLibraryTracks(context,release:a.key),child:const Text('Добавить новые треки')),
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена', style: TextStyle(color: C.muted))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сохранить')),
      ],
    ),
  );
  if (ok != true) return;
  final t = title.text.trim();
  if (t.isEmpty) {
    lib.messages.add('Название альбома не может быть пустым');
    return;
  }
  final y = year.text.trim();
  final ar = artist.text.trim();
  lib.editAlbum(
    a,
    title: t != initTitle ? t : null,
    year: y != initYear ? y : null,
    albumArtist: ar != initArtist ? ar : null,
  );
  if (!context.mounted || !choice.changed) return;
  // Новая обложка видна сразу, на Диск грузится в фоне
  final firstId = a.tracks.first.id;
  choice.save(
    context,
    label: 'Обложка альбома «$t»',
    shown: [for (final id in {...lib.albumCoverMetaIds(a), 'album:${lib.data.tracks[firstId]?.albumKey ?? a.key}'}) (id, 'cv')],
    apply: (id, token) {
      final key = lib.data.tracks[firstId]?.albumKey ?? a.key;
      lib.setAlbumCover(key, id, token: token);
    },
  );
}

/// Окно «Плейлист»: название и обложка
Future<void> editPlaylistDialog(BuildContext context, Playlist p, {Track? coverTrack}) async {
  final lib = Services.of(context).lib;
  final own = lib.playlistCover(p.id);
  final name = TextEditingController(text: p.name);
  final description = TextEditingController(text: lib.playlistDescription(p.id) ?? '');
  final choice = CoverChoice();
  final ok = await showGlassDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Плейлист', style: display(18)),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            CoverEditorView(
              choice: choice,
              current: CoverImage(track: coverTrack, fileId: own, label: p.name, size: 120, radius: 0),
              canReset: own != null,
              layout: CoverEditorLayout.column,
              resetText: 'Внутри будут обложки первых 4 треков',
            ),
            const SizedBox(height: 18),
            const Text('Название', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            TextField(controller: name, autofocus: true),
            const SizedBox(height: 16),
            const Text('Описание', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            TextField(
              controller: description,
              minLines: 3,
              maxLines: 5,
              maxLength: 150,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(hintText: 'Необязательно'),
            ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed:()=>pickLibraryTracks(context,playlist:p),child:const Text('Добавить новые треки')),
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена', style: TextStyle(color: C.muted))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сохранить')),
      ],
    ),
  );
  final n = name.text.trim();
  final desc = description.text.trim();
  if (ok != true || !context.mounted) return;
  lib.setPlaylistDescription(p.id, desc);
  if (n.isNotEmpty && n != p.name) lib.renamePlaylist(p.id, n);
  if (!context.mounted || !choice.changed) return;
  choice.save(
    context,
    label: 'Обложка плейлиста «${n.isEmpty ? p.name : n}»',
    shown: [('pl:${p.id}', 'cv')],
    apply: (id, token) => lib.setPlaylistCover(p.id, id, token: token),
  );
}

Future<void> pickLibraryTracks(BuildContext context,{String? release,Playlist? playlist})async{
  final lib=Services.of(context).lib;
  final existing=(playlist?.items??lib.album(release!)?.tracks.map((t)=>t.id)??const <String>[]).toSet();
  final chosen=<String>{};
  var q='';
  var searchId=0;
  final ok=await showGlassDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(_,update){
    final tracks=lib.allTracks.where((t)=>q.isEmpty||'${t.title} ${t.artist} ${t.displayAlbum}'.toLowerCase().contains(q)).toList();
    return AlertDialog(title:const Text('Добавить новые треки'),content:SizedBox(width:520,height:460,child:Column(children:[
      SearchBar(key:ValueKey(searchId),hintText:'Название, исполнитель или альбом',trailing:[if(q.isNotEmpty)IconButton(icon:const Icon(Icons.close_rounded),onPressed:(){update((){searchId++;q='';});})],onChanged:(v)=>update(()=>q=v.trim().toLowerCase())),
      Expanded(child:ListView.builder(key:ValueKey(q),itemCount:tracks.length,itemBuilder:(_,i){
        final t=tracks[i]; final added=existing.contains(t.id);
        final seconds=(t.durationMs??0)~/1000;
        return ListTile(enabled:!added,leading:CoverImage(track:t,size:38,radius:5),
          title:Text(t.title,maxLines:1,overflow:TextOverflow.ellipsis),subtitle:Text(t.artist,maxLines:1,overflow:TextOverflow.ellipsis),
          trailing:Row(mainAxisSize:MainAxisSize.min,children:[if(seconds>0)Text('${seconds~/60}:${(seconds%60).toString().padLeft(2,'0')}'),
            SizedBox(width:32,child:added||chosen.contains(t.id)?Icon(Icons.check_rounded,color:added?C.muted:C.accent):null)]),
          onTap:()=>update((){if(!chosen.add(t.id))chosen.remove(t.id);}));
      }))
    ])),actions:[Text('Добавлено: ${chosen.length} ${chosen.length%100>=11&&chosen.length%100<=14?"треков":chosen.length%10==1?"трек":chosen.length%10>=2&&chosen.length%10<=4?"трека":"треков"}'),TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Отмена')),
      FilledButton(onPressed:chosen.isEmpty?null:()=>Navigator.pop(ctx,true),child:const Text('Готово'))]);
  }));
  
  if(ok!=true)return;
  if(playlist!=null){lib.addToPlaylist(playlist.id,chosen.toList());}else{lib.assignRelease(release!,chosen);}
}
