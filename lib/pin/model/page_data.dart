import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/pin_id.dart';

/// What is drawn under the elements of a page.
sealed class PageBackground {
  const new({this.extra = const {}});

  /// Unknown fields, written back unchanged.
  final Json extra;

  Json toJson();

  /// A background this Pin does not recognise becomes an
  /// [UnknownBackground], kept as is.
  factory fromJson(Json json) {
    try {
      if (json.containsKey('pdf')) {
        final over = patternFrom(json['over']);
        return PdfBackground(
          asset: json['pdf']! as String,
          page: json['page']! as int,
          over: over,
          extra: extraFields(json, {
            ...PdfBackground._keys,
            if (over != null) 'over',
          }),
        );
      }
      if (json.containsKey('pattern')) {
        final color = json['color'] as String?;
        // One that cannot be read is kept as it is.
        final measures = {
          for (final key in PatternBackground._measures)
            if (json[key] case final num value when value.isFinite && value > 0)
              key: value.toDouble(),
        };
        return PatternBackground(
          pattern: json['pattern']! as String,
          color: color == null
              ? null
              : int.parse(color.substring(1), radix: 16),
          spacing: measures['spacing'],
          thickness: measures['thickness'],
          margin: measures['margin'],
          extra: extraFields(json, {
            ...PatternBackground._keys,
            ...measures.keys,
          }),
        );
      }
    } on Object {
      // Fall through: keep what we cannot read.
    }
    return UnknownBackground(json);
  }

  /// The paper written as [json]; null if there is none or it is not one.
  static PatternBackground? patternFrom(Object? json) {
    if (json is! Json) return null;
    final background = PageBackground.fromJson(json);
    return background is PatternBackground ? background : null;
  }
}

/// A background from a newer Pin (or one this Pin cannot read). Drawn as a
/// plain sheet; written back unchanged.
final class UnknownBackground extends PageBackground {
  new(Json json) : _json = Map.unmodifiable(json);

  final Json _json;

  @override
  Json toJson() => _json;
}

/// A plain sheet: lines, grid, dots, … (Saber's background pattern names).
final class PatternBackground extends PageBackground {
  const new({
    this.pattern = none,
    this.color,
    this.spacing,
    this.thickness,
    this.margin,
    super.extra,
  });

  static const none = 'none';
  static const _keys = {'pattern', 'color'};
  static const _measures = {'spacing', 'thickness', 'margin'};

  final String pattern;

  /// ARGB, or null for the theme's default paper color.
  final int? color;

  // In points; null for the usual one of [pattern].

  /// Between the lines or the dots.
  final double? spacing;

  /// Of the lines or the dots.
  final double? thickness;

  /// From the edge of the page to the margin line.
  final double? margin;

  /// The same sheet with the lines of [other].
  PatternBackground withLinesOf(PatternBackground other) => PatternBackground(
    pattern: other.pattern,
    color: color,
    spacing: other.spacing,
    thickness: other.thickness,
    margin: other.margin,
    extra: {...extra}..removeWhere((key, _) => _measures.contains(key)),
  );

  /// The same sheet in another color.
  PatternBackground withColor(int color) => PatternBackground(
    pattern: pattern,
    color: color,
    spacing: spacing,
    thickness: thickness,
    margin: margin,
    extra: extra,
  );

  @override
  Json toJson() => {
    ...extra,
    'pattern': pattern,
    'spacing': ?spacing,
    'thickness': ?thickness,
    'margin': ?margin,
    'color': color == null
        ? null
        : '#${color!.toRadixString(16).padLeft(8, '0')}',
  };

  @override
  bool operator ==(Object other) =>
      other is PatternBackground &&
      other.pattern == pattern &&
      other.color == color &&
      other.spacing == spacing &&
      other.thickness == thickness &&
      other.margin == margin;

  @override
  int get hashCode => Object.hash(pattern, color, spacing, thickness, margin);
}

/// A page of a PDF stored in `assets/`, drawn as vectors.
final class PdfBackground extends PageBackground {
  const new({required this.asset, required this.page, this.over, super.extra});

  static const _keys = {'pdf', 'page'};

  /// Asset file name, `<sha256>.pdf`.
  final String asset;

  /// Zero-based page number in the PDF.
  final int page;

  /// Lines drawn over the PDF, under the ink; its color does not count.
  final PatternBackground? over;

  PdfBackground withOver(PatternBackground? over) => PdfBackground(
    asset: asset,
    page: page,
    over: over,
    extra: {...extra}..remove('over'),
  );

  @override
  Json toJson() => {
    ...extra,
    'pdf': asset,
    'page': page,
    'over': ?over?.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is PdfBackground &&
      other.asset == asset &&
      other.page == page &&
      other.over == over;

  @override
  int get hashCode => Object.hash(asset, page, over);
}

/// The content of one page, as stored in `pages/<id>.<hash>.json`.
///
/// Immutable: a change produces a new [PageData], which is written to a new
/// file because its [contentHash] differs.
final class PageData {
  new({
    required this.id,
    required this.size,
    this.background = const PatternBackground(),
    List<PinElement> elements = const [],
    this.flowContinuation,
    this.extra = const {},
  }) : elements = List.unmodifiable(elements);

  final String id;
  final PageSize size;
  final PageBackground background;
  final List<PinElement> elements;

  /// If set, this page continues the `flow` Markdown element with this id
  /// from a previous page (the text itself lives only in that element).
  final String? flowContinuation;

  /// Unknown fields, written back unchanged.
  final Json extra;

  static const _keys = {
    'id',
    'size',
    'background',
    'elements',
    'flowContinuation',
  };

  Json toJson() => {
    ...extra,
    'id': id,
    'size': size.toJson(),
    'background': background.toJson(),
    if (flowContinuation != null) 'flowContinuation': flowContinuation,
    'elements': [for (final element in elements) element.toJson()],
  };

  factory fromJson(Json json, ElementRegistry registry) => PageData(
    id: json['id']! as String,
    size: PageSize.fromJson(json['size']),
    background: PageBackground.fromJson(json['background']! as Json),
    elements: [
      for (final element in json['elements']! as List)
        registry.decode(element as Json),
    ],
    flowContinuation: json['flowContinuation'] as String?,
    extra: extraFields(json, _keys),
  );

  /// The exact bytes written to disk. Computed once: the page is immutable.
  late final List<int> _encoded = utf8.encode(jsonEncode(toJson()));

  List<int> encode() => _encoded;

  factory decode(List<int> bytes, ElementRegistry registry) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Json) throw const FormatException('Page is not an object');
    return PageData.fromJson(json, registry);
  }

  /// First 16 hex digits of the SHA-256 of [encode]. Equal content gives an
  /// equal hash, so an unchanged page is never written twice.
  late final String contentHash = sha256
      .convert(_encoded)
      .toString()
      .substring(0, 16);

  String get fileName => '$id.$contentHash.json';

  /// A copy with a new page id and new element ids: from here on the two
  /// pages have separate lives (and merge separately when syncing).
  /// Elements of unknown types are copied too.
  PageData duplicate(ElementRegistry registry) => PageData(
    id: PinId.page(),
    size: size,
    background: background,
    elements: [
      for (final element in elements)
        registry.decode({...element.toJson(), 'id': PinId.element()}),
    ],
    extra: extra,
  );

  PageData copyWith({
    PageSize? size,
    PageBackground? background,
    List<PinElement>? elements,
  }) => PageData(
    id: id,
    size: size ?? this.size,
    background: background ?? this.background,
    elements: elements ?? this.elements,
    flowContinuation: flowContinuation,
    extra: extra,
  );
}
