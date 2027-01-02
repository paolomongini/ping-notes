import 'dart:ui';

import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/placed_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';

enum MarkdownLayout {
  /// The page's main text: page width minus margins, continues onto the
  /// following pages when it is too long.
  flow,

  /// A block placed anywhere, on the sheet or on the desk around it.
  free,
}

/// A block of Markdown (with `$…$` math). The source is stored as plain text.
final class MarkdownElement extends PinElement implements PlacedElement {
  const new({
    required super.id,
    required this.layout,
    required this.source,
    this.rect,
    this.fontSize,
    super.extra,
  }) : assert(
         (layout == MarkdownLayout.free) == (rect != null),
         'free blocks need a rect, flow blocks must not have one',
       );

  static const typeName = 'markdown';
  static const currentVersion = 1;

  final MarkdownLayout layout;
  final String source;

  /// Position and width of a [MarkdownLayout.free] block. A null height means
  /// the block is as tall as its content.
  final PinRect? rect;

  /// Body text size in points (null = the default, 11). Headings, formulas
  /// and tables scale with it.
  final double? fontSize;

  static const defaultFontSize = 11.0;
  static const minFontSize = 4.0;
  static const maxFontSize = 96.0;

  double get effectiveFontSize => fontSize ?? defaultFontSize;

  @override
  String get type => typeName;

  @override
  int get version => currentVersion;

  static const _keys = {
    ...commonElementKeys,
    'layout',
    'source',
    'rect',
    'fontSize',
  };

  @override
  Json fieldsToJson() => {
    'layout': layout.name,
    'source': source,
    if (rect != null) 'rect': rect!.toJson(),
    if (fontSize != null) 'fontSize': fontSize,
  };

  factory fromJson(Json json) {
    final layout = MarkdownLayout.values.byName(json['layout']! as String);
    final rect = json['rect'] == null ? null : PinRect.fromJson(json['rect']);
    if ((layout == MarkdownLayout.free) != (rect != null)) {
      throw FormatException('Markdown layout ${layout.name} with rect $rect');
    }
    final fontSize = (json['fontSize'] as num?)?.toDouble();
    if (fontSize != null &&
        !(fontSize >= minFontSize && fontSize <= maxFontSize)) {
      throw FormatException('Markdown font size out of range: $fontSize');
    }
    return MarkdownElement(
      id: json['id']! as String,
      layout: layout,
      source: json['source']! as String,
      rect: rect,
      fontSize: fontSize,
      extra: extraFields(json, _keys),
    );
  }

  /// Only a free block: the page's text follows the page.
  @override
  bool get isPlaced => rect != null;

  @override
  Rect boundsWith(double contentHeight) => switch (rect) {
    null => Rect.zero,
    final r => Rect.fromLTWH(r.x, r.y, r.width, r.height ?? contentHeight),
  };

  @override
  List<Offset> lassoPoints(double contentHeight) =>
      pointsInside(boundsWith(contentHeight));

  @override
  bool hits(Offset point, double slack, double contentHeight) =>
      boundsWith(contentHeight).inflate(slack).contains(point);

  /// Past the limits of the font the lines would break elsewhere.
  @override
  double allowedScale(double scale) => scale.clamp(
    minFontSize / effectiveFontSize,
    maxFontSize / effectiveFontSize,
  );

  @override
  MarkdownElement transformed(PlacedTransform transform) => copyWith(
    rect: rect?.transformed(transform),
    fontSize: transform.scale == 1
        ? null
        : (effectiveFontSize * transform.scale)
              .clamp(minFontSize, maxFontSize)
              .toDouble(),
  );

  /// A copy with some fields changed (the id stays).
  MarkdownElement copyWith({String? source, PinRect? rect, double? fontSize}) =>
      MarkdownElement(
        id: id,
        layout: layout,
        source: source ?? this.source,
        rect: rect ?? this.rect,
        fontSize: fontSize ?? this.fontSize,
        extra: extra,
      );
}
