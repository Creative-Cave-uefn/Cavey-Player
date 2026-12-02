import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../app.dart';
import '../core/window_style.dart';
import 'ambient.dart' show StripTint;
import 'shell.dart';
import 'theme.dart';

/// Своя «шапка» окна вместо системной: прозрачная полоса поверх стеклянного фона.
/// За неё окно перетаскивается, двойной клик разворачивает, справа — свернуть, развернуть, закрыть
class WindowBar extends StatefulWidget {
  const WindowBar({super.key});

  static const height = 34.0;

  /// Своя шапка только на Windows: там системную мы прячем
  static bool get enabled => Platform.isWindows;

  @override
  State<WindowBar> createState() => _WindowBarState();
}

class _WindowBarState extends State<WindowBar> with WindowListener {
  bool _max = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.isMaximized().then((v) {
      if (mounted) setState(() => _max = v);
    }).catchError((Object _) {});
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMaximize() {
    setState(() => _max = true);
    tintCaption();
  }

  @override
  void onWindowUnmaximize() {
    setState(() => _max = false);
    tintCaption();
  }

  // Системная рамка после смены фокуса снова может стать светлой — красим заново
  @override
  void onWindowFocus() => tintCaption();

  @override
  void onWindowBlur() => tintCaption();

  Future<void> _toggleMax() async {
    if (await windowManager.isMaximized()) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }

  @override
  Widget build(BuildContext context) {
    // RepaintBoundary: полоса перерисовывается отдельным слоем и не тянет за собой остальное окно
    return RepaintBoundary(
        child: SizedBox(
      height: WindowBar.height,
      child: Stack(children: [
        // На странице человека с баннером: полоса подкрашена цветами верхней кромки баннера и продолжает его вверх
        const Positioned.fill(child: _BannerStrip()),
        // Сплошной цвет поверх (полноэкранный Cavey Wrapped): шапка сливается с его фоном
        Positioned.fill(
          child: IgnorePointer(
            child: ValueListenableBuilder<Color?>(
              valueListenable: windowBarSolid,
              builder: (context, c, _) => AnimatedContainer(
                duration: const Duration(milliseconds: 350),
                color: c ?? const Color(0x00000000),
              ),
            ),
          ),
        ),
        Row(children: [
        // Слева: настройки, «Назад» и «Вперёд» — на одном уровне с кнопками окна
        const _NavButtons(),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) => windowManager.startDragging(),
            onDoubleTap: _toggleMax,
            child: const SizedBox.expand(),
          ),
        ),
        _CaptionButton(icon: Icons.remove_rounded, tooltip: 'Свернуть', onTap: () => windowManager.minimize()),
        _CaptionButton(
          icon: _max ? Icons.filter_none_rounded : Icons.crop_square_rounded,
          iconSize: _max ? 13 : 15,
          tooltip: _max ? 'Восстановить' : 'Развернуть',
          onTap: _toggleMax,
        ),
        _CaptionButton(icon: Icons.close_rounded, tooltip: 'Закрыть', danger: true, onTap: () => windowManager.close()),
        ]),
      ]),
    ));
  }
}

/// Подкраска верхней полосы окна по баннеру профиля ([StripTint]): крайние верхние цвета баннера ложатся ровно над ним,
/// левее и правее продолжаются, слегка размыты — полоса выглядит продолжением баннера вверх. Без баннера ничего не рисует
class _BannerStrip extends StatelessWidget {
  const _BannerStrip();

