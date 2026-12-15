import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'fields/glass.dart';
import '../core/perf.dart';
import 'theme.dart';

/// Матовое стекло для всего, что всплывает поверх страниц: окна, меню, уведомления.
/// Под панелью всё размывается, сама панель полупрозрачная — сквозь неё видны цвета фона,
/// но не текст страницы
class GlassPanel extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final double blur;
  final Color tint;
  final Color? border;
  final List<BoxShadow>? shadow;
  const GlassPanel({
    super.key,
    required this.child,
    this.radius = 18,
    this.padding,
    this.blur = 28,
    this.tint = C.glass,
    this.border,
    this.shadow,
  });

  @override
  Widget build(BuildContext context) {
    // Микротравлёное стекло поверх размытого содержимого: окна — Frosted, меню и подсказки — Dense Satin
    final base = blur >= 26 ? GlassMaterial.modal : GlassMaterial.menu;
    return EtchedGlass(
      material: base.overlayTint(tint),
      radius: radius,
      padding: padding,
      backdropBlur: blur,
      border: border ?? C.line,
      shadow: shadow ?? const [BoxShadow(color: Color(0x59000000), blurRadius: 30, offset: Offset(0, 12))],
      child: child,
    );
  }
}

/// Окно поверх приложения: всё позади мягко размывается, само окно — стеклянное (цвет и форма из темы)
Future<T?> showGlassDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) =>
    showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      barrierColor: const Color(0x33000000),
      builder: (ctx) => ListenableBuilder(
        listenable: RenderDiagnostics.disabled,
        child: Builder(builder: builder),
        builder: (context, child) => !RenderDiagnostics.enabled(RenderFeature.backdropBlur)
            ? child! : BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16, tileMode: TileMode.mirror),
                child: child,
              ),
      ),
    );

/// Стеклянное меню в заданной точке. Пункты — обычные PopupMenuItem / CheckedPopupMenuItem / PopupMenuDivider,
/// поэтому построители пунктов не меняются
Future<T?> showGlassMenu<T>({
  required BuildContext context,
  required RelativeRect position,
  required List<PopupMenuEntry<T>> items,
  double? menuWidth,
}) {
  if (items.isEmpty) return Future.value(null);
  return Navigator.of(context).push(_GlassMenuRoute<T>(position: position, items: items, menuWidth: menuWidth));
}

