// Набор деталей экранов v2: из них собираются Новинки, Моя страница, плейлист, Скачано и следующие экраны.
// Правила: крупный заголовок слева, группы на тёмных карточках, жёлтый акцент только на действии,
// движение — только transform и opacity, без живого размытия.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/library.dart';
import '../core/models.dart';
import '../mobile_main.dart';
import '../ui/theme.dart';
import 'mobile_home.dart';

// ───────────────────────────── страница ─────────────────────────────

/// Страница v2: кнопка «назад», крупный заголовок, который при прокрутке уходит в маленький по центру,
/// действия справа и мини-плеер снизу. [slivers] — содержимое
class KitPage extends StatefulWidget {
  const KitPage({
    super.key,
    required this.services,
    required this.title,
    required this.slivers,
    this.actions = const [],
    this.onRefresh,
    this.subtitle,
    this.showMiniPlayer = true,
    this.backgroundColor = Colors.transparent,
  });
  final MobileServices services;
  final String title;
  final String? subtitle;
  final List<Widget> slivers;
  final List<Widget> actions;
  final Future<void> Function()? onRefresh;
  final bool showMiniPlayer;
  final Color backgroundColor;

  @override
  State<KitPage> createState() => _KitPageState();
}

class _KitPageState extends State<KitPage> {
  // Насколько крупный заголовок ушёл под верх (0 — виден, 1 — ушёл): маленький заголовок проявляется
  final ValueNotifier<double> _gone = ValueNotifier(0);

  @override
  void dispose() {
    _gone.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
      final v = (n.metrics.pixels / 44).clamp(0.0, 1.0);
      if ((v - _gone.value).abs() > 0.01 || v == 0 || v == 1) _gone.value = v;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final s = widget.services;
    Widget scroll = CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
      cacheExtent: kCoverLookahead,
      slivers: [
        SliverToBoxAdapter(child: SizedBox(height: top + 56)),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: display(32, weight: FontWeight.w700)),
              if (widget.subtitle != null && widget.subtitle!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(widget.subtitle!, style: const TextStyle(color: C.muted, fontSize: 14)),
                ),
            ]),
          ),
        ),
        ...widget.slivers,
        SliverToBoxAdapter(child: SizedBox(height: widget.showMiniPlayer ? 140 : MediaQuery.paddingOf(context).bottom + 24)),
      ],
    );
    if (widget.onRefresh != null) scroll = CaveyRefresh(onRefresh: widget.onRefresh!, child: scroll);
    return Scaffold(
      backgroundColor: widget.backgroundColor,
      body: Stack(children: [
        NotificationListener<ScrollNotification>(onNotification: _onScroll, child: scroll),
        // Верхняя полоса: подложка и маленький заголовок проявляются, когда крупный ушёл
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: top + 56,
          child: ValueListenableBuilder<double>(
            valueListenable: _gone,
            builder: (_, g, child) => Stack(children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: Opacity(
                    opacity: g,
                    child: const DecoratedBox(
                      decoration: BoxDecoration(
                        color: Color(0xF20D0D13),
                        border: Border(bottom: BorderSide(color: Color(0x14FFFFFF))),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 72,
                right: 72,
                top: top,
                bottom: 0,
                child: IgnorePointer(
                  child: Opacity(
                    opacity: g,
                    child: Center(child: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: display(17))),
                  ),
                ),
              ),
              child!,
            ]),
            child: Padding(
              padding: EdgeInsets.fromLTRB(12, top + 5, 12, 5),
              child: Row(children: [
                if (Navigator.of(context).canPop())
                  KitRoundButton(icon: Icons.chevron_left_rounded, tooltip: 'Назад', size: 30, onTap: () => Navigator.of(context).maybePop()),
                const Spacer(),
                ...widget.actions,
              ]),
            ),
          ),
        ),
      ]),
      bottomNavigationBar: !widget.showMiniPlayer ? null : AnimatedBuilder(
        animation: s.player,
        builder: (_, __) => s.player.current == null
            ? const SizedBox.shrink()
            : SafeArea(top: false, child: MiniPlayer(services: s, onOpen: () => showPlayer(context, s))),
      ),
    );
  }
}

