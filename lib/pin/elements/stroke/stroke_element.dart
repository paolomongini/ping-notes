import 'dart:convert';
import 'dart:typed_data';

import 'package:saber/pin/elements/pin_element.dart';

/// A pen, pencil, highlighter or shape stroke.
///
/// Only data: drawing reuses Saber's stroke rendering and arrives with the
/// viewport. [points] holds `x, y, pressure` triplets in page coordinates.
final class StrokeElement extends PinElement {
  new({
    required super.id,
    required this.tool,
    required this.color,
    required this.size,
    required Float32List points,
    super.extra,
  }) : assert(points.length % 3 == 0, 'points must be x, y, pressure triplets'),
       points = Float32List.fromList(points);

  static const typeName = 'stroke';
  static const currentVersion = 1;

  /// Saber tool id, e.g. `fountainPen`, `highlighter`, `pencil`.
  final String tool;

  /// ARGB color.
  final int color;

  /// Stroke width in points.
  final double size;

  final Float32List points;

  int get pointCount => points.length ~/ 3;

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
  };

  @override
  Json fieldsToJson() => {
    'tool': tool,
    'color': '#${color.toRadixString(16).padLeft(8, '0')}',
    'size': size,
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
