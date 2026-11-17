/// Plain geometry types for the data model, in PDF points (1/72 inch).
///
/// They are deliberately independent of Flutter so the data model can be
/// read, written and tested without a UI.
library;

final class PageSize {
  const new(this.width, this.height);

  final double width;
  final double height;

  // ISO 216 sizes, converted from millimetres (1 mm = 72 / 25.4 pt).
  static const a4Portrait = PageSize(595.2756, 841.8898);
  static const a4Landscape = PageSize(841.8898, 595.2756);
  static const a5Portrait = PageSize(419.5276, 595.2756);
  static const letterPortrait = PageSize(612, 792);
  // Same sizes PowerPoint uses: 13.333 × 7.5 in and 10 × 7.5 in.
  static const slide16x9 = PageSize(960, 540);
  static const slide4x3 = PageSize(720, 540);

  List<double> toJson() => [width, height];

  factory fromJson(Object? json) {
    if (json is List && json.length == 2) {
      return PageSize(
        (json[0]! as num).toDouble(),
        (json[1]! as num).toDouble(),
      );
    }
    throw FormatException('Invalid page size: $json');
  }

  @override
  bool operator ==(Object other) =>
      other is PageSize && other.width == width && other.height == height;

  @override
  int get hashCode => Object.hash(width, height);

  @override
  String toString() => 'PageSize($width, $height)';
}

/// A rectangle whose [height] may be null, meaning "as tall as the content".
final class PinRect {
  const new(this.x, this.y, this.width, [this.height]);

  final double x;
  final double y;
  final double width;
  final double? height;

  List<double?> toJson() => [x, y, width, height];

  factory fromJson(Object? json) {
    if (json is List && (json.length == 3 || json.length == 4)) {
      return PinRect(
        (json[0]! as num).toDouble(),
        (json[1]! as num).toDouble(),
        (json[2]! as num).toDouble(),
        json.length == 4 ? (json[3] as num?)?.toDouble() : null,
      );
    }
    throw FormatException('Invalid rect: $json');
  }

  @override
  bool operator ==(Object other) =>
      other is PinRect &&
      other.x == x &&
      other.y == y &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(x, y, width, height);

  @override
  String toString() => 'PinRect($x, $y, $width, $height)';
}