/// Круглая стеклянная кнопка (назад, ещё, настройки)
class KitRoundButton extends StatelessWidget {
  const KitRoundButton({super.key, required this.icon, required this.onTap, this.tooltip, this.size = 24, this.color = Colors.white});
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip ?? '',
        child: KitPress(
          onTap: onTap,
          child: Container(
            width: 48,
            height: 48,
            decoration: const BoxDecoration(color: Color(0xCC24242E), shape: BoxShape.circle),
            child: Icon(icon, size: size, color: color),
          ),
        ),
      );
}

/// Нажатие как в iOS: чуть сжимается сразу при касании, отпускается пружинкой
class KitPress extends StatefulWidget {
  const KitPress({super.key, required this.child, required this.onTap, this.onLongPress, this.scale = 0.96});
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;

  @override
  State<KitPress> createState() => _KitPressState();
}

class _KitPressState extends State<KitPress> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 100), reverseDuration: const Duration(milliseconds: 260));
  // CurvedAnimation подписывается на статус контроллера. Создаём её один раз,
  // а не при каждом build, иначе при обновлении строк накапливаются подписки.
  late final CurvedAnimation _curve = CurvedAnimation(parent: _c, curve: Curves.easeOut, reverseCurve: Curves.easeOutBack);
  late Animation<double> _scale = Tween<double>(begin: 1, end: widget.scale).animate(_curve);
  bool _reduce = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduce) {
      _c.stop();
      if (_c.value != 0) _c.value = 0;
    }
  }

  @override
  void didUpdateWidget(KitPress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scale != widget.scale) {
      _scale = Tween<double>(begin: 1, end: widget.scale).animate(_curve);
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final off = widget.onTap == null && widget.onLongPress == null;
    final animate = !off && !_reduce;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: animate ? (_) => _c.forward() : null,
      onTapUp: animate ? (_) => _c.reverse() : null,
      onTapCancel: animate ? () => _c.reverse() : null,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: ScaleTransition(
        scale: _scale,
        child: Opacity(opacity: off ? 0.45 : 1, child: widget.child),
      ),
    );
  }
}

// ───────────────────────────── кнопки ─────────────────────────────

/// Кнопка-пилюля: серая подложка, жёлтые значок и текст (как «Слушать» и «Перемешать» в Apple Music).
/// [filled] — жёлтая подложка и тёмный текст, для главного действия экрана
class KitPillButton extends StatelessWidget {
  const KitPillButton({super.key, required this.label, required this.onTap, this.icon, this.filled = false, this.height = 48});
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool filled;
  final double height;

  @override
  Widget build(BuildContext context) {
    final fg = onTap == null ? C.faint : (filled ? C.accentInk : C.accent);
    return KitPress(
      onTap: onTap == null
          ? null
          : () {
              HapticFeedback.selectionClick();
              onTap!();
            },
      scale: 0.97,
      child: Container(
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(color: filled && onTap != null ? C.accent : const Color(0x3D767680), borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 21, color: fg), const SizedBox(width: 7)],
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: fg))),
        ]),
      ),
    );
  }
}

// ───────────────────────────── переключатель сегментов ─────────────────────────────

/// Сегменты с ползунком, который переезжает к выбранному (как UISegmentedControl)
class KitSegmented<T> extends StatelessWidget {
  const KitSegmented({super.key, required this.values, required this.labels, required this.value, required this.onChanged});
  final List<T> values;
  final List<String> labels;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final i = math.max(0, values.indexOf(value));
    return Container(
      height: 48,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: const Color(0x3D767680), borderRadius: BorderRadius.circular(10)),
      child: LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth / values.length;
        return Stack(children: [
          AnimatedPositioned(
            duration: const Duration(milliseconds: 320),
            curve: const Cubic(0.32, 0.72, 0, 1),
            left: w * i,
            top: 0,
            bottom: 0,
            width: w,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF5A5A66),
                borderRadius: BorderRadius.circular(8),
                boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 6, offset: Offset(0, 2))],
              ),
            ),
          ),
          Row(children: [
            for (var k = 0; k < values.length; k++)
              Expanded(
                child: Semantics(button: true, selected: k == i, child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (k == i) return;
                    HapticFeedback.selectionClick();
                    onChanged(values[k]);
                  },
                  child: Center(
                    child: AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 200),
                      style: TextStyle(fontSize: 13.5, fontWeight: k == i ? FontWeight.w700 : FontWeight.w500, color: k == i ? C.text : C.muted),
                      child: Text(labels[k], maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                )),
              ),
          ]),
        ]);
      }),
    );
  }
}