  @override
  Widget build(BuildContext context) {
    // ClipRect: размытие рисует и за краями своего прямоугольника; без обрезки оно выходило за нижнюю границу полосы
    // и ложилось поверх страницы (особенно заметно на ярких баннерах)
    return ClipRect(
      child: IgnorePointer(
      child: ValueListenableBuilder<List<Color>?>(
        valueListenable: StripTint.colors,
        builder: (context, colors, _) {
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 500),
            child: colors == null || colors.isEmpty
                ? const SizedBox.shrink(key: ValueKey('none'))
                : ValueListenableBuilder<(double, double)?>(
                    key: ValueKey(colors),
                    valueListenable: StripTint.span,
                    builder: (context, span, _) => ShaderMask(
                      blendMode: BlendMode.dstIn,
                      shaderCallback: (r) => const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        // у верхнего края чуть слабее, к баннеру — полный цвет
                        colors: [Color(0x99FFFFFF), Colors.white],
                      ).createShader(r),
                      child: ImageFiltered(
                        imageFilter: ui.ImageFilter.blur(sigmaX: 10, sigmaY: 2, tileMode: TileMode.clamp),
                        // Угасание при прокрутке рисует сам painter (repaint: fade): виджет Opacity над размытием
                        // обновлял только свой слой, и полоса не успевала за прокруткой, пока по ней не проведёшь мышью
                        child: CustomPaint(painter: _StripPainter(colors, span, StripTint.base.value, StripTint.fade), size: Size.infinite),
                      ),
                    ),
                  ),
          );
        },
      ),
      ),
    );
  }
}

class _StripPainter extends CustomPainter {
  final List<Color> colors;
  final (double, double)? span;
  final Color? base;

  /// 0…1: насколько баннер ещё виден; при каждом изменении полоса перерисовывается сама
  final ValueListenable<double> fade;
  _StripPainter(this.colors, this.span, this.base, this.fade) : super(repaint: fade);

  static double _smooth(double t) {
    final x = t.clamp(0.0, 1.0);
    return x * x * (3 - 2 * x);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    if (w <= 0) return;
    // Полоса начинается у левого края окна, поэтому координаты окна совпадают с её собственными
    final left = (span?.$1 ?? 0).clamp(0.0, w).toDouble();
    final right = (span?.$2 ?? w).clamp(left, w).toDouble();
    final list = colors.length == 1 ? [colors.first, colors.first] : colors;
    // Общий тон: там, где баннера нет (над боковой панелью, по краям), полоса одного цвета с фоном окна,
    // а края баннера (он по бокам растворяется в фон) переходят в этот же тон, а не тянут свои крайние пиксели
    var bg = base;
    if (bg == null) {
      var r = 0, g = 0, b = 0;
      for (final c in list) {
        r += (c.r * 255).round();
        g += (c.g * 255).round();
        b += (c.b * 255).round();
      }
      bg = Color.fromARGB(255, r ~/ list.length, g ~/ list.length, b ~/ list.length);
    }
    final n = list.length;
    final cols = <Color>[bg];
    final xs = <double>[0];
    for (var i = 0; i < n; i++) {
      final p = i / (n - 1);
      final a = _smooth(p / 0.12) * _smooth((1 - p) / 0.12);
      cols.add(Color.lerp(bg, list[i], a)!);
      xs.add(left + p * (right - left));
    }
    cols.add(bg);
    xs.add(w);
    final k = fade.value.clamp(0.0, 1.0);
    final paint = Paint()
      ..shader = ui.Gradient.linear(Offset.zero, Offset(w, 0), [for (final c in cols) c.withValues(alpha: k)],
          [for (final x in xs) (x / w).clamp(0.0, 1.0)], TileMode.clamp);
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(_StripPainter old) => !identical(old.colors, colors) || old.span != span || old.base != base || !identical(old.fade, fade);
}

class _CaptionButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool danger;
  final double iconSize;
  const _CaptionButton({required this.icon, required this.tooltip, required this.onTap, this.danger = false, this.iconSize = 16});

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final bg = !_hover ? Colors.transparent : (widget.danger ? const Color(0xFFC42B1C) : C.hoverOverlay);
    // Без всплывающей подсказки: через ~0,7 с она заставляла окно перерисоваться, и вся полоса на миг заливалась серым.
    // Названия кнопок известны всем, а для чтения с экрана подпись остаётся
    return Semantics(
      button: true,
      label: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            width: 46,
            height: WindowBar.height,
            color: bg,
            child: Icon(widget.icon, size: widget.iconSize, color: _hover && widget.danger ? Colors.white : C.muted),
          ),
        ),
      ),
    );
  }
}

