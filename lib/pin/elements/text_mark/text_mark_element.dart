import 'dart:typed_data';
import 'dart:ui';

import 'package:saber/pin/elements/ink_element.dart';
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/elements/stroke/stroke_element.dart';
import 'package:saber/pin/text/page_text.dart';

enum TextMarkStyle {
  highlight,
  underline,
  strike;

  static TextMarkStyle parse(Object? name) => values.firstWhere(
    (style) => style.name == name,
    orElse: () => throw FormatException('Unknown text mark style: $name'),
  );
}

/// Where a text mark's text is in the PDF: characters `[start, end)` of
/// pdfium's text of [page] of [pdf]. For exporting as PDF annotations and
/// recomputing [TextMarkElement.rects].
final class TextMarkSource {
  const new({
    required this.pdf,
    required this.page,
    required this.start,
    required this.end,
  });

  final String pdf;
  final int page;
  final int start;
  final int end;

  Json toJson() => {'pdf': pdf, 'page': page, 'start': start, 'end': end};

  factory fromJson(Json json) => TextMarkSource(
    pdf: json['pdf']! as String,
    page: json['page']! as int,
    start: json['start']! as int,
    end: json['end']! as int,
  );
}

/// A highlight, underline or strike-through on PDF text: one straight,
/// even stroke per line, as tall as the line (see docs/pin/text-search.md).
final class TextMarkElement extends PinElement implements InkElement {
  new({
    required super.id,
    required this.style,
    required this.color,
    required List<Rect> rects,
    this.source,
    this.text = '',
    super.extra,
  }) : rects = List.unmodifiable(rects);

  static const typeName = 'textMark';
  static const currentVersion = 1;

  final TextMarkStyle style;

  /// ARGB color (a highlight keeps the highlighter's transparency).
  final int color;

  /// One box per line, in page points.
  final List<Rect> rects;

  final TextMarkSource? source;

  /// The marked text, for search and export.
  final String text;

  @override
  String get type => typeName;

  @override
  int get version => currentVersion;

  static const _keys = {
    ...commonElementKeys,
    'style',
    'color',
    'rects',
    'source',
    'text',
  };

  @override
  Json fieldsToJson() => {
    'style': style.name,
    'color': colorToJson(color),
    'rects': [
      for (final r in rects) [r.left, r.top, r.right, r.bottom],
    ],
    if (source != null) 'source': source!.toJson(),
    if (text.isNotEmpty) 'text': text,
  };

  factory fromJson(Json json) {
    final rects = [
      for (final r in json['rects']! as List<Object?>)
        switch (r) {
          [final num l, final num t, final num r, final num b]
              when l <= r && t <= b =>
            Rect.fromLTRB(
              l.toDouble(),
              t.toDouble(),
              r.toDouble(),
              b.toDouble(),
            ),
          _ => throw FormatException('Invalid text mark box: $r'),
        },
    ];
    final source = json['source'];
    return TextMarkElement(
      id: json['id']! as String,
      style: TextMarkStyle.parse(json['style']),
      color: colorFromJson(json['color']),
      rects: rects,
      source: source == null ? null : TextMarkSource.fromJson(source as Json),
      text: json['text'] as String? ?? '',
      extra: extraFields(json, _keys),
    );
  }

  /// A mark on characters `[start, end)` of [text], the text of [page] of
  /// the PDF [pdf].
  factory fromText({
    required String id,
    required TextMarkStyle style,
    required int color,
    required PageText text,
    required int start,
    required int end,
    required String pdf,
    required int page,
  }) => TextMarkElement(
    id: id,
    style: style,
    color: color,
    rects: text.rectsFor(start, end),
    source: TextMarkSource(pdf: pdf, page: page, start: start, end: end),
    text: text.copyText(start, end),
  );

  TextMarkElement copyWith({TextMarkStyle? style, int? color}) =>
      TextMarkElement(
        id: id,
        style: style ?? this.style,
        color: color ?? this.color,
        rects: rects,
        source: source,
        text: text,
        extra: extra,
      );

  /// Whether [point] (page points) is on the mark, with [slack] around it.
  bool hits(Offset point, {double slack = 0}) =>
      rects.any((r) => r.inflate(slack).contains(point));

  @override
  late final List<StrokeElement> inkStrokes = [
    for (final (i, rect) in rects.indexed) _line(i, rect),
  ];

  /// Even pen: no pressure, no thinning, no tapering, round caps.
  static const _evenPen = {
    'thinning': 0.0,
    'smoothing': 0.0,
    'streamline': 0.0,
    'simulatePressure': false,
    'capStart': true,
    'capEnd': true,
  };

  StrokeElement _line(int index, Rect rect) {
    final height = rect.height;
    final (tool, size, y) = switch (style) {
      TextMarkStyle.highlight => ('Highlighter', height, rect.center.dy),
      TextMarkStyle.underline => (
        'Pencil',
        _thin(height),
        rect.bottom - _thin(height) / 2,
      ),
      TextMarkStyle.strike => ('Pencil', _thin(height), rect.center.dy),
    };
    // Round caps reach size/2 past the ends: keep them inside the box, unless
    // the box is narrower than the stroke (one character): then the line
    // spans the box and the caps stick out a little.
    final inset = rect.width > size ? size / 2 : 0.0;
    final left = rect.left + inset, right = rect.right - inset;
    final points = Float32List.fromList([
      for (var k = 0; k <= 4; k++) ...[
        left + (right - left) * k / 4,
        y,
        double.nan,
      ],
    ]);
    return StrokeElement(
      id: '$id/$index',
      tool: tool,
      color: color,
      size: size,
      pressure: false,
      pen: _evenPen,
      points: points,
    );
  }

  static double _thin(double lineHeight) {
    final size = lineHeight / 12;
    return size < 0.6 ? 0.6 : size;
  }
}
