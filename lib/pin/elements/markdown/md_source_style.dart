import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/elements/markdown/md_parser.dart';
import 'package:saber/pin/elements/markdown/md_view.dart';

/// The text controller of the block being written: shows its Markdown
/// source styled like the formatted text (heading sizes, bold, italic…),
/// with the syntax markers in light grey. The spans cover the text exactly,
/// character by character, as an editable text requires.
class MarkdownSourceController extends TextEditingController {
  new({super.text});

  static const markerColor = Color(0xffa8a8a8);

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final source = text;
    const base = MdTypography.base;
    if (source.isEmpty) return const TextSpan(style: base, text: '');
    // Moving the caret or selecting does not change the colors.
    if (source == _coloredText) return _colored!;
    final styles = List<TextStyle?>.filled(source.length, null);

    void paint(MdRange r, TextStyle s) {
      for (var i = r.start; i < r.end && i < source.length; i++) {
        styles[i] = s;
      }
    }

    final document = MdDocument.parse(source);
    final marker = base.copyWith(color: markerColor);
    for (final block in document.blocks) {
      var blockStyle = base;
      switch (block.kind) {
        case MdBlockKind.heading:
          blockStyle = base.copyWith(
            fontSize: MdTypography.headings[block.level - 1],
            fontWeight: block.level <= 3 ? FontWeight.w600 : FontWeight.w500,
            height: 1.25,
          );
        case MdBlockKind.quote:
          blockStyle = base.copyWith(color: MdTypography.muted);
        case MdBlockKind.code || MdBlockKind.math:
          paint(
            block.range,
            base.copyWith(
              fontFamily: MdTypography.monoFamily,
              fontSize: 9.5,
              color: block.kind == MdBlockKind.math
                  ? MdTypography.accent
                  : MdTypography.ink,
            ),
          );
          continue;
        case MdBlockKind.callout:
          final callout = MdCallouts.of(block.calloutType, block.calloutColor);
          paint(block.range, base);
          final title = block.title!;
          paint((start: block.range.start, end: title.start), marker);
          paint(
            title,
            base.copyWith(fontWeight: FontWeight.w600, color: callout.color),
          );
          for (final line in block.lines) {
            if (line.marker != null) paint(line.marker!, marker);
            _inline(document, line.content, base, marker, paint);
          }
          continue;
        case MdBlockKind.rule:
          paint(block.range, marker);
          continue;
        case MdBlockKind.table:
          paint(block.range, base);
          for (var i = block.range.start; i < block.range.end; i++) {
            if (source[i] == '|' ||
                source[i] == '-' && _onSeparator(source, i)) {
              styles[i] = marker;
            }
          }
          for (final row in block.rows) {
            for (final cell in row) {
              _inline(document, cell, base, marker, paint);
            }
          }
          continue;
        case MdBlockKind.list:
          for (final item in block.items) {
            paint(
              item.line.marker!,
              marker.copyWith(fontWeight: FontWeight.w600),
            );
            _inline(document, item.line.content, base, marker, paint);
          }
          continue;
        case MdBlockKind.paragraph:
          break;
      }
      paint(block.range, blockStyle);
      for (final line in block.lines) {
        if (line.marker != null) {
          paint(line.marker!, blockStyle.copyWith(color: markerColor));
        }
        _inline(document, line.content, blockStyle, marker, paint);
      }
    }

    // Consecutive characters with the same style become one span.
    final spans = <TextSpan>[];
    var start = 0;
    for (var i = 1; i <= source.length; i++) {
      if (i == source.length || !identical(styles[i], styles[start])) {
        spans.add(
          TextSpan(text: source.substring(start, i), style: styles[start]),
        );
        start = i;
      }
    }
    _coloredText = source;
    return _colored = TextSpan(style: base, children: spans);
  }

  String? _coloredText;
  TextSpan? _colored;

  static bool _onSeparator(String source, int i) {
    final lineStart = i == 0 ? 0 : source.lastIndexOf('\n', i - 1) + 1;
    var lineEnd = source.indexOf('\n', i);
    if (lineEnd == -1) lineEnd = source.length;
    return RegExp(r'^[\s|:\-]+$')
        .hasMatch(source.substring(lineStart, lineEnd));
  }

  static void _inline(
    MdDocument document,
    MdRange range,
    TextStyle blockStyle,
    TextStyle marker,
    void Function(MdRange, TextStyle) paint,
  ) {
    for (final run in document.inline(range)) {
      if (run.marker) {
        paint(
          run.range,
          marker.copyWith(
            fontSize: blockStyle.fontSize,
            height: blockStyle.height,
          ),
        );
      } else if (run.math) {
        paint(
          run.range,
          blockStyle.copyWith(
            fontFamily: MdTypography.monoFamily,
            color: MdTypography.accent,
          ),
        );
      } else {
        paint(run.range, MarkdownBlockView.styleFor(run.styles, blockStyle));
      }
    }
  }
}
