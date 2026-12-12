import 'package:flutter/material.dart';

/// The appearance page has exactly one mounted settings group at a time.
/// Keeping the old group out of the tree avoids overlapping/sliver-cached
/// copies and makes control identity stable during scroll and rebuilds.
enum AppearanceSection {
  background('Фон'),
  glass('Стекло'),
  motion('Движение и качество'),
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
    final scroll = Scrollable.maybeOf(context)?.position;
    if (scroll != null && scroll.hasContentDimensions) {
      scroll.jumpTo(scroll.minScrollExtent);
    }
    setState(() => _selected = section);
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final section in AppearanceSection.values)
                ChoiceChip(
                  key: ValueKey('appearance-tab:${section.name}'),
                  label: Text(section.label),
                  selected: section == _selected,
                  onSelected: (_) => _select(section),
                ),
            ],
          ),
          const SizedBox(height: 14),
          // Do not use IndexedStack or AnimatedSwitcher: inactive controls
          // must be unmounted, not cached in an offstage/transition layer.
          KeyedSubtree(
            key: ValueKey('appearance-content:${_selected.name}'),
            child: widget.builder(context, _selected),
          ),
        ],
      );
}
