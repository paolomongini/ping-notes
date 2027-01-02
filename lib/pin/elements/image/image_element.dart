import 'dart:ui';

import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/placed_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';

/// A raster or vector image stored in the notebook's `assets/` folder.
final class ImageElement extends PinElement implements PlacedElement {
  const new({
    required super.id,
    required this.asset,
    required this.rect,
    super.extra,
  });

  static const typeName = 'image';
  static const currentVersion = 1;

  /// Asset file name, `<sha256>.<extension>`.
  final String asset;

  final PinRect rect;

  @override
  String get type => typeName;

  @override
  int get version => currentVersion;

  static const _keys = {...commonElementKeys, 'asset', 'rect'};

  @override
  Json fieldsToJson() => {'asset': asset, 'rect': rect.toJson()};

  @override
  bool get isPlaced => true;

  @override
  Rect boundsWith(double contentHeight) =>
      Rect.fromLTWH(rect.x, rect.y, rect.width, rect.height ?? contentHeight);

  @override
  List<Offset> lassoPoints(double contentHeight) =>
      pointsInside(boundsWith(contentHeight));

  @override
  bool hits(Offset point, double slack, double contentHeight) =>
      boundsWith(contentHeight).inflate(slack).contains(point);

  @override
  double allowedScale(double scale) => scale;

  @override
  ImageElement transformed(PlacedTransform transform) => ImageElement(
    id: id,
    asset: asset,
    rect: rect.transformed(transform),
    extra: extra,
  );

  factory fromJson(Json json) => ImageElement(
    id: json['id']! as String,
    asset: json['asset']! as String,
    rect: PinRect.fromJson(json['rect']),
    extra: extraFields(json, _keys),
  );
}
