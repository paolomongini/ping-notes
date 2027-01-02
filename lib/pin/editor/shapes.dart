import 'dart:math';
import 'dart:ui';

import 'package:one_dollar_unistroke_recognizer/one_dollar_unistroke_recognizer.dart';
import 'package:perfect_freehand/perfect_freehand.dart';
import 'package:ping_notes/components/canvas/_stroke.dart';
import 'package:ping_notes/pin/elements/placed_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';

/// What the Shapes tool draws.
enum ShapeKind {
  /// Drawn by hand, then replaced by the shape it looks like.
  freehand,
  line,
  arrow,
  rectangle,
  circle,
  triangle,
}

/// A finished shape: exact ([shape]), or a [line] through its corners.
final class DrawnShape {
  const new exact(StrokeShape this.shape) : line = const [];
  const new through(this.line) : shape = null;

  final StrokeShape? shape;
  final List<Offset> line;

  /// The shape dragged from [from] to [to]: lines go from one to the other,
  /// the others fill the box between them. [penSize] sizes the arrow's head.
  factory between(
    ShapeKind kind,
    Offset from,
    Offset to, {
    required double penSize,
  }) {
    final box = Rect.fromPoints(from, to);
    switch (kind) {
      case ShapeKind.freehand:
        throw ArgumentError('Freehand shapes are recognized, not dragged');
      case ShapeKind.line:
        return DrawnShape._straight(from, to);
      case ShapeKind.arrow:
        final end = _snapped(from, to);
        final back = from - end;
        final head = min(8 + penSize * 3, back.distance * 0.6);
        Offset wing(double angle) =>
            end + Offset.fromDirection(back.direction + angle, head);
        return DrawnShape.through([
          from,
          end,
          wing(pi / 7),
          end,
          wing(-pi / 7),
        ]);
      case ShapeKind.rectangle:
        return DrawnShape._rect(box);
      case ShapeKind.circle:
        // As big as the longer side, growing towards the pointer.
        final radius = box.longestSide / 2;
        return DrawnShape.exact(
          CircleShape(
            cx: from.dx + (to.dx < from.dx ? -radius : radius),
            cy: from.dy + (to.dy < from.dy ? -radius : radius),
            radius: radius,
          ),
        );
      case ShapeKind.triangle:
        return DrawnShape.through([
          box.topCenter,
          box.bottomRight,
          box.bottomLeft,
          box.topCenter,
        ]);
    }
  }

  /// The shape a freehand [drawn] line looks like, or null to keep it as
  /// drawn.
  ///
  /// Lines and stars come from Saber's recognizer. Closed shapes are compared
  /// with the stroke itself: the recognizer often takes rectangles for
  /// circles, and finds a shape in anything.
  static DrawnShape? recognize(List<Offset> drawn) {
    final points = _evenly(drawn, 128);
    if (points == null) return null;
    final box = _boxOf(points);
    // Dots and tiny marks look like anything.
    if (box.longestSide < _smallest) return null;

    final size = (box.width + box.height) / 2;
    if ((points.first - points.last).distance > size * 0.35) {
      // Open: a line, or a curve (a C, an L) that is not a shape.
      final found = recognizeUnistroke(points);
      return found?.name == DefaultUnistrokeNames.line && found!.score >= 0.8
          ? DrawnShape._straight(points.first, points.last)
          : null;
    }

    final triangle = _triangleIn(points), oval = _ovalIn(box);
    double error(double Function(Offset point) distance) =>
        points.map(distance).reduce((a, b) => a + b) / points.length / size;
    final rectangle = [
      box.topLeft,
      box.topRight,
      box.bottomRight,
      box.bottomLeft,
      box.topLeft,
    ];
    final (best, shape) = [
      (error((p) => distanceToLine(p, rectangle)), () => DrawnShape._rect(box)),
      (
        error((p) => distanceToLine(p, oval)),
        // Nobody draws a perfect circle: a slightly long one is meant as one.
        () => box.shortestSide < box.longestSide * 0.75
            ? DrawnShape.through(oval)
            : DrawnShape.exact(
                CircleShape(
                  cx: box.center.dx,
                  cy: box.center.dy,
                  radius: size / 2,
                ),
              ),
      ),
      (
        error((p) => distanceToLine(p, triangle)),
        () => DrawnShape.through(triangle),
      ),
    ].reduce((a, b) => a.$1 <= b.$1 ? a : b);
    if (best < 0.06) return shape();
    // Without lines: they stop the search, and make no sense when the ends
    // are the same point.
    final found = recognizeUnistroke(
      points,
      overrideReferenceUnistrokes: [
        for (final known in default$1Unistrokes)
          if (known.name != DefaultUnistrokeNames.line) known,
      ],
    );
    return found?.name == DefaultUnistrokeNames.star && found!.score >= 0.75
        ? DrawnShape.through(found.convertToCanonicalPolygon())
        : null;
  }

