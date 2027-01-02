import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/ruler/ruler_controller.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

/// Around the pages ([child]): the presses on the ruler move it, before
/// scrolling or anything else can take them.
class RulerGestures extends StatelessWidget {
  const new({
    super.key,
    required this.ruler,
    required this.takes,
    this.onMeasureTap,
    required this.child,
  });

  final RulerController ruler;
  final bool Function(PointerDownEvent event) takes;

  /// The measure was tapped; where it is, in the coordinates of this widget.
  final void Function(Rect box)? onMeasureTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    gestures: {
      _RulerRecognizer: GestureRecognizerFactoryWithHandlers<_RulerRecognizer>(
        _RulerRecognizer.new,
        (recognizer) => recognizer
          ..takes = takes
          ..dragStartBehavior = DragStartBehavior.down
          ..onStart = ((details) =>
              ruler.dragStart(touch: details.kind == PointerDeviceKind.touch))
          ..onUpdate = ((details) => ruler.drag(
            focal: details.localFocalPoint,
            by: details.focalPointDelta,
            rotation: details.rotation,
            zoom: details.scale,
          ))
          ..onDone = ruler.dragEnd
          ..onTap = (position) {
            if (!ruler.measureAt(position)) return;
            ruler.tapped();
            onMeasureTap?.call(ruler.measurePlace!.bounds);
          },
      ),
    },
    child: child,
  );
}

/// Takes the presses it wants at once.
class _RulerRecognizer extends ScaleGestureRecognizer {
  bool Function(PointerDownEvent event)? takes;

  /// The last finger was lifted. [onEnd] is not enough: it is not called if
  /// the fingers that were left did not move.
  VoidCallback? onDone;

  /// After [onDone], if one finger came and went without moving.
  void Function(Offset position)? onTap;

  PointerDownEvent? _tap;

  @override
  void didStopTrackingLastPointer(int pointer) {
    super.didStopTrackingLastPointer(pointer);
    onDone?.call();
    final tap = _tap;
    _tap = null;
    if (tap != null) onTap?.call(tap.localPosition);
  }

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      (takes?.call(event) ?? false) && super.isPointerAllowed(event);

  @override
  bool isPointerPanZoomAllowed(PointerPanZoomStartEvent event) => false;

  @override
  void handleEvent(PointerEvent event) {
    switch (event) {
      case PointerDownEvent():
        _tap = pointerCount == 0 ? event : null;
      case PointerCancelEvent():
        _tap = null;
      case _:
        if (_tap case final tap?
            when (event.position - tap.position).distance > kTouchSlop ||
                event.timeStamp - tap.timeStamp > kLongPressTimeout) {
          _tap = null;
        }
    }
    super.handleEvent(event);
    if (event is PointerDownEvent) resolve(GestureDisposition.accepted);
  }
}

/// Draws the ruler or the protractor above the pages, on screen.
class RulerPainter extends CustomPainter {
  new({
    required this.ruler,
    required this.camera,
    required this.colors,
    this.font,
  }) : super(repaint: Listenable.merge([ruler, camera]));

  final RulerController ruler;
  final ViewportCamera camera;
  final ColorScheme colors;

  /// The font of the numbers: that of the rest of the app.
  final String? font;

  static const _millimetre = 72 / 25.4;

  @override
  void paint(Canvas canvas, Size size) {
    switch (ruler.shown) {
      case null:
        break;
      case RulerKind.ruler:
        _paintRuler(canvas);
      case RulerKind.protractor:
        _paintProtractor(canvas);
    }
  }

  Paint get _body =>
      Paint()..color = colors.surfaceContainerHigh.withValues(alpha: 0.65);
  Paint get _edge => Paint()
    ..color = colors.onSurface.withValues(alpha: 0.7)
    ..style = PaintingStyle.stroke;

  /// Where it will go when it is let go: a colored veil with a dashed edge,
  /// not to be taken for the real one.
  void _paintProjection(Canvas canvas, Path outline) {
    final dashes = Path();
    for (final metric in outline.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += 11) {
        dashes.addPath(metric.extractPath(at, at + 7), Offset.zero);
      }
    }
    canvas
      ..drawPath(
        outline,
        Paint()..color = colors.primary.withValues(alpha: 0.16),
      )
      ..drawPath(
        dashes,
        Paint()
          ..color = colors.primary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
  }

