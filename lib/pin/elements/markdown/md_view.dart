import 'package:flutter_math_fork/flutter_math.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/markdown/md_parser.dart';

final _documents = Expando<MdDocument>('markdown document');

/// The parsed source of [element], computed once per element (elements are
/// immutable: an edit makes a new one).
MdDocument markdownDocumentOf(MarkdownElement element) =>
    _documents[element] ??= MdDocument.parse(element.source);

/// Pin's page typography, in points (decided by Pin: the same on every
/// device and in the export). The paper is white, also in dark mode.
abstract final class MdTypography {
  static const fontFamily = 'AtkinsonHyperlegibleNext';
  static const monoFamily = 'FiraMono';
  static const body = 11.0;
  static const lineHeight = 1.4;
  static const headings = [22.0, 18.0, 15.0, 13.0, 12.0, 11.0];

  /// Margins of `flow` text on the page.
  static const pageMargin = 56.0;

  static const ink = Color(0xff1f1f1f);
  static const muted = Color(0xff6b6b6b);
  static const accent = Color(0xff1e5bb8);
  static const codeBackground = Color(0xfff2f2f2);
  static const highlight = Color(0x66ffeb3b);
  static const rule = Color(0xffd0d0d0);

  static const base = TextStyle(
    fontFamily: fontFamily,
    fontSize: body,
    height: lineHeight,
    color: ink,
  );
}

/// Markdown shown formatted, laid out in page points (1 point = 1 logical
/// pixel): the page view scales it with the zoom, so zooming never lays it
/// out again.
class MarkdownView extends StatelessWidget {
  const new({super.key, required this.document});

  final MdDocument document;

  @override
  Widget build(BuildContext context) => DefaultTextStyle(
    style: MdTypography.base,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, block) in document.blocks.indexed)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : _spaceBefore(block)),
            child: MarkdownBlockView(document: document, block: block),
          ),
      ],
    ),
  );

  static double _spaceBefore(MdBlock block) => switch (block.kind) {
    MdBlockKind.heading => block.level <= 2 ? 14 : 10,
    _ => 7,
  };
}

/// One block, formatted.
class MarkdownBlockView extends StatelessWidget {
  const new({super.key, required this.document, required this.block});

  final MdDocument document;
  final MdBlock block;