/// Сплошной цвет шапки окна (Cavey Wrapped закрывает собой всё окно); null — обычная прозрачная шапка
final ValueNotifier<Color?> windowBarSolid = ValueNotifier(null);

/// Когда нажимали на шестерёнку: пять нажатий подряд (не дольше 3 секунд) открывают секретные настройки
final List<DateTime> _gearTaps = [];

bool _gearTapped() {
  final now = DateTime.now();
  _gearTaps
    ..add(now)
    ..removeWhere((t) => now.difference(t) > const Duration(seconds: 3));
  if (_gearTaps.length < 5) return false;
  _gearTaps.clear();
  return true;
}

/// Шестерёнка «Настройки» и стрелки истории. Видны, когда открыт основной экран
class _NavButtons extends StatelessWidget {
  const _NavButtons();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<NavController?>(
      valueListenable: shellNav,
      builder: (context, nav, _) {
        if (nav == null) return const SizedBox(width: 8);
        final app = Services.of(context);
        return AnimatedBuilder(
          animation: Listenable.merge([nav, app.accounts, app.lib]),
          builder: (context, _) {
            final inSettings = nav.value.kind == 'accounts' || nav.value.kind == 'sources' || nav.value.kind == 'secret';
            final needSignIn = app.accounts.accounts.any((a) => a.needsSignIn);
            return Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                _BarIcon(
                  icon: Icons.settings_outlined,
                  tooltip: needSignIn ? 'Настройки: нужно снова войти в аккаунт' : 'Настройки',
                  active: inSettings,
                  onTap: () => nav.go(_gearTapped() ? const Nav('secret') : const Nav('accounts')),
                  badge: needSignIn
                      ? const Icon(Icons.error_rounded, size: 11, color: C.danger)
                      : null,
                ),
                const SizedBox(width: 2),
                _BarIcon(
                  icon: Icons.chevron_left_rounded,
                  tooltip: 'Назад (Alt+←)',
                  size: 22,
                  onTap: nav.canBack ? nav.back : null,
                ),
                _BarIcon(
                  icon: Icons.chevron_right_rounded,
                  tooltip: 'Вперёд (Alt+→)',
                  size: 22,
                  onTap: nav.canForward ? nav.forward : null,
                ),
              ]),
            );
          },
        );
      },
    );
  }
}

class _BarIcon extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;
  final double size;
  final Widget? badge;
  const _BarIcon({required this.icon, required this.tooltip, required this.onTap, this.active = false, this.size = 17, this.badge});

  @override
  State<_BarIcon> createState() => _BarIconState();
}

class _BarIconState extends State<_BarIcon> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.onTap != null;
    final color = !on ? C.line : (widget.active ? C.accent : (_hover ? C.text : C.muted));
    // Без Tooltip: шапка стоит выше навигатора приложения, у неё нет своего Overlay, и через 0,6 с наведения подсказка
    // падала с ошибкой, а в сборке без отладки на её месте появлялась серая плашка. Для чтения с экрана подпись остаётся
    return Semantics(
      button: true,
      label: widget.tooltip,
      child: MouseRegion(
        cursor: on ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 34,
            height: WindowBar.height - 6,
            decoration: BoxDecoration(
              color: _hover && on ? C.hoverOverlay : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Stack(alignment: Alignment.center, children: [
              Icon(widget.icon, size: widget.size, color: color),
              if (widget.badge != null) Positioned(right: 5, top: 4, child: widget.badge!),
            ]),
          ),
        ),
      ),
    );
  }
}
