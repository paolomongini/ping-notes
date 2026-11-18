import 'dart:convert';
import 'dart:typed_data';

import 'package:saber/pin/elements/ink_element.dart';
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/model/geometry.dart';

/// A geometric shape drawn with the shape pen, kept as a shape (not points)
/// so it stays exact when scaled.
sealed class StrokeShape {
  const new({this.extra = const {}});

  /// Unknown fields, written back unchanged.
  final Json extra;

  Json toJson();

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
  Json toJson() => {...extra, 'kind': 'rect', 'rect': rect.toJson()};
}

/// A pen, pencil, highlighter or shape stroke.
///
/// Only data: drawing reuses Saber's stroke rendering and arrives with the
/// viewport. [points] holds `x, y, pressure` triplets in page coordinates;
/// a NaN pressure means the point was recorded without pressure.
final class StrokeElement extends PinElement implements InkElement {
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

  int get pointCount => points.length ~/ 3;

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
    'color': '#${color.toRadixString(16).padLeft(8, '0')}',
    'size': size,
    'pressure': pressure,
    if (pen.isNotEmpty) 'pen': pen,
    if (shape != null) 'shape': shape!.toJson(),
    'points': encodePoints(points),
  };

  factory fromJson(Json json) {
    final color = json['color']! as String;
    if (!color.startsWith('#') || color.length != 9) {
      throw FormatException('Invalid stroke color: $color');
    }
    return StrokeElement(
      id: json['id']! as String,
      tool: json['tool']! as String,
      color: int.parse(color.substring(1), radix: 16),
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
