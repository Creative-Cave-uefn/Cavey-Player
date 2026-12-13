import 'package:flutter/material.dart';

/// Adapted from the mobile KitPress release and ZoomPageRoute easing.
/// Desktop pages use a short transform, not an expensive full-screen cover flight.
const desktopRevealCurve = Cubic(.32,.72,0,1);
const desktopReleaseCurve = Curves.easeOutBack;

/// Keeps exactly the current page and, while looking at a collection, at most
/// one library page. Identity is stable across both slots. No outgoing snapshots.
class DesktopPageHost extends StatefulWidget {
  const DesktopPageHost({super.key, required this.activeId, required this.active,
    required this.animate, this.retainedId, this.retained});
  final Object activeId;
  final Widget active;
  final bool animate;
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
      key: ValueKey(id), active: active, animate: widget.animate,
      child: KeyedSubtree(key: _activeContexts.putIfAbsent(id, () => GlobalKey()), child: child),
    );
    return Stack(fit: StackFit.expand, children: [
      if (widget.retainedId != null && widget.retained != null && widget.retainedId != widget.activeId)
        slot(widget.retainedId!, widget.retained!, false),
      slot(widget.activeId, widget.active, true),
    ]);
  }
}

class _PageSlot extends StatefulWidget {
  const _PageSlot({super.key,required this.active,required this.animate,required this.child});
  final bool active, animate;
  final Widget child;
  @override
  State<_PageSlot> createState() => _PageSlotState();
}

class _PageSlotState extends State<_PageSlot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync:this,duration:const Duration(milliseconds:280),value:1);
  late final Animation<double> _scale = Tween<double>(begin:.985,end:1).animate(CurveTween(curve:desktopRevealCurve).animate(_c));
  late final Animation<Offset> _slide = Tween<Offset>(begin:const Offset(0,.012),end:Offset.zero).animate(CurveTween(curve:desktopRevealCurve).animate(_c));
  bool _reduce=false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce=MediaQuery.maybeDisableAnimationsOf(context)??false;
    if (_reduce != reduce) {
      _reduce=reduce;
      if(reduce) { _c.stop(); _c.value=1; }
    }
  }

  @override
  void didUpdateWidget(_PageSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) { _c.stop(); _c.value=1; }
    else if (!oldWidget.active && widget.animate && !_reduce) { _c.forward(from:0); }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if(mounted && widget.active && widget.animate && !_reduce) _c.forward(from:0);
    });
  }

  @override
  void dispose() { _c.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Offstage(
    offstage:!widget.active,
    child:TickerMode(enabled:widget.active,
      child:ExcludeFocus(excluding:!widget.active,
        child:SlideTransition(position:_slide,
          child:ScaleTransition(scale:_scale, child:widget.child),
        ),
      ),
    ),
  );
}
