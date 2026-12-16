import 'package:flutter/material.dart';

import 'smooth_scroll.dart';
import 'sidebar_ink.dart';
import 'theme.dart';

/// Only the active settings group is mounted. The navigation is deliberately
/// outside the scroll viewport so a stale offset cannot hide the entire page.
enum AppearanceSection {
  background('Фон', Icons.wallpaper_rounded),
  interface('Интерфейс', Icons.dashboard_outlined);

  const AppearanceSection(this.label, this.icon);
  final String label;
  final IconData icon;
}

class AppearanceSectionSwitcher extends StatefulWidget {
  const AppearanceSectionSwitcher({super.key, required this.builder});
  final Widget Function(BuildContext context, AppearanceSection section) builder;

  @override
  State<AppearanceSectionSwitcher> createState() => _AppearanceSectionSwitcherState();
}

class _AppearanceSectionSwitcherState extends State<AppearanceSectionSwitcher> {
  AppearanceSection _selected = AppearanceSection.background;

  void _select(AppearanceSection section) {
    if (section == _selected) return;
    setState(() => _selected = section);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    Widget item(AppearanceSection section) {
      final selected = section == _selected;
      return Semantics(
        selected: selected,
        child: SidebarAction(
          key: ValueKey('appearance-tab:${section.name}'),
          radius: 12,
          background: selected ? Color.alphaBlend(C.accent.withAlpha(40), C.hover) : Colors.transparent,
          onTap: () => _select(section),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SizedBox(height: 40, child: Row(children: [
              Icon(section.icon, size: 20, color: selected ? C.accent : C.muted),
              const SizedBox(width: 10),
              Expanded(child: Text(section.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: selected ? C.text : C.muted,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400))),
            ])),
          ),
        ),
      );
    }
    final items = [for (final section in AppearanceSection.values) item(section)];
    final body = _AppearanceBody(
      key: ValueKey('appearance-content:${_selected.name}'),
      child: widget.builder(context, _selected),
    );
    // Match the sidebar's row styling, with a compact horizontal fallback.
    if (constraints.maxWidth >= 740) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 154, child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (final item in items) Padding(
            padding: const EdgeInsets.only(bottom: 4), child: item,
          )],
        )),
        const SizedBox(width: 16),
        Expanded(child: body),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: items[0]), const SizedBox(width: 8), Expanded(child: items[1]),
      ]),
      const SizedBox(height: 14),
      Expanded(child: body),
    ]);
  });
}

class _AppearanceBody extends StatefulWidget {
  const _AppearanceBody({super.key, required this.child});
  final Widget child;

  @override
  State<_AppearanceBody> createState() => _AppearanceBodyState();
}

class _AppearanceBodyState extends State<_AppearanceBody> {
  // A new group gets a fresh offset; PageStorage must not restore a position
  // from a longer section or the old appearance page.
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void dispose() {
    for (final position in _scroll.positions.toList()) {
      SmoothScroll.stopFor(position);
    }
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
        controller: _scroll,
        child: SingleChildScrollView(
          controller: _scroll,
          primary: false,
          physics: const ClampingScrollPhysics(),
          clipBehavior: Clip.hardEdge,
          padding: const EdgeInsets.only(bottom: 28),
          child: widget.child,
        ),
      );
}
