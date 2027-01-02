import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// Tells when one finger goes quickly sideways over [child], without taking
/// the touch away from it.
class SidewaysSwipe extends StatefulWidget {
  const new({
    super.key,
    required this.child,
    required this.onSwipe,
    required this.startsAt,
    required this.enabled,
  });

  final Widget child;

  /// Whether a finger that comes down here is free: nothing under it takes it.
  final bool Function(PointerDownEvent event) startsAt;

  /// Asked when the finger comes down and again when it goes up.
  final bool Function() enabled;

  /// 1 to what is at the right (the finger goes left), -1 to the left.
  final ValueChanged<int> onSwipe;

  @override
  State<SidewaysSwipe> createState() => _SidewaysSwipeState();
}

class _SidewaysSwipeState extends State<SidewaysSwipe> {
  static const _distance = 80.0;
  static const _time = Duration(milliseconds: 700);

  final _down = <int>{};
  PointerDownEvent? _start;

  void _onUp(PointerEvent event) {
    _down.remove(event.pointer);
    final start = _start;
    if (start == null || event.pointer != start.pointer) return;
    _start = null;
    if (event is! PointerUpEvent || event.timeStamp - start.timeStamp > _time) {
      return;
    }
    final moved = event.position - start.position;
    if (moved.dx.abs() < _distance || moved.dx.abs() < 2 * moved.dy.abs()) {
      return;
    }
    if (widget.enabled()) widget.onSwipe(moved.dx < 0 ? 1 : -1);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      if (event.kind != PointerDeviceKind.touch) return;
      _down.add(event.pointer);
      _start = _down.length == 1 && widget.enabled() && widget.startsAt(event)
          ? event
          : null;
    },
    onPointerUp: _onUp,
    onPointerCancel: _onUp,
    child: widget.child,
  );
}
