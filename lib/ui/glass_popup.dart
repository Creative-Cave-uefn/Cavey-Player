import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'fields/glass.dart';
import 'theme.dart';
import '../app.dart' show Services;
import '../core/render_performance.dart';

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
      builder: (ctx) => ValueListenableBuilder<DesktopRenderMode>(
        valueListenable: desktopRenderMode,
        child: builder(ctx),
        builder: (context, mode, child) => mode == DesktopRenderMode.economy
            ? child!
            : BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16, tileMode: TileMode.mirror),
                child: child!,
              ),
      ),
    );

// Track only our context menus, not dialogs or unrelated navigator routes.
final _openGlassMenus = <Route<dynamic>>[];

/// Called by shell navigation, including the title-bar buttons above the overlay.
/// Close nested menus from the top down without popping the underlying page.
void dismissGlassMenus() {
  for (final route in _openGlassMenus.reversed.toList()) {
    if (route.isCurrent) route.navigator?.pop();
  }
}

/// Стеклянное меню в заданной точке. Пункты — обычные PopupMenuItem / CheckedPopupMenuItem / PopupMenuDivider,
/// поэтому построители пунктов не меняются
Future<T?> showGlassMenu<T>({
  required BuildContext context,
  required RelativeRect position,
  required List<PopupMenuEntry<T>> items,
  bool side=false,
}) async {
  if (items.isEmpty) return null;
  final route = _GlassMenuRoute<T>(position: position, items: items, side: side,
      win: context.getInheritedWidgetOfExactType<Services>()?.app.settings.view['ctx.win']=='1');
  final navigator = Navigator.of(context);
  _openGlassMenus.add(route);
  try {
    return await navigator.push(route);
  } finally {
    _openGlassMenus.remove(route);
  }
}

class _GlassMenuRoute<T> extends PopupRoute<T> {
  final RelativeRect position;
  final List<PopupMenuEntry<T>> items;
  final bool win,side;
  _GlassMenuRoute({required this.position, required this.items,required this.win,required this.side});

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
    return CustomSingleChildLayout(
      delegate: _MenuLayout(position, size,side),
      child: FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
        child: ScaleTransition(
          alignment: Alignment.topLeft,
          scale: Tween(begin: 0.96, end: 1.0).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: 200, maxWidth: 340, maxHeight: size.height - 24),
            child: IntrinsicWidth(
              child: GlassPanel(
                radius: win?9:16,
                tint: win?const Color(0xed262629):C.glassLight,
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
            constraints: BoxConstraints(minHeight: win?31:34),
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
  final bool side;
  _MenuLayout(this.position, this.screen,[this.side=false]);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints.loose(constraints.biggest);

  @override
  Offset getPositionForChild(Size size, Size child) {
    const m = 8.0;
    final right=size.width-position.right;
    var x=side?right:position.left;
    if(x+child.width>size.width-m)x=(side?position.left:right)-child.width;
    final y=position.top;
    return Offset(x.clamp(m,(size.width-child.width-m).clamp(m,double.infinity)).toDouble(),
      y.clamp(m,(size.height-child.height-m).clamp(m,double.infinity)).toDouble());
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
  final ValueChanged<bool>? onMenuOpenChanged;
  const GlassMenuButton({super.key, this.tooltip, required this.icon, required this.itemBuilder, this.onSelected, this.onMenuOpenChanged});

  Future<void> _open(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox;
    final overlay = Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
    final rect = Rect.fromPoints(
      box.localToGlobal(box.size.bottomLeft(Offset.zero), ancestor: overlay),
      box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
    );
    T? v;
    onMenuOpenChanged?.call(true);
    try {
      v = await showGlassMenu<T>(
        context: context,
        position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
        items: itemBuilder(context),
      );
    } finally {
      onMenuOpenChanged?.call(false);
    }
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