  /// In points: smaller strokes are not recognized.
  static const _smallest = 8.0;

  /// About [count] points at equal distances along [line]: a quick stroke has
  /// too few for the recognizer, a slow one has many where the pen waited.
  static List<Offset>? _evenly(List<Offset> line, int count) {
    var length = 0.0;
    for (var i = 1; i < line.length; i++) {
      length += (line[i] - line[i - 1]).distance;
    }
    if (length <= 0 || !length.isFinite) return null;
    final step = length / count;
    final points = [line.first];
    var next = step;
    for (var i = 1; i < line.length; i++) {
      final a = line[i - 1], b = line[i], side = (b - a).distance;
      for (; next <= side; next += step) {
        points.add(Offset.lerp(a, b, next / side)!);
      }
      next -= side;
    }
    return points..add(line.last);
  }

  static Rect _boxOf(List<Offset> points) => Rect.fromLTRB(
    points.map((p) => p.dx).reduce(min),
    points.map((p) => p.dy).reduce(min),
    points.map((p) => p.dx).reduce(max),
    points.map((p) => p.dy).reduce(max),
  );

  /// The oval that fills [box], closed.
  static List<Offset> _ovalIn(Rect box) => [
    for (var i = 0; i <= 48; i++)
      box.center +
          Offset(
            cos(2 * pi * i / 48) * box.width / 2,
            sin(2 * pi * i / 48) * box.height / 2,
          ),
  ];

  /// The largest triangle with its corners on [points], closed.
  static List<Offset> _triangleIn(List<Offset> points) {
    final some = [for (var i = 0; i < points.length; i += 3) points[i]];
    var best = -1.0, corners = (some.first, some.first, some.first);
    for (var i = 0; i < some.length; i++) {
      for (var j = i + 1; j < some.length; j++) {
        final ab = some[j] - some[i];
        for (var k = j + 1; k < some.length; k++) {
          final ac = some[k] - some[i];
          final area = (ab.dx * ac.dy - ab.dy * ac.dx).abs();
          if (area > best) {
            best = area;
            corners = (some[i], some[j], some[k]);
          }
        }
      }
    }
    final (a, b, c) = corners;
    return [a, b, c, a];
  }

  factory _straight(Offset from, Offset to) =>
      DrawnShape.through([from, _snapped(from, to)]);

  factory _rect(Rect box) => DrawnShape.exact(
    RectShape(PinRect(box.left, box.top, box.width, box.height)),
  );

  /// [to], made exactly level or upright with [from] if it almost is.
  static Offset _snapped(Offset from, Offset to) {
    final (_, end) = Stroke.snapLine(
      PointVector(from.dx, from.dy),
      PointVector(to.dx, to.dy),
    );
    return Offset(end.dx, end.dy);
  }

  /// [line] with points along its sides, so the lasso and the pen engine see
  /// all of it and not only its corners.
  List<Offset> get points => [
    for (var i = 0; i + 1 < line.length; i++)
      for (var k = 0, n = _pieces(line[i], line[i + 1]); k < n; k++)
        Offset.lerp(line[i], line[i + 1], k / n)!,
    if (line.isNotEmpty) line.last,
  ];

  static int _pieces(Offset a, Offset b) =>
      ((a - b).distance / 12).ceil().clamp(1, 100);
}