// ───────────────────────────── разделы и группы ─────────────────────────────

/// Заголовок раздела: слева название, справа необязательное действие («Все»)
class KitSection extends StatelessWidget {
  const KitSection(this.title, {super.key, this.action, this.onAction, this.padding = const EdgeInsets.fromLTRB(20, 22, 12, 8)});
  final String title;
  final String? action;
  final VoidCallback? onAction;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
        padding: padding,
        child: Row(children: [
          Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: display(21, weight: FontWeight.w700))),
          if (action != null)
            TextButton(onPressed: onAction, child: Text(action!, style: TextStyle(color: C.accent, fontSize: 15, fontWeight: FontWeight.w500))),
        ]),
      );
}

/// Группа строк на карточке с тонкими разделителями между ними (как сгруппированный список iOS)
class KitGroup extends StatelessWidget {
  const KitGroup({super.key, required this.children, this.margin = const EdgeInsets.symmetric(horizontal: 16), this.footer, this.glass = false});
  final List<Widget> children;
  final EdgeInsets margin;

  /// Пояснение под группой мелким серым
  final String? footer;
  final bool glass;

  @override
  Widget build(BuildContext context) => Padding(
        padding: margin,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _panel(Column(children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) Padding(padding: const EdgeInsets.only(left: 58), child: Divider(height: 1, thickness: 0.6, color: glass ? C.divider : const Color(0x1FFFFFFF))),
              children[i],
            ],
          ])),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 7, 16, 0),
              child: Text(footer!, style: const TextStyle(color: C.faint, fontSize: 12.5, height: 1.35)),
            ),
        ]),
      );

  Widget _panel(Widget child) {
    if (glass) {
      return Glass(
        radius: 16,
        color: C.surface,
        child: Material(type: MaterialType.transparency, child: child),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: ColoredBox(color: const Color(0xE61C1C24), child: child),
    );
  }
}

/// Цветной квадратик со значком в начале строки
class KitIconTile extends StatelessWidget {
  const KitIconTile(this.icon, {super.key, this.color, this.ink, this.size = 30});
  final IconData icon;

  /// Цвет квадрата; по умолчанию — акцент
  final Color? color;
  final Color? ink;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: color ?? C.accent, borderRadius: BorderRadius.circular(size * 0.24)),
        child: Icon(icon, size: size * 0.62, color: ink ?? (color == null ? C.accentInk : Colors.white)),
      );
}

/// Строка группы: значок, название, пояснение, справа значение, переключатель или стрелка
class KitRow extends StatelessWidget {
  const KitRow({super.key, required this.title, this.leading, this.subtitle, this.value, this.trailing, this.onTap, this.danger = false, this.chevron});
  final String title;
  final Widget? leading;
  final String? subtitle;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool danger;

  /// Стрелка справа; по умолчанию есть, если строка нажимается и справа больше ничего нет
  final bool? chevron;