class _GlassMenuRoute<T> extends PopupRoute<T> {
  final RelativeRect position;
  final List<PopupMenuEntry<T>> items;
  final double? menuWidth;
  _GlassMenuRoute({required this.position, required this.items, this.menuWidth});

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  String? get barrierLabel => 'Закрыть меню';
  @override
  Duration get transitionDuration => const Duration(milliseconds: 140);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    final size = MediaQuery.sizeOf(context);
    final maxWidth = (size.width - 16).clamp(0.0, 340.0).toDouble();
    final width = (menuWidth ?? 200).clamp(0.0, maxWidth).toDouble();
    return CustomSingleChildLayout(
      delegate: _MenuLayout(position, size),
      child: FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
        child: ScaleTransition(
          alignment: Alignment.topLeft,
          scale: Tween(begin: 0.96, end: 1.0).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: width, maxWidth: maxWidth, maxHeight: (size.height - 24).clamp(0.0, double.infinity).toDouble()),
            child: IntrinsicWidth(
              child: GlassPanel(
                radius: 16,
                tint: C.glassLight,
                blur: 32,
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: SingleChildScrollView(
                  child: Material(
                    type: MaterialType.transparency,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [for (final e in items) _entry(context, e)],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _entry(BuildContext context, PopupMenuEntry<T> e) {
    if (e is PopupMenuItem<T>) {
      final checked = e is CheckedPopupMenuItem<T> ? e.checked : null;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: C.hoverOverlay,
          onTap: e.enabled ? () => Navigator.of(context).pop(e.value) : null,
          child: Container(
            constraints: const BoxConstraints(minHeight: 38),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            alignment: Alignment.centerLeft,
            child: DefaultTextStyle.merge(
              style: TextStyle(color: e.enabled ? C.text : C.faint, fontSize: 14),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              child: Row(children: [
                if (checked != null) ...[
                  SizedBox(width: 20, child: checked ? Icon(Icons.check_rounded, size: 18, color: C.accent) : null),
                  const SizedBox(width: 10),
                ],
                Flexible(child: e.child ?? const SizedBox.shrink()),
              ]),
            ),
          ),
        ),
      );
    }
    if (e is PopupMenuDivider) {
      return const Padding(padding: EdgeInsets.symmetric(vertical: 5), child: Divider(height: 1, color: C.divider));
    }
    return e;
  }
}

/// Ставит меню у точки/кнопки и не даёт ему вылезти за окно
class _MenuLayout extends SingleChildLayoutDelegate {
  final RelativeRect position;
  final Size screen;
  _MenuLayout(this.position, this.screen);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints.loose(constraints.biggest);

  @override
  Offset getPositionForChild(Size size, Size child) {
    const m = 8.0;
    var x = position.left;
    var y = position.top;
    if (x + child.width > size.width - m) x = size.width - position.right - child.width; // справа места нет — к правому краю якоря
    if (y + child.height > size.height - m) y = size.height - position.bottom - child.height; // снизу места нет — вверх
    return Offset(x.clamp(m, (size.width - child.width - m).clamp(m, double.infinity)).toDouble(), y.clamp(m, (size.height - child.height - m).clamp(m, double.infinity)).toDouble());
  }

  @override
  bool shouldRelayout(_MenuLayout old) => old.position != position;
}

/// Окошко над якорем: по его центру, нижний край на [gap] выше верха якоря; у краёв окна сдвигается внутрь
class _AboveLayout extends SingleChildLayoutDelegate {
  final RelativeRect position;
  final Size screen;
  final double gap;
  _AboveLayout(this.position, this.screen, this.gap);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints.loose(constraints.biggest);

  @override
  Offset getPositionForChild(Size size, Size child) {
    const m = 8.0;
    final anchorLeft = position.left;
    final anchorRight = size.width - position.right;
    final anchorTop = position.top;
    final x = (anchorLeft + anchorRight) / 2 - child.width / 2;
    final y = anchorTop - gap - child.height;
    return Offset(x.clamp(m, size.width - child.width - m).toDouble(), y.clamp(m, size.height - child.height - m).toDouble());
  }

  @override
  bool shouldRelayout(_AboveLayout old) => old.position != position || old.gap != gap;
}

/// Кнопка «…» со стеклянным меню — замена PopupMenuButton
class GlassMenuButton<T> extends StatelessWidget {
  final String? tooltip;
  final Widget icon;
  final List<PopupMenuEntry<T>> Function(BuildContext) itemBuilder;
  final void Function(T value)? onSelected;
  const GlassMenuButton({super.key, this.tooltip, required this.icon, required this.itemBuilder, this.onSelected});

  Future<void> _open(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox;
    final overlay = Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
    final rect = Rect.fromPoints(
      box.localToGlobal(box.size.bottomLeft(Offset.zero), ancestor: overlay),
      box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
    );
    final v = await showGlassMenu<T>(
      context: context,
      position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
      items: itemBuilder(context),
    );
    if (v != null && context.mounted) onSelected?.call(v);
  }

  @override
  Widget build(BuildContext context) => IconButton(tooltip: tooltip, icon: icon, onPressed: () => _open(context));
}

/// Стеклянное окошко у кнопки, которое не закрывается от нажатий внутри: только от нажатия снаружи или Esc.
/// Содержимое само перестраивается (builder вызывается один раз), поэтому меняться может и размер окошка
///
/// [above]: окошко открывается над якорем, по его центру, на [gap] выше (например, над плеером внизу окна)
Future<void> showGlassPopover({
  required BuildContext context,
  required WidgetBuilder builder,
  double width = 240,
  bool above = false,
  double gap = 0,
}) {
  final box = context.findRenderObject() as RenderBox;
  final overlay = Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
  final rect = Rect.fromPoints(
    box.localToGlobal(box.size.bottomLeft(Offset.zero), ancestor: overlay),
    box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
  );
  return Navigator.of(context).push(_GlassPopoverRoute(
    position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
    builder: builder,
    width: width,
    above: above,
    gap: gap,
  ));
}

class _GlassPopoverRoute extends PopupRoute<void> {
  final RelativeRect position;
  final WidgetBuilder builder;
  final double width;
  final bool above;
  final double gap;
  _GlassPopoverRoute({required this.position, required this.builder, required this.width, this.above = false, this.gap = 0});

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  String? get barrierLabel => 'Закрыть';
  @override
  Duration get transitionDuration => const Duration(milliseconds: 160);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    final size = MediaQuery.sizeOf(context);
    return CustomSingleChildLayout(
      delegate: above ? _AboveLayout(position, size, gap) : _MenuLayout(position, size),
      child: FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
        child: ScaleTransition(
          alignment: above ? Alignment.bottomCenter : Alignment.topLeft,
          scale: Tween(begin: 0.96, end: 1.0).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
          child: SizedBox(
            width: width,
            child: GlassPanel(
              radius: 16,
              tint: C.glassLight,
              blur: 32,
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Material(type: MaterialType.transparency, child: Builder(builder: builder)),
            ),
          ),
        ),
      ),
    );
  }
}

/// Выпадающий список в стиле приложения: кнопка со стрелкой и стеклянное меню; после выбора подсветка не остаётся
class GlassSelect<T> extends StatefulWidget {
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T>? onChanged;
  final double width;
  const GlassSelect({super.key, required this.value, required this.options, required this.onChanged, this.width = 200});