  void _paintRuler(Canvas canvas) {
    final place = ruler.shownRuler;
    final scale = camera.scale;
    final center = camera.toScreen(place.center);
    final length = place.halfLength * scale, width = place.halfWidth * scale;
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(place.along.direction);
    final body = Rect.fromLTRB(-length, -width, length, width);
    canvas
      ..drawRect(body, _body)
      ..drawRect(body, _edge);
    // Millimetres, if there is room for them.
    final millimetre = _millimetre * scale;
    final every = [
      1,
      5,
      10,
      50,
    ].firstWhere((n) => n * millimetre >= 4, orElse: () => 100);
    final ticks = _edge;
    for (var n = 0; n * millimetre <= length; n += every) {
      final tall = n % 10 == 0
          ? 13.0
          : n % 5 == 0
          ? 9.0
          : 5.0;
      for (final x in {n * millimetre, -n * millimetre}) {
        canvas
          ..drawLine(Offset(x, -width), Offset(x, -width + tall), ticks)
          ..drawLine(Offset(x, width), Offset(x, width - tall), ticks);
      }
    }
    canvas.restore();
    if (ruler.hasProjection) {
      final to = ruler.ruler;
      Offset corner(double along, double across) => camera.toScreen(
        to.center +
            to.along * (along * to.halfLength) +
            to.across * (across * to.halfWidth),
      );
      _paintProjection(
        canvas,
        Path()..addPolygon([
          corner(-1, -1),
          corner(1, -1),
          corner(1, 1),
          corner(-1, 1),
        ], true),
      );
    }
    for (final crossing in ruler.ruler.crossings) {
      canvas.drawCircle(
        camera.toScreen(crossing),
        4,
        Paint()..color = colors.primary,
      );
    }
    _paintMeasure(canvas);
  }

  void _paintProtractor(Canvas canvas) {
    final place = ruler.shownProtractor;
    final center = camera.toScreen(place.center);
    final radius = max(0.0, place.radius * camera.scale - RulerController.gap);
    canvas
      ..drawCircle(center, radius, _body)
      ..drawCircle(center, radius, _edge);
    final degree = radius * pi / 180;
    final every = [
      1,
      5,
      10,
      15,
      30,
    ].firstWhere((n) => n * degree >= 4, orElse: () => 90);
    final ticks = _edge;
    for (var n = 0; n < 360; n += every) {
      final tall = min(
        radius / 4,
        n % 90 == 0
            ? 18.0
            : n % 10 == 0
            ? 12.0
            : n % 5 == 0
            ? 8.0
            : 5.0,
      );
      final to = Offset.fromDirection(-n * pi / 180);
      canvas.drawLine(
        center + to * radius,
        center + to * (radius - tall),
        ticks,
      );
      if (n % 30 == 0 && radius > RulerController.numbersFrom) {
        _text(canvas, center + to * (radius - 28), '$n', 11);
      }
    }
    // Where the compass would be.
    const arm = 8.0;
    canvas
      ..drawLine(
        center - const Offset(arm, 0),
        center + const Offset(arm, 0),
        ticks,
      )
      ..drawLine(
        center - const Offset(0, arm),
        center + const Offset(0, arm),
        ticks,
      );
    if (ruler.hasProjection) {
      final to = ruler.protractor;
      final at = camera.toScreen(to.center);
      const arm = Offset(8, 0), down = Offset(0, 8);
      _paintProjection(
        canvas,
        Path()..addOval(
          Rect.fromCircle(center: at, radius: to.radius * camera.scale),
        ),
      );
      final cross = Paint()
        ..color = colors.primary
        ..strokeWidth = 2;
      canvas
        ..drawLine(at - arm, at + arm, cross)
        ..drawLine(at - down, at + down, cross);
    }
    _paintMeasure(canvas);
  }

  void _paintMeasure(Canvas canvas) {
    final place = ruler.measurePlace!;
    final painter = _painter(ruler.measureText.join('\n'), 15, FontWeight.w600);
    const around = Size(16, 6);
    final shrink = min(
      1.0,
      min(
        place.size.width / (painter.width + around.width),
        place.size.height / (painter.height + around.height),
      ),
    );
    canvas
      ..save()
      ..translate(place.center.dx, place.center.dy)
      ..rotate(place.turn)
      ..scale(shrink)
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset.zero,
            width: painter.width + around.width,
            height: painter.height + around.height,
          ),
          const Radius.circular(12),
        ),
        Paint()..color = colors.surface.withValues(alpha: 0.85),
      );
    painter
      ..paint(canvas, -painter.size.center(Offset.zero))
      ..dispose();
    canvas.restore();
  }

  void _text(Canvas canvas, Offset center, String text, double size) {
    final painter = _painter(text, size, FontWeight.normal);
    painter
      ..paint(canvas, center - painter.size.center(Offset.zero))
      ..dispose();
  }

  TextPainter _painter(String text, double size, FontWeight weight) =>
      TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: colors.onSurface,
            fontFamily: font,
            fontSize: size,
            fontWeight: weight,
          ),
        ),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout();

  @override
  bool shouldRepaint(RulerPainter old) =>
      old.ruler != ruler ||
      old.camera != camera ||
      old.colors != colors ||
      old.font != font;
}
