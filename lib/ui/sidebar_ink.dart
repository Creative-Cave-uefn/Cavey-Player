import 'package:flutter/gestures.dart' show GestureTapUpCallback;
import 'package:flutter/material.dart';

import 'theme.dart';

/// Ink features must be painted by a Material ABOVE the custom glass surface.
/// The Scaffold's Material is underneath the surface and cannot show hover.
class SidebarInkLayer extends StatelessWidget {
  const SidebarInkLayer({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: child,
  );
}

/// A local material keeps the highlight above even the selected background.
/// Each row is independent, so hover needs neither a sidebar rebuild nor
/// an animation of the glass shader.
class SidebarAction extends StatelessWidget {
  const SidebarAction({
    super.key,
    required this.child,
    required this.onTap,
    this.onSecondaryTapUp,
    this.radius = 8,
    this.background = Colors.transparent,
    this.statesController,
  });

  final Widget child;
  final VoidCallback onTap;
  final GestureTapUpCallback? onSecondaryTapUp;
  final double radius;
  final Color background;
  final WidgetStatesController? statesController;

  @override
  Widget build(BuildContext context) {
    final corners = BorderRadius.circular(radius);
    return Material(
      color: background,
      borderRadius: corners,
      child: InkWell(
        borderRadius: corners,
        statesController: statesController,
        hoverColor: C.hover,
        highlightColor: C.pressOverlay,
        focusColor: C.hover,
        onTap: onTap,
        onSecondaryTapUp: onSecondaryTapUp,
        child: child,
      ),
    );
  }
}
