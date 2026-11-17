import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/model/geometry.dart';

/// What is drawn under the elements of a page.
sealed class PageBackground {
  const new();

  Json toJson();

  factory fromJson(Json json) {
    if (json.containsKey('pdf')) {
      return PdfBackground(
        asset: json['pdf']! as String,
        page: json['page']! as int,
      );
    }
    final color = json['color'] as String?;
    return PatternBackground(
      pattern: json['pattern'] as String? ?? PatternBackground.none,
      color: color == null ? null : int.parse(color.substring(1), radix: 16),
    );
  }
}

/// A plain sheet: lines, grid, dots, … (Saber's background pattern names).
final class PatternBackground extends PageBackground {
  const new({this.pattern = none, this.color});

  static const none = 'none';

  final String pattern;

  /// ARGB, or null for the theme's default paper color.
  final int? color;

  @override
  Json toJson() => {
    'pattern': pattern,
    'color': color == null
        ? null
        : '#${color!.toRadixString(16).padLeft(8, '0')}',
  };

  @override
  bool operator ==(Object other) =>
      other is PatternBackground &&
      other.pattern == pattern &&
      other.color == color;

  @override
  int get hashCode => Object.hash(pattern, color);
}

/// A page of a PDF stored in `assets/`, drawn as vectors.
final class PdfBackground extends PageBackground {
  const new({required this.asset, required this.page});

  /// Asset file name, `<sha256>.pdf`.
  final String asset;

  /// Zero-based page number in the PDF.
  final int page;

  @override
  Json toJson() => {'pdf': asset, 'page': page};

  @override
  bool operator ==(Object other) =>
      other is PdfBackground && other.asset == asset && other.page == page;

  @override
  int get hashCode => Object.hash(asset, page);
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

  /// The exact bytes written to disk.
  List<int> encode() => utf8.encode(jsonEncode(toJson()));

  factory decode(List<int> bytes, ElementRegistry registry) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Json) throw const FormatException('Page is not an object');
    return PageData.fromJson(json, registry);
  }

  /// First 16 hex digits of the SHA-256 of [encode]. Equal content gives an
  /// equal hash, so an unchanged page is never written twice.
  String get contentHash =>
      sha256.convert(encode()).toString().substring(0, 16);

  String get fileName => '$id.$contentHash.json';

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
