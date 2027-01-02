import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:perfect_freehand/perfect_freehand.dart';
import 'package:ping_notes/data/tools/laser_pointer.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:sbn/has_size.dart';
import 'package:sbn/tool_id.dart';

/// A trail of the laser, on the page where it began.
typedef LaserTrail = ({PageSlot slot, LaserStroke stroke});

/// Saber's laser pointer: a glowing trail that fades by itself, to show
/// something to somebody. Nothing of it gets to the notebook, so it works also
/// where nothing can be written.
class LaserController extends ChangeNotifier implements ViewportInput {
  /// How thick the trail is on the screen, whatever the zoom.
  static const _thickness = 12.0;

  /// The trails in sight: the one being drawn and those fading.
  List<LaserTrail> get trails => List.unmodifiable(_trails);
  final _trails = <LaserTrail>[];

  LaserTrail? _current;

  /// How long after the one before each point came: it fades as it was drawn.
  var _delays = <Duration>[];
  Duration _last = Duration.zero;
  var _isDisposed = false;

  @override
  Set<PointerDeviceKind>? get scrollDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.trackpad,
  };

  @override
  bool accepts(PointerDownEvent event) => switch (event.kind) {
    PointerDeviceKind.stylus => true,
    PointerDeviceKind.mouse => event.buttons == kPrimaryMouseButton,
    _ => false,
  };

  @override
  void pointerDown(PointerDownEvent event, PageHit hit, double scale) {
    _end();
    LaserPointer.isDrawing = true;
    final stroke = LaserStroke(
      color: LaserPointer.outerColor,
      pressureEnabled: false,
      options: StrokeOptions(
        size: _thickness / scale,
        smoothing: 0.7,
        streamline: 0.7,
      ),
      pageIndex: 0,
      page: const HasSize(Size.zero),
      toolId: ToolId.laserPointer,
    );
    _current = (slot: hit.slot, stroke: stroke);
    _trails.add(_current!);
    _delays = [];
    _last = event.timeStamp;
    _add(event, hit.point);
  }

  @override
  void pointerMove(PointerMoveEvent event, Offset pagePoint, double scale) =>
      _add(event, pagePoint);

  void _add(PointerEvent event, Offset point) {
    final current = _current;
    if (current == null) return;
    current.stroke.addPoint(point);
    _delays.add(event.timeStamp - _last);
    _last = event.timeStamp;
    notifyListeners();
  }

  @override
  void pointerUp(PointerEvent event) => _end();

  /// Lets the trail being drawn fade, also if the system cancelled it.
  void _end() {
    final current = _current;
    if (current == null) return;
    _current = null;
    LaserPointer.isDrawing = false;
    current.stroke
      ..options.isComplete = true
      ..markPolygonNeedsUpdating();
    unawaited(
      LaserPointer.fadeOutStroke(
        stroke: current.stroke,
        strokePointDelays: _delays,
        redrawPage: _redraw,
        deleteStroke: (_) => _trails.remove(current),
      ),
    );
    _redraw();
  }

  void _redraw() {
    if (!_isDisposed) notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    // Or the trails fading would wait for ever.
    if (_current != null) LaserPointer.isDrawing = false;
    _current = null;
    super.dispose();
  }
}

/// Paints the trails of the laser in screen coordinates, as Saber does.
class LaserPainter extends CustomPainter {
  new({required this.laser, required this.origin, required this.scale})
    : super(repaint: laser);

  final LaserController laser;
  final Offset origin;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (:slot, :stroke) in laser.trails) {
      canvas
        ..save()
        ..scale(scale)
        ..translate(slot.rect.left - origin.dx, slot.rect.top - origin.dy)
        ..drawPath(
          stroke.highQualityPath,
          Paint()
            ..color = stroke.color
            ..maskFilter = MaskFilter.blur(
              BlurStyle.solid,
              stroke.options.size * 0.4,
            ),
        )
        ..drawPath(stroke.innerPath, Paint()..color = const Color(0xDDffffff))
        ..restore();
    }
  }

  @override
  bool shouldRepaint(LaserPainter old) =>
      old.origin != origin || old.scale != scale || old.laser != laser;
}
