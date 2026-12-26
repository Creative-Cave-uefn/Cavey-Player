import 'package:flutter/gestures.dart' show DragStartBehavior, PointerEvent, kPrimaryButton;
import 'package:flutter/material.dart';

import '../core/track_table_layout.dart';
import 'theme.dart';

/// Header-only drag preview. The data rows continue using the committed layout.
/// Stable keys let neighboring headings animate instead of jumping on hover.
class TrackColumnHeader extends StatefulWidget {
  final TrackTableLayout layout;
  final Widget Function(String id, bool dragging) labelBuilder;
  final Widget Function(String id) resizeBuilder;
  final String Function(String id) titleOf;
  final void Function(String from, String to) onReorder;
  const TrackColumnHeader({
    super.key,
    required this.layout,
    required this.labelBuilder,
    required this.resizeBuilder,
    required this.titleOf,
    required this.onReorder,
  });

  @override
  State<TrackColumnHeader> createState() => _TrackColumnHeaderState();
}

class _TrackColumnHeaderState extends State<TrackColumnHeader> {
  final _surface = GlobalKey();
  int? _pointer;
  String? _pressedColumn;
  String? _dragged;
  String? _target;
  double _grabOffset = 0;
  double _feedbackLeft = 0;

  double get _extent => widget.layout.widths.values.fold(0.0, (a, b) => a + b);
  Map<String, double> _offsets(Iterable<String> order) {
    var x = 0.0;
    final offsets = <String, double>{};
    for (final id in order) {
      offsets[id] = x;
      x += widget.layout.widths[id]!;
    }
    return offsets;
  }

  Offset _local(Offset global) =>
      (_surface.currentContext!.findRenderObject() as RenderBox).globalToLocal(global);

  void _start(String id, DragStartDetails details) {
    if (_dragged != null || _pointer == null || _pressedColumn != id) return;
    Tooltip.dismissAllToolTips();
    final at = _local(details.globalPosition).dx;
    final left = _offsets(widget.layout.order)[id]!;
    setState(() {
      _dragged = id;
      _target = id;
      _grabOffset = (at - left).clamp(0.0, widget.layout.widths[id]!).toDouble();
      _feedbackLeft = left;
    });
  }

  String? _targetAt(Offset point) => point.dy >= -24 && point.dy <= 56
      ? widget.layout.columnAt(point.dx)
      : null;

  void _update(String id, Offset globalPosition) {
    if (_dragged != id) return;
    final point = _local(globalPosition);
    final width = widget.layout.widths[id]!;
    // Hit-test the original slots, not the animated destinations. Otherwise
    // swapping headings under a stationary mouse oscillates between targets.
    final target = _targetAt(point);
    final left = (point.dx - _grabOffset).clamp(0.0, _extent - width).toDouble();
    if (_target == target && _feedbackLeft == left) return;
    setState(() {
      _target = target;
      _feedbackLeft = left;
    });
  }

  // An accepted Flutter drag can call onHorizontalDragEnd on PointerCancel.
  // Commit only on a real release of the original primary pointer.
  void _endPointer(PointerEvent event, {required bool commit}) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    _pressedColumn = null;
    final from = _dragged;
    final to = commit && from != null ? _targetAt(_local(event.position)) : null;
    if (from == null) return;
    setState(() {
      _dragged = null;
      _target = null;
    });
    if (commit && to != null && from != to) widget.onReorder(from, to);
  }

  @override
  void didUpdateWidget(covariant TrackColumnHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((_pressedColumn != null && !widget.layout.order.contains(_pressedColumn)) ||
        (_dragged != null && !widget.layout.order.contains(_dragged)) ||
        (_target != null && !widget.layout.order.contains(_target))) {
      _pointer = null;
      _pressedColumn = null;
      _dragged = null;
      _target = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final drag = _dragged;
    final preview = drag != null && _target != null
        ? widget.layout.previewOrder(drag, _target!)
        : widget.layout.order;
    final offsets = _offsets(preview);
    return SizedBox(
      key: _surface,
      width: _extent,
      height: 32,
      child: Stack(clipBehavior: Clip.hardEdge, children: [
        for (final id in widget.layout.order)
          AnimatedPositioned(
            key: ValueKey('column-position:$id'),
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOutCubic,
            top: 0, bottom: 0, left: offsets[id]!,
            width: widget.layout.widths[id]!,
            child: Stack(fit: StackFit.expand, children: [
              Positioned.fill(right: id == 'likes' ? 0 : 10,
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (event) {
                    if (_pointer != null || event.buttons != kPrimaryButton) return;
                    _pointer = event.pointer;
                    _pressedColumn = id;
                  },
                  onPointerMove: (event) {
                    if (event.pointer == _pointer) _update(id, event.position);
                  },
                  onPointerUp: (event) => _endPointer(event, commit: true),
                  onPointerCancel: (event) => _endPointer(event, commit: false),
                  child: GestureDetector(
                    key: ValueKey('column-drag:$id'),
                    behavior: HitTestBehavior.opaque,
                    dragStartBehavior: DragStartBehavior.down,
                    onHorizontalDragStart: (d) => _start(id, d),
                    onHorizontalDragUpdate: (d) => _update(id, d.globalPosition),
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 120),
                      opacity: drag == id ? .28 : 1,
                      child: widget.labelBuilder(id, drag != null),
                    ),
                  ),
                ),
              ),
              if (id != 'likes') Positioned(right: 0, top: 0, bottom: 0, width: 10,
                child: IgnorePointer(ignoring: drag != null, child: widget.resizeBuilder(id))),
            ]),
          ),
        if (drag != null)
          Positioned(
            key: const ValueKey('column-drag-feedback'),
            top: 1, bottom: 1, left: _feedbackLeft,
            width: widget.layout.widths[drag]!,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: C.glass,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: C.line),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Align(alignment: Alignment.centerLeft, child: Text(
                    widget.titleOf(drag), maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: C.text, fontWeight: FontWeight.w500),
                  )),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}
