import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/model/geometry.dart';

/// A raster or vector image stored in the notebook's `assets/` folder.
final class ImageElement extends PinElement {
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

  factory fromJson(Json json) => ImageElement(
    id: json['id']! as String,
    asset: json['asset']! as String,
    rect: PinRect.fromJson(json['rect']),
    extra: extraFields(json, _keys),
  );
}
