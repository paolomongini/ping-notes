import 'dart:math';
import 'dart:ui';

import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';

/// Grows by [scale] around [anchor], then moves by [shift] (page points).
final class PlacedTransform {
  const new({
    this.anchor = Offset.zero,
    this.scale = 1,
    this.shift = Offset.zero,
  });

  final Offset anchor;
  final double scale;
  final Offset shift;

  Offset apply(Offset point) => anchor + (point - anchor) * scale + shift;

  Rect applyToRect(Rect rect) =>
      Rect.fromPoints(apply(rect.topLeft), apply(rect.bottomRight));
}

extension PlacedRect on PinRect {
  PinRect transformed(PlacedTransform transform) {
    final corner = transform.apply(Offset(x, y));
    final height = this.height;
    return PinRect(
      corner.dx,
      corner.dy,
      width * transform.scale,
      height == null ? null : height * transform.scale,
    );
  }
}

/// An element with a place of its own on the page: the lasso can pick it,
/// move it and resize it. A type takes part by implementing this.
abstract interface class PlacedElement implements PinElement {
  /// False if this one follows the page instead (e.g. the page's text).
  bool get isPlaced;

  /// The box around it. [contentHeight] is how tall it is drawn, for the
  /// elements that are as tall as their content.
  Rect boundsWith(double contentHeight);

  /// Points spread over it: it is picked if most are inside the lasso.
  List<Offset> lassoPoints(double contentHeight);

  /// Whether a tap at [point] is on it, or within [slack] of it.
  bool hits(Offset point, double slack, double contentHeight);

  /// The nearest to [scale] it can take and still look the same.
  double allowedScale(double scale);

  /// The same element (same id) elsewhere or in another size.
  PinElement transformed(PlacedTransform transform);
}

/// An element whose color can be changed.
abstract interface class ColoredElement implements PinElement {
  /// The same element with the red, green and blue of [argb]; how
  /// transparent it is does not change.
  PinElement withColor(int argb);
}

/// Points spread evenly inside [rect].
List<Offset> pointsInside(Rect rect) => [
  for (var x = 0; x < 5; x++)
    for (var y = 0; y < 5; y++)
      Offset(
        rect.left + rect.width * (x + 0.5) / 5,
        rect.top + rect.height * (y + 0.5) / 5,
      ),
];

/// How far [point] is from the line through [points].
double distanceToLine(Offset point, List<Offset> points) {
  if (points.isEmpty) return double.infinity;
  var best = (point - points.first).distanceSquared;
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], ab = points[i] - a;
    final length = ab.distanceSquared;
    final along = length == 0
        ? 0.0
        : (((point - a).dx * ab.dx + (point - a).dy * ab.dy) / length).clamp(
            0.0,
            1.0,
          );
    best = min(best, (point - a - ab * along).distanceSquared);
  }
  return sqrt(best);
}