  @override
  Widget build(BuildContext context) {
    final arrow = chevron ?? (onTap != null && trailing == null);
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 50),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 9, 12, 9),
          child: Row(children: [
            if (leading != null) ...[leading!, const SizedBox(width: 14)] else const SizedBox(width: 2),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(title, style: TextStyle(fontSize: 16, color: danger ? C.danger : C.text, fontWeight: danger ? FontWeight.w600 : FontWeight.w400)),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Padding(padding: const EdgeInsets.only(top: 2), child: Text(subtitle!, style: const TextStyle(fontSize: 13, color: C.muted, height: 1.3))),
              ]),
            ),
            if (value != null) Padding(padding: const EdgeInsets.only(left: 8), child: Text(value!, style: const TextStyle(fontSize: 15, color: C.muted))),
            if (trailing != null) Padding(padding: const EdgeInsets.only(left: 8), child: trailing!),
            if (arrow) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.chevron_right_rounded, color: C.faint, size: 22)),
          ]),
        ),
      ),
    );
  }
}

/// Строка с переключателем
class KitToggleRow extends StatelessWidget {
  const KitToggleRow({super.key, required this.title, required this.value, required this.onChanged, this.subtitle, this.leading});
  final String title;
  final String? subtitle;
  final Widget? leading;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => KitRow(
        title: title,
        subtitle: subtitle,
        leading: leading,
        onTap: () => onChanged(!value),
        chevron: false,
        trailing: Switch(
          value: value,
          activeColor: C.accentInk,
          activeTrackColor: C.accent,
          inactiveThumbColor: Colors.white,
          inactiveTrackColor: const Color(0x3D767680),
          trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
          onChanged: (v) {
            HapticFeedback.selectionClick();
            onChanged(v);
          },
        ),
      );
}

// ───────────────────────────── цифры ─────────────────────────────

/// Плитка с крупной цифрой и подписью
class KitStat extends StatelessWidget {
  const KitStat({super.key, required this.value, required this.label, this.accent = false});
  final String value;
  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(color: const Color(0xE61C1C24), borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: display(22, weight: FontWeight.w700, color: accent ? C.accent : C.text)),
          const SizedBox(height: 2),
          Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5, height: 1.25)),
        ]),
      );
}

/// Столбики по дням с подписями снизу; [highlight] — какой выделить (обычно сегодня)
class KitBars extends StatelessWidget {
  const KitBars({super.key, required this.values, required this.labels, this.highlight, this.height = 110, this.onTap});
  final List<double> values;
  final List<String> labels;
  final int? highlight;
  final double height;
  final void Function(int index)? onTap;

  @override
  Widget build(BuildContext context) {
    final peak = values.fold<double>(0, math.max);
    return SizedBox(
      height: height,
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < values.length; i++)
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap == null ? null : () => onTap!(i),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: values.length > 10 ? 1.5 : 5),
                child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: FractionallySizedBox(
                        heightFactor: peak <= 0 ? 0.03 : math.max(0.03, values[i] / peak),
                        child: Container(
                          decoration: BoxDecoration(
                            color: values[i] <= 0 ? const Color(0x24FFFFFF) : (i == highlight ? C.accent : C.accent.withValues(alpha: 0.45)),
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (i < labels.length && labels[i].isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(labels[i], style: TextStyle(fontSize: 11.5, color: i == highlight ? C.text : C.faint, fontWeight: i == highlight ? FontWeight.w700 : FontWeight.w400)),
                  ],
                ]),
              ),
            ),
          ),
      ]),
    );
  }
}

// ───────────────────────────── состояния ─────────────────────────────

/// Пустой экран: значок, что здесь будет и как это получить
class KitEmpty extends StatelessWidget {
  const KitEmpty({super.key, required this.icon, required this.title, this.text, this.action, this.onAction});
  final IconData icon;
  final String title;
  final String? text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(36, 40, 36, 40),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 46, color: C.faint),
          const SizedBox(height: 14),
          Text(title, textAlign: TextAlign.center, style: display(19, weight: FontWeight.w700)),
          if (text != null) ...[
            const SizedBox(height: 6),
            Text(text!, textAlign: TextAlign.center, style: const TextStyle(color: C.muted, height: 1.4)),
          ],
          if (action != null) ...[
            const SizedBox(height: 18),
            KitPillButton(label: action!, onTap: onAction, filled: true, height: 44),
          ],
        ]),
      );
}

