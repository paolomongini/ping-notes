import 'package:flutter/rendering.dart';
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

  /// Width of a new free block.
  static const freeWidth = 240.0;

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

/// A piece of shown text and where it comes from in the source.
typedef _Segment = ({int shown, int source, int length});

/// Where each shown piece of a [MarkdownView] comes from in the source, to
/// turn a click on formatted text (where the syntax is hidden) into a
/// position in the source.
class MdHitMap {
  /// The whole view, for "is this point on the text?".
  final rootKey = GlobalKey(debugLabel: 'markdown');

  final _keys = <(int, int), GlobalKey>{};
  final _entries = <({GlobalKey key, MdRange block, List<_Segment>? map})>[];

  /// Stable keys, so rebuilding (e.g. zooming) does not remount the text.
  GlobalKey _key(int block, int part) =>
      _keys[(block, part)] ??= GlobalKey(debugLabel: 'md $block.$part');

  void _clear() => _entries.clear();

  void _add(GlobalKey key, MdRange block, [List<_Segment>? map]) =>
      _entries.add((key: key, block: block, map: map));

  /// Whether [global] (screen position) is on the view, with [slack] pixels.
  bool contains(Offset global, {double slack = 0}) {
    final box = rootKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return false;
    final local = box.globalToLocal(global);
    // The view is laid out in points and scaled: slack in points.
    final scale =
        box.localToGlobal(const Offset(1, 0)).dx -
        box.localToGlobal(Offset.zero).dx;
    return (Offset.zero & box.size)
        .inflate(scale > 0 ? slack / scale : slack)
        .contains(local);
  }

  /// The source position under (or nearest to) [global].
  int? sourceOffsetAt(Offset global) {
    ({GlobalKey key, MdRange block, List<_Segment>? map})? best;
    var bestDistance = double.infinity;
    Offset? bestLocal;
    for (final entry in _entries) {
      final box = entry.key.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final local = box.globalToLocal(global);
      final rect = Offset.zero & box.size;
      final dy = local.dy < rect.top
          ? rect.top - local.dy
          : (local.dy > rect.bottom ? local.dy - rect.bottom : 0.0);
      final dx = local.dx < rect.left
          ? rect.left - local.dx
          : (local.dx > rect.right ? local.dx - rect.right : 0.0);
      final distance = dy * 1000 + dx; // rows first, then columns
      if (distance < bestDistance) {
        best = entry;
        bestDistance = distance;
        bestLocal = local;
      }
    }
    if (best == null) return null;
    final box = best.key.currentContext!.findRenderObject()!;
    final map = best.map;
    if (map == null || box is! RenderParagraph) return best.block.end;
    final local = Offset(
      bestLocal!.dx.clamp(0, box.size.width),
      bestLocal.dy.clamp(0, box.size.height - 1),
    );
    final shown = box.getPositionForOffset(local).offset;
    for (final segment in map.reversed) {
      if (shown >= segment.shown) {
        return segment.source +
            (shown - segment.shown).clamp(0, segment.length);
      }
    }
    return map.isEmpty ? best.block.start : map.first.source;
  }
}

/// Markdown shown formatted, laid out in page points (1 point = 1 logical
/// pixel): the page view scales it with the zoom, so zooming never lays it
/// out again.
///
/// While a block is being written, [active] replaces the blocks in its
/// range with the editor.
class MarkdownView extends StatelessWidget {
  const new({super.key, required this.document, this.hitMap, this.active});

  final MdDocument document;
  final MdHitMap? hitMap;
  final ({MdRange range, Widget editor})? active;