  @override
  State<GlassSelect<T>> createState() => _GlassSelectState<T>();
}

class _GlassSelectState<T> extends State<GlassSelect<T>> {
  bool _hover = false, _open = false;

  Future<void> _show() async {
    if (_open || widget.onChanged == null || widget.options.isEmpty) return;
    final box = context.findRenderObject() as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final topLeft = box.localToGlobal(Offset(0, box.size.height + 4), ancestor: overlay);
    setState(() => _open = true);
    final v = await showGlassMenu<T>(
      context: context,
      position: RelativeRect.fromLTRB(topLeft.dx, topLeft.dy, overlay.size.width - topLeft.dx - box.size.width, overlay.size.height - topLeft.dy + box.size.height + 8),
      menuWidth: box.size.width,
      items: [
        for (final (id, label) in widget.options)
          PopupMenuItem<T>(
            value: id,
            child: Row(children: [
              Expanded(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: id == widget.value ? FontWeight.w700 : FontWeight.w400))),
              if (id == widget.value) Icon(Icons.check_rounded, size: 18, color: C.accent),
            ]),
          ),
      ],
    );
    if (!mounted) return;
    setState(() {
      _open = false;
      _hover = false;
    });
    if (v != null) widget.onChanged?.call(v);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onChanged != null && widget.options.isNotEmpty;
    final label = widget.options.isEmpty ? '—' : widget.options.firstWhere((o) => o.$1 == widget.value, orElse: () => widget.options.first).$2;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(type: MaterialType.transparency, child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: enabled ? _show : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: widget.width,
          height: 42,
          padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
          decoration: BoxDecoration(
            color: enabled && (_hover || _open) ? C.hoverOverlay : C.raised,
            border: Border.all(color: C.line),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(children: [
            Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: enabled ? C.text : C.faint))),
            Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: C.muted),
          ]),
        ),
      )),
    );
  }
}
