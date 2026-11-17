import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/model/geometry.dart';

enum MarkdownLayout {
  /// The page's main text: page width minus margins, continues onto the
  /// following pages when it is too long.
  flow,

  /// A block placed anywhere, on the sheet or on the desk around it.
  free,
}

/// A block of Markdown (with `$…$` math). The source is stored as plain text.
final class MarkdownElement extends PinElement {
  const new({
    required super.id,
    required this.layout,
    required this.source,
    this.rect,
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

  @override
  String get type => typeName;

  @override
  int get version => currentVersion;

  static const _keys = {...commonElementKeys, 'layout', 'source', 'rect'};

  @override
  Json fieldsToJson() => {
    'layout': layout.name,
    'source': source,
    if (rect != null) 'rect': rect!.toJson(),
  };

  factory fromJson(Json json) {
    final layout = MarkdownLayout.values.byName(json['layout']! as String);
    final rect = json['rect'] == null ? null : PinRect.fromJson(json['rect']);
    if ((layout == MarkdownLayout.free) != (rect != null)) {
      throw FormatException('Markdown layout ${layout.name} with rect $rect');
    }
    return MarkdownElement(
      id: json['id']! as String,
      layout: layout,
      source: json['source']! as String,
      rect: rect,
      extra: extraFields(json, _keys),
    );
  }
}
