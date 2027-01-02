import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';

import 'package:ping_notes/pin/elements/ink_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/placed_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';

/// A geometric shape drawn with the shape pen, kept as a shape (not points)
/// so it stays exact when scaled.
sealed class StrokeShape {
  const new({this.extra = const {}});

  /// Unknown fields, written back unchanged.
  final Json extra;

  Json toJson();

  /// Points along its outline, back to the first.
  List<Offset> get outline;

  StrokeShape transformed(PlacedTransform transform);

  /// Throws [FormatException] for a kind this Pin does not know; the
  /// [ElementRegistry] then keeps the whole stroke unchanged.
  factory fromJson(Json json) => switch (json['kind']) {
    'circle' => CircleShape(
      cx: (json['cx']! as num).toDouble(),
      cy: (json['cy']! as num).toDouble(),
      radius: (json['r']! as num).toDouble(),
      extra: extraFields(json, CircleShape._keys),
    ),
    'rect' => RectShape(
      PinRect.fromJson(json['rect']),
      extra: extraFields(json, RectShape._keys),
    ),
    _ => throw FormatException('Unknown stroke shape: $json'),
  };
}

final class CircleShape extends StrokeShape {
  const new({
    required this.cx,
    required this.cy,
    required this.radius,
    super.extra,
  });

  static const _keys = {'kind', 'cx', 'cy', 'r'};

  final double cx;
  final double cy;
  final double radius;

  @override
  List<Offset> get outline => [
    for (var i = 0; i <= 32; i++)
      Offset(cx, cy) + Offset.fromDirection(2 * pi * i / 32, radius),
  ];

  @override
  CircleShape transformed(PlacedTransform transform) {
    final center = transform.apply(Offset(cx, cy));
    return CircleShape(
      cx: center.dx,
      cy: center.dy,
      radius: radius * transform.scale,
      extra: extra,
    );
  }

  @override
  Json toJson() => {
    ...extra,
    'kind': 'circle',
    'cx': cx,
    'cy': cy,
    'r': radius,
  };
}

final class RectShape extends StrokeShape {
  const new(this.rect, {super.extra});

  static const _keys = {'kind', 'rect'};

  final PinRect rect;

  @override
  List<Offset> get outline {
    final box = Rect.fromLTWH(rect.x, rect.y, rect.width, rect.height ?? 0);
    final corners = [
      box.topLeft,
      box.topRight,
      box.bottomRight,
      box.bottomLeft,
    ];
    return [
      for (var i = 0; i < 4; i++)
        for (var k = 0; k < 5; k++)
          Offset.lerp(corners[i], corners[(i + 1) % 4], k / 5)!,
      box.topLeft,
    ];
  }

  @override
  RectShape transformed(PlacedTransform transform) =>
      RectShape(rect.transformed(transform), extra: extra);

  @override
  Json toJson() => {...extra, 'kind': 'rect', 'rect': rect.toJson()};
}