/// Загрузка с ходом: полоска и подпись (что именно сейчас происходит)
class KitProgress extends StatelessWidget {
  const KitProgress({super.key, required this.text, this.value});
  final String text;
  final double? value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(minHeight: 3, color: C.accent, backgroundColor: const Color(0x1FFFFFFF), value: value),
          ),
          const SizedBox(height: 7),
          Text(text, style: const TextStyle(color: C.muted, fontSize: 12.5)),
        ]),
      );
}

// ───────────────────────────── обложки ─────────────────────────────

/// Обложка плейлиста: своя картинка, иначе мозаика 2×2 из разных альбомов, иначе обложка первого трека.
/// Одна и та же на плитке и на странице — поэтому при раскрытии плитки ничего не подменяется
class PlaylistArt extends StatelessWidget {
  const PlaylistArt({super.key, required this.services, required this.playlist, required this.size, this.radius = 8, this.tracks});
  final MobileServices services;
  final Playlist playlist;
  final double size;
  final double radius;

  /// Треки плейлиста, если уже есть под рукой
  final List<Track>? tracks;

  /// Четыре трека с разными обложками или пусто, если столько не набирается
  static List<Track> mosaicOf(LibraryController lib, List<Track> tracks) {
    final out = <Track>[];
    final seen = <String>{};
    for (final t in tracks) {
      if (!t.hasCover && lib.customCoverOf(t) == null) continue;
      final key = t.album.isNotEmpty ? '${t.album.toLowerCase()}|${t.albumArtist.toLowerCase()}' : t.id;
      if (!seen.add(key)) continue;
      out.add(t);
      if (out.length == 4) return out;
    }
    return const [];
  }

  @override
  Widget build(BuildContext context) {
    final lib = services.library;
    final list = tracks ?? lib.playlistTracks(playlist.id);
    final art = playlistArt(lib, playlist, list);
    Widget child;
    if (art.file != null || list.isEmpty) {
      child = art.track == null && art.file == null
          ? Container(
              width: size,
              height: size,
              color: const Color(0xFF2A2A34),
              child: Icon(Icons.queue_music_rounded, size: size * 0.4, color: C.faint),
            )
          : TrackCover(services: services, track: art.track ?? list.first, file: art.file, size: size, radius: 0, animate: true);
    } else {
      final four = mosaicOf(lib, list);
      if (four.isEmpty) {
        child = TrackCover(services: services, track: art.track ?? list.first, size: size, radius: 0, animate: true);
      } else {
        final half = size / 2;
        child = SizedBox(
          width: size,
          height: size,
          child: Column(children: [
            Row(children: [
              TrackCover(services: services, track: four[0], size: half, radius: 0),
              TrackCover(services: services, track: four[1], size: half, radius: 0),
            ]),
            Row(children: [
              TrackCover(services: services, track: four[2], size: half, radius: 0),
              TrackCover(services: services, track: four[3], size: half, radius: 0),
            ]),
          ]),
        );
      }
    }
    return ClipRRect(borderRadius: BorderRadius.circular(radius), child: SizedBox(width: size, height: size, child: child));
  }
}

// ───────────────────────────── даты ─────────────────────────────

const kWeekdays = ['Понедельник', 'Вторник', 'Среда', 'Четверг', 'Пятница', 'Суббота', 'Воскресенье'];
const kWeekdaysShort = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
const kMonthsGenitive = ['января', 'февраля', 'марта', 'апреля', 'мая', 'июня', 'июля', 'августа', 'сентября', 'октября', 'ноября', 'декабря'];

/// «Сегодня», «Вчера», «Пятница, 4 декабря», для другого года — с годом
String dayTitle(DateTime day, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final d = DateTime(day.year, day.month, day.day);
  final diff = today.difference(d).inDays;
  if (diff == 0) return 'Сегодня';
  if (diff == 1) return 'Вчера';
  if (diff == -1) return 'Завтра';
  final base = '${kWeekdays[d.weekday - 1]}, ${d.day} ${kMonthsGenitive[d.month - 1]}';
  return d.year == today.year ? base : '$base ${d.year}';
}
