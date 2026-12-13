import 'package:flutter/material.dart';

/// Desktop detail headers move a few logical pixels, with zero initial and
/// terminal velocity. Never animate a whole scroll viewport.
const desktopRevealCurve = Curves.easeInOutCubic;
const desktopRevealDuration = Duration(milliseconds: 240);
const desktopRevealDistance = 8.0;
const desktopReleaseCurve = Curves.easeOutBack;

/// Keeps exactly the current page and, while looking at a collection, at most
/// one library page. Identity is stable across both slots. No outgoing snapshots.
class DesktopPageHost extends StatefulWidget {
  const DesktopPageHost({super.key, required this.activeId, required this.active,
    this.retainedId, this.retained});
  final Object activeId;
  final Widget active;
  final Object? retainedId;
  final Widget? retained;
  @override
  State<DesktopPageHost> createState() => DesktopPageHostState();
}

class DesktopPageHostState extends State<DesktopPageHost> {
  final _activeContexts = <Object, GlobalKey>{};

  /// Restore the shell's scroll-to-top affordance even if returning to a live
  /// list produces no scroll event. Do not select horizontal shelves.
  ScrollPosition? get activeVerticalPosition {
    final root = _activeContexts[widget.activeId]?.currentContext;
    ScrollPosition? result;
    void visit(Element e) {
      if (result != null) return;
      if (e is StatefulElement && e.state is ScrollableState) {
        final state = e.state as ScrollableState;
        if ((state.axisDirection == AxisDirection.down || state.axisDirection == AxisDirection.up)
            && state.position.hasContentDimensions) {
          result = state.position;
          return;
        }
      }
      e.visitChildren(visit);
    }
    if (root is Element) visit(root);
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final keys = {widget.activeId, if (widget.retainedId != null) widget.retainedId!};
    _activeContexts.removeWhere((key, _) => !keys.contains(key));
    Widget slot(Object id, Widget child, bool active) => _PageSlot(
      key: ValueKey(id), active: active,
      child: KeyedSubtree(key: _activeContexts.putIfAbsent(id, () => GlobalKey()), child: child),
    );
    return Stack(fit: StackFit.expand, children: [
      if (widget.retainedId != null && widget.retained != null && widget.retainedId != widget.activeId)
        slot(widget.retainedId!, widget.retained!, false),
      slot(widget.activeId, widget.active, true),
    ]);
  }
}

class _PageSlot extends StatelessWidget {
  const _PageSlot({super.key, required this.active, required this.child});
  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) => Offstage(
    offstage: !active,
    child: TickerMode(
      enabled: active,
      child: ExcludeFocus(excluding: !active, child: child),
    ),
  );
}

/// The controller belongs to the detail page, not the lazily built sliver.
/// Scrolling a header out of view and back must not restart its entrance.
class DesktopDetailHeader extends StatelessWidget {
  const DesktopDetailHeader({super.key, required this.progress, required this.child});
  final Animation<double> progress;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: progress,
    child: child,
    builder: (context, child) {
      final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      final distance = reduce ? 0.0 :
          desktopRevealDistance * (1 - desktopRevealCurve.transform(progress.value));
      return Transform.translate(offset: Offset(0, distance), child: child);
    },
  );
}