/// A pen, pencil, highlighter or shape stroke.
///
/// Only data: drawing reuses Saber's stroke rendering and arrives with the
/// viewport. [points] holds `x, y, pressure` triplets in page coordinates;
/// a NaN pressure means the point was recorded without pressure.
final class StrokeElement extends PinElement
    implements InkElement, PlacedElement, ColoredElement {
  new({
    required super.id,
    required this.tool,
    required this.color,
    required this.size,
    required Float32List points,
    this.pressure = true,
    this.pen = const {},
    this.shape,
    super.extra,
  }) : assert(points.length % 3 == 0, 'points must be x, y, pressure triplets'),
       points = Float32List.fromList(points);

  static const typeName = 'stroke';
  static const currentVersion = 1;

  /// Saber tool id: `fountainPen`, `ballpointPen`, `Highlighter`, `Pencil`,
  /// `ShapePen`.
  final String tool;

  /// ARGB color.
  final int color;

  /// Stroke width in points.
  final double size;

  final Float32List points;

  /// Whether the stroke width follows the recorded pressure.
  final bool pressure;

  /// Pen dynamics, as perfect_freehand options with readable keys:
  /// `thinning`, `smoothing`, `streamline`, `simulatePressure`,
  /// `taperStart`, `taperEnd`, `capStart`, `capEnd`.
  /// Missing keys use the tool's defaults.
  final Json pen;

  /// Set for shape-pen strokes; [points] is then usually empty.
  final StrokeShape? shape;

  /// Whether it goes straight from a point to the next one: shapes, whatever
  /// the pen, and what was drawn along the ruler.
  bool get isExact =>
      shape != null ||
      tool == 'ShapePen' ||
      pen['smoothing'] == 0 && pen['streamline'] == 0;

  int get pointCount => points.length ~/ 3;

  /// The line it follows, in the middle of the ink.
  late final List<Offset> _line =
      shape?.outline ??
      [
        for (var i = 0; i < points.length; i += 3)
          Offset(points[i], points[i + 1]),
      ];

  late final Rect _bounds = _line.isEmpty
      ? Rect.zero
      : Rect.fromLTRB(
          _line.map((p) => p.dx).reduce(min),
          _line.map((p) => p.dy).reduce(min),
          _line.map((p) => p.dx).reduce(max),
          _line.map((p) => p.dy).reduce(max),
        ).inflate(size / 2);

  @override
  bool get isPlaced => _line.isNotEmpty;

  @override
  Rect boundsWith(double contentHeight) => _bounds;

  @override
  List<Offset> lassoPoints(double contentHeight) => _line;

  @override
  bool hits(Offset point, double slack, double contentHeight) =>
      _bounds.inflate(slack).contains(point) &&
      distanceToLine(point, _line) <= size / 2 + slack;

  @override
  double allowedScale(double scale) => scale;

  @override
  StrokeElement transformed(PlacedTransform transform) {
    final moved = Float32List.fromList(points);
    for (var i = 0; i < moved.length; i += 3) {
      final point = transform.apply(Offset(moved[i], moved[i + 1]));
      moved[i] = point.dx;
      moved[i + 1] = point.dy;
    }
    return _copyWith(
      size: size * transform.scale,
      points: moved,
      // Tapers have a length, or -1 for "the whole stroke".
      pen: {
        for (final MapEntry(:key, :value) in pen.entries)
          key: switch (value) {
            final num length
                when length > 0 && (key == 'taperStart' || key == 'taperEnd') =>
              length * transform.scale,
            _ => value,
          },
      },
      shape: shape?.transformed(transform),
    );
  }

  @override
  StrokeElement withColor(int argb) => _copyWith(
    color: (color & 0xff000000) | (argb & 0x00ffffff),
    shape: shape,
  );

  StrokeElement _copyWith({
    int? color,
    double? size,
    Float32List? points,
    Json? pen,
    required StrokeShape? shape,
  }) => StrokeElement(
    id: id,
    tool: tool,
    color: color ?? this.color,
    size: size ?? this.size,
    points: points ?? this.points,
    pressure: pressure,
    pen: pen ?? this.pen,
    shape: shape,
    extra: extra,
  );

  @override
  List<StrokeElement> get inkStrokes => [this];

  @override
  String get type => typeName;

  @override
  int get version => currentVersion;

  static const _keys = {
    ...commonElementKeys,
    'tool',
    'color',
    'size',
    'points',
    'pressure',
    'pen',
    'shape',
  };

  @override
  Json fieldsToJson() => {
    'tool': tool,
    'color': colorToJson(color),
    'size': size,
    'pressure': pressure,
    if (pen.isNotEmpty) 'pen': pen,
    if (shape != null) 'shape': shape!.toJson(),
    'points': encodePoints(points),
  };

  factory fromJson(Json json) {
    return StrokeElement(
      id: json['id']! as String,
      tool: json['tool']! as String,
      color: colorFromJson(json['color']),
      size: (json['size']! as num).toDouble(),
      pressure: json['pressure'] as bool? ?? true,
      pen: json['pen'] as Json? ?? const {},
      shape: json['shape'] == null
          ? null
          : StrokeShape.fromJson(json['shape']! as Json),
      points: decodePoints(json['points']! as String),
      extra: extraFields(json, _keys),
    );
  }

  /// Packs floats as little-endian float32 in base64, so files read the same
  /// on every platform.
  static String encodePoints(Float32List points) {
    final bytes = ByteData(points.length * 4);
    for (var i = 0; i < points.length; i++) {
      bytes.setFloat32(i * 4, points[i], Endian.little);
    }
    return base64Encode(bytes.buffer.asUint8List());
  }

  static Float32List decodePoints(String encoded) {
    final raw = base64Decode(encoded);
    if (raw.length % 12 != 0) {
      throw const FormatException(
        'Stroke points are not x, y, pressure triplets',
      );
    }
    final bytes = ByteData.sublistView(raw);
    return Float32List.fromList([
      for (var i = 0; i < raw.length; i += 4)
        bytes.getFloat32(i, Endian.little),
    ]);
  }
}