  @override
  Widget build(BuildContext context) {
    hitMap?._clear();
    final active = this.active;
    final children = <Widget>[];
    var editorPlaced = false;
    void placeEditor() {
      if (active == null || editorPlaced) return;
      if (children.isNotEmpty) children.add(const SizedBox(height: 7));
      children.add(active.editor);
      editorPlaced = true;
    }

    for (final (i, block) in document.blocks.indexed) {
      if (active != null) {
        final range = active.range;
        if (block.range.end >= range.start && block.range.start <= range.end) {
          placeEditor(); // this block is being written
          continue;
        }
        if (block.range.start > range.end) placeEditor();
      }
      children.add(
        Padding(
          padding: EdgeInsets.only(
            top: children.isEmpty ? 0 : _spaceBefore(block),
          ),
          child: MarkdownBlockView(
            document: document,
            block: block,
            index: i,
            hitMap: hitMap,
          ),
        ),
      );
    }
    placeEditor();
    return MediaQuery.withNoTextScaling(
      child: DefaultTextStyle(
        style: MdTypography.base,
        child: Column(
          key: hitMap?.rootKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      ),
    );
  }

  static double _spaceBefore(MdBlock block) => switch (block.kind) {
    MdBlockKind.heading => block.level <= 2 ? 14 : 10,
    _ => 7,
  };
}

/// One block, formatted.
class MarkdownBlockView extends StatelessWidget {
  const new({
    super.key,
    required this.document,
    required this.block,
    this.index = 0,
    this.hitMap,
  });

  final MdDocument document;
  final MdBlock block;

  /// The block's position in the document (for stable hit-map keys).
  final int index;
  final MdHitMap? hitMap;

  @override
  Widget build(BuildContext context) {
    var part = 0;
    GlobalKey? key() => hitMap?._key(index, part++);

    Widget text(List<MdRange> lines, TextStyle style) {
      final spans = <InlineSpan>[];
      final map = <_Segment>[];
      var shown = 0;
      for (final (i, line) in lines.indexed) {
        if (i > 0) {
          // A soft line break shows as a space.
          spans.add(const TextSpan(text: ' '));
          map.add((shown: shown, source: lines[i - 1].end, length: 0));
          shown++;
        }
        for (final run in document.inline(line)) {
          if (run.marker) continue;
          if (run.math) {
            spans.add(
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: _math(
                  document.text(run.range),
                  fontSize: style.fontSize,
                ),
              ),
            );
            map.add((shown: shown, source: run.range.start, length: 0));
            shown++;
          } else {
            final t = document.text(run.range);
            spans.add(TextSpan(text: t, style: styleFor(run.styles, style)));
            map.add((shown: shown, source: run.range.start, length: t.length));
            shown += t.length;
          }
        }
      }
      final k = key();
      if (k != null) hitMap!._add(k, block.range, map);
      return Text.rich(
        TextSpan(style: style, children: spans),
        key: k,
      );
    }

    Widget box(Widget child) {
      final k = key();
      if (k != null) hitMap!._add(k, block.range);
      return KeyedSubtree(key: k, child: child);
    }

    return switch (block.kind) {
      MdBlockKind.heading => text(
        [block.lines.single.content],
        MdTypography.base.copyWith(
          fontSize: MdTypography.headings[block.level - 1],
          fontWeight: block.level <= 3 ? FontWeight.w600 : FontWeight.w500,
          height: 1.25,
        ),
      ),
      MdBlockKind.paragraph => text([
        for (final l in block.lines) l.content,
      ], MdTypography.base),
      MdBlockKind.quote => Container(
        padding: const EdgeInsets.only(left: 10),
        decoration: const BoxDecoration(
          border: Border(left: BorderSide(color: MdTypography.rule, width: 3)),
        ),
        child: text([
          for (final l in block.lines) l.content,
        ], MdTypography.base.copyWith(color: MdTypography.muted)),
      ),
      MdBlockKind.list => _list(text),
      MdBlockKind.code => box(
        Container(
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
      ),
      MdBlockKind.math => box(
        Center(
          child: _math(
            block.lines.map((l) => document.text(l.content)).join('\n').trim(),
            display: true,
          ),
        ),
      ),
      MdBlockKind.table => _table(text),
      MdBlockKind.rule => box(
        const Divider(height: 12, thickness: 1, color: MdTypography.rule),
      ),
    };
  }

  /// The text style of inline [styles] over [base] (also used by the source
  /// colorizer, so the block being written looks like the formatted one).
  static TextStyle styleFor(Set<MdStyle> styles, TextStyle base) {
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
  static Widget mathView(
    String tex, {
    bool display = false,
    double? fontSize,
  }) => _math(tex, display: display, fontSize: fontSize);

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

  Widget _list(Widget Function(List<MdRange>, TextStyle) text) {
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
                  child: text(
                    [item.line.content],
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

  Widget _table(Widget Function(List<MdRange>, TextStyle) text) => Table(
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
                    ? text(
                        [_trimmed(row[c])],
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