  @override
  Widget build(BuildContext context) => switch (block.kind) {
    MdBlockKind.heading => _rich(
      block.lines.single.content,
      MdTypography.base.copyWith(
        fontSize: MdTypography.headings[block.level - 1],
        fontWeight: block.level <= 3 ? FontWeight.w600 : FontWeight.w500,
        height: 1.25,
      ),
    ),
    MdBlockKind.paragraph => _lines(block.lines, MdTypography.base),
    MdBlockKind.quote => Container(
      padding: const EdgeInsets.only(left: 10),
      decoration: const BoxDecoration(
        border: Border(left: BorderSide(color: MdTypography.rule, width: 3)),
      ),
      child: _lines(
        block.lines,
        MdTypography.base.copyWith(color: MdTypography.muted),
      ),
    ),
    MdBlockKind.list => _list(),
    MdBlockKind.code => Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: MdTypography.codeBackground,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        block.lines.map((l) => document.text(l.content)).join('\n'),
        style: MdTypography.base.copyWith(
          fontFamily: MdTypography.monoFamily,
          fontSize: 9.5,
          height: 1.35,
        ),
      ),
    ),
    MdBlockKind.math => Center(
      child: _math(
        block.lines.map((l) => document.text(l.content)).join('\n').trim(),
        display: true,
      ),
    ),
    MdBlockKind.table => _table(),
    MdBlockKind.rule => const Divider(
      height: 12,
      thickness: 1,
      color: MdTypography.rule,
    ),
  };

  /// Lines of a paragraph or quote: one text, soft line breaks as spaces
  /// (as in Markdown), so the text wraps to the width.
  Widget _lines(List<MdLine> lines, TextStyle style) {
    final spans = <InlineSpan>[];
    for (final (i, line) in lines.indexed) {
      if (i > 0) spans.add(const TextSpan(text: ' '));
      spans.addAll(_spans(line.content, style));
    }
    return Text.rich(TextSpan(style: style, children: spans));
  }

  Widget _rich(MdRange range, TextStyle style) =>
      Text.rich(TextSpan(style: style, children: _spans(range, style)));

  List<InlineSpan> _spans(MdRange range, TextStyle style) => [
    for (final run in document.inline(range))
      if (!run.marker)
        if (run.math)
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _math(document.text(run.range), fontSize: style.fontSize),
          )
        else
          TextSpan(
            text: document.text(run.range),
            style: _style(run.styles, style),
          ),
  ];

  static TextStyle _style(Set<MdStyle> styles, TextStyle base) {
    var style = base;
    if (styles.contains(MdStyle.bold)) {
      style = style.copyWith(fontWeight: FontWeight.w600);
    }
    if (styles.contains(MdStyle.italic)) {
      style = style.copyWith(fontStyle: FontStyle.italic);
    }
    final decorations = [
      if (styles.contains(MdStyle.strike)) TextDecoration.lineThrough,
      if (styles.contains(MdStyle.link)) TextDecoration.underline,
    ];
    if (decorations.isNotEmpty) {
      style = style.copyWith(decoration: TextDecoration.combine(decorations));
    }
    if (styles.contains(MdStyle.highlight)) {
      style = style.copyWith(backgroundColor: MdTypography.highlight);
    }
    if (styles.contains(MdStyle.code)) {
      style = style.copyWith(
        fontFamily: MdTypography.monoFamily,
        fontSize: (style.fontSize ?? MdTypography.body) * 0.9,
        backgroundColor: MdTypography.codeBackground,
      );
    }
    if (styles.contains(MdStyle.link) ||
        styles.contains(MdStyle.wikiLink) ||
        styles.contains(MdStyle.tag)) {
      style = style.copyWith(color: MdTypography.accent);
    }
    return style;
  }

  /// A formula; invalid TeX shows its source in red instead of failing.
  static Widget _math(String tex, {bool display = false, double? fontSize}) =>
      Math.tex(
        tex,
        mathStyle: display ? MathStyle.display : MathStyle.text,
        textStyle: TextStyle(
          fontSize: (fontSize ?? MdTypography.body) * (display ? 1.1 : 1),
          color: MdTypography.ink,
        ),
        onErrorFallback: (error) => Text(
          tex,
          style: MdTypography.base.copyWith(
            fontFamily: MdTypography.monoFamily,
            color: const Color(0xffc62828),
            fontSize: fontSize ?? MdTypography.body,
          ),
        ),
      );

  Widget _list() {
    var number = 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final item in block.items)
          Padding(
            padding: EdgeInsets.only(left: 16.0 * item.indent, top: 1),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 18,
                  child: switch (item) {
                    MdListItem(task: final bool done) => Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Icon(
                        done ? Icons.check_box : Icons.check_box_outline_blank,
                        size: 11,
                        color: done ? MdTypography.accent : MdTypography.muted,
                      ),
                    ),
                    MdListItem(ordered: true) => Text(
                      '${item.number ?? ++number}.',
                      style: MdTypography.base,
                    ),
                    _ => const Text('•', style: MdTypography.base),
                  },
                ),
                Expanded(
                  child: _rich(
                    item.line.content,
                    item.task ?? false
                        ? MdTypography.base.copyWith(
                            color: MdTypography.muted,
                            decoration: TextDecoration.lineThrough,
                          )
                        : MdTypography.base,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _table() => Table(
    defaultColumnWidth: const IntrinsicColumnWidth(),
    border: TableBorder.all(color: MdTypography.rule, width: 0.75),
    children: [
      for (final (r, row) in block.rows.indexed)
        TableRow(
          decoration: r == 0
              ? const BoxDecoration(color: MdTypography.codeBackground)
              : null,
          children: [
            for (var c = 0; c < block.rows.first.length; c++)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: c < row.length
                    ? _rich(
                        _trimmed(row[c]),
                        r == 0
                            ? MdTypography.base.copyWith(
                                fontWeight: FontWeight.w600,
                              )
                            : MdTypography.base,
                      )
                    : const SizedBox.shrink(),
              ),
          ],
        ),
    ],
  );

  MdRange _trimmed(MdRange range) {
    var start = range.start, end = range.end;
    final s = document.source;
    while (start < end && s[start].trim().isEmpty) {
      start++;
    }
    while (end > start && s[end - 1].trim().isEmpty) {
      end--;
    }
    return (start: start, end: end);
  }
}
