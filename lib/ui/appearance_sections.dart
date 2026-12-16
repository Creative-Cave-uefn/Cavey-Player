import 'package:flutter/material.dart';

import 'smooth_scroll.dart';

/// Only the active settings group is mounted. The navigation is deliberately
/// outside the scroll viewport so a stale offset cannot hide the entire page.
enum AppearanceSection {
  background('Фон'),
  interface('Интерфейс');

  const AppearanceSection(this.label);
  final String label;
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
    final chips = [
      for (final section in AppearanceSection.values)
        ChoiceChip(
          key: ValueKey('appearance-tab:${section.name}'),
          label: Text(section.label),
          selected: section == _selected,
          onSelected: (_) => _select(section),
        ),
    ];
    final body = _AppearanceBody(
      key: ValueKey('appearance-content:${_selected.name}'),
      child: widget.builder(context, _selected),
    );
    // Keep the existing chips; give wider windows a left-hand navigation.
    if (constraints.maxWidth >= 740) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 154, child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [for (final chip in chips) Padding(
            padding: const EdgeInsets.only(bottom: 8), child: chip,
          )],
        )),
        const SizedBox(width: 16),
        Expanded(child: body),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, children: chips),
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
