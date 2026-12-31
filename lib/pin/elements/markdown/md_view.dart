import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/markdown/md_parser.dart';
import 'package:saber/pin/model/geometry.dart';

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

  /// The margins of a page this wide: smaller on a small sheet, where the
  /// full ones would leave no room to write.
  static double marginOf(double pageWidth) =>
      (20 + (pageWidth - 200) * 0.18).clamp(15, pageMargin).toDouble();

  /// Above and below the text: as at the sides, but on a low sheet less, so
  /// that there is always room for a line. Never under the sticky side of a
  /// post-it.
  static double topMarginOf(PageSize page) =>
      min(marginOf(page.width), max(15, page.height * 0.14));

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

  static TextStyle headingStyle(int level) => base.copyWith(
    fontSize: headings[level - 1],
    fontWeight: level <= 3 ? FontWeight.w600 : FontWeight.w500,
    height: 1.25,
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

  void _clear() {
    _entries.clear();
    _copies.clear();
  }

  /// Copy buttons of code blocks: where they are and what they copy.
  final _copies = <({GlobalKey key, String text})>[];

  /// The code a copy button under [global] copies, or null.
  String? copyTextAt(Offset global) {
    for (final copy in _copies) {
      final box = copy.key.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final local = box.globalToLocal(global);
      if ((Offset.zero & box.size).inflate(2).contains(local)) return copy.text;
    }
    return null;
  }

  /// The top of the line holding source position [offset], in the view's
  /// own units (points at the default text size), or null if it is not
  /// laid out or not shown here (e.g. in the block being written).
  double? topOf(int offset) {
    final root = rootKey.currentContext?.findRenderObject() as RenderBox?;
    if (root == null || !root.attached || !root.hasSize) return null;
    for (final entry in _entries) {
      if (offset > entry.block.end) continue;
      final box = entry.key.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      var local = Offset.zero;
      final map = entry.map;
      if (map != null &&
          box is RenderParagraph &&
          offset >= entry.block.start) {
        var shown = -1;
        for (final segment in map) {
          if (offset < segment.source) {
            shown = segment.shown;
            break;
          }
          if (offset <= segment.source + segment.length) {
            shown = segment.shown + (offset - segment.source);
            break;
          }
        }
        if (shown < 0) continue; // past this text: a later entry
        local = box.getOffsetForCaret(TextPosition(offset: shown), Rect.zero);
      }
      return root.globalToLocal(box.localToGlobal(local)).dy;
    }
    return null;
  }

  /// The view's height in its own units (points at the default text size),
  /// or null if not laid out.
  double? get height {
    final box = rootKey.currentContext?.findRenderObject() as RenderBox?;
    return box != null && box.attached && box.hasSize ? box.size.height : null;
  }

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

  /// The height of an empty line, in points at the default text size.
  static const lineHeight = MdTypography.body * MdTypography.lineHeight;

  @override
  Widget build(BuildContext context) {
    hitMap?._clear();
    final active = this.active;
    final children = <Widget>[];
    var editorPlaced = false;
    void placeEditor() {
      if (active == null || editorPlaced) return;
      children.add(active.editor);
      editorPlaced = true;
    }

    // Blocks and the blank lines that show as space, in source order.
    final items = <(MdRange, MdBlock?)>[
      for (final block in document.blocks) (block.range, block),
      for (final line in document.blankLines) (line, null),
    ]..sort((a, b) => a.$1.start.compareTo(b.$1.start));
    var blockIndex = 0;
    var blankIndex = 0;
    for (final (range, block) in items) {
      final index = block == null ? -1 : blockIndex++;
      if (active != null) {
        final writing = active.range;
        final overlaps = block == null
            ? range.start >= writing.start && range.start <= writing.end
            : range.end >= writing.start && range.start <= writing.end;
        if (overlaps) {
          placeEditor(); // this is where the caret is
          continue;
        }
        if (range.start > writing.end) placeEditor();
      }
      if (block == null) {
        // An empty line the writer left: space, clickable to write there.
        // Keyed by order, not offset: typing does not make new keys.
        final key = hitMap?._key(-1, blankIndex++);
        if (key != null)
          hitMap!._add(key, (start: range.start, end: range.start));
        children.add(SizedBox(key: key, height: lineHeight));
        continue;
      }
      children.add(
        Padding(
          padding: EdgeInsets.only(
            top: children.isEmpty ? 0 : spaceBefore(block),
          ),
          child: MarkdownBlockView(
            document: document,
            block: block,
            index: index,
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

  /// Lines follow each other like on a notebook page: no hidden space
  /// between blocks (an empty line is a line), just a little air above a
  /// heading and around boxes.
  static double spaceBefore(MdBlock block) => switch (block.kind) {
    MdBlockKind.heading => 3,
    MdBlockKind.code ||
    MdBlockKind.math ||
    MdBlockKind.callout ||
    MdBlockKind.table => 2,
    _ => 0,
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
          // Every line break is kept (as in Obsidian with strict line
          // breaks off): what you type is what you see.
          spans.add(const TextSpan(text: '\n'));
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
      MdBlockKind.heading => text([
        block.lines.single.content,
      ], MdTypography.headingStyle(block.level)),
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
      MdBlockKind.code => _code(box),
      MdBlockKind.math => box(
        Center(
          child: _math(
            block.lines.map((l) => document.text(l.content)).join('\n').trim(),
            display: true,
          ),
        ),
      ),
      MdBlockKind.table => _table(text),
      MdBlockKind.callout => _callout(box),
      MdBlockKind.rule => box(
        const Divider(height: 12, thickness: 1, color: MdTypography.rule),
      ),
    };
  }

  Widget _code(Widget Function(Widget) box) {
    final code = block.lines.map((l) => document.text(l.content)).join('\n');
    final copyKey = hitMap?._key(index, 1000);
    if (copyKey != null) hitMap!._copies.add((key: copyKey, text: code));
    return box(
      Container(
        padding: const EdgeInsets.fromLTRB(8, 8, 28, 8),
        decoration: BoxDecoration(
          color: MdTypography.codeBackground,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Text(
              code,
              style: MdTypography.base.copyWith(
                fontFamily: MdTypography.monoFamily,
                fontSize: 9.5,
                height: 1.35,
              ),
            ),
            // Copy button (a click on it copies the code, with any tool).
            Positioned(
              top: -4,
              right: -24,
              child: Container(
                key: copyKey,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: const Color(0xffe4e4e4),
                  borderRadius: BorderRadius.circular(3),
                ),
                child: const Icon(
                  Icons.content_copy,
                  size: 10,
                  color: MdTypography.muted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _callout(Widget Function(Widget) box) {
    final style = MdCallouts.of(block.calloutType, block.calloutColor);
    final title = block.title == null ? '' : document.text(block.title!).trim();
    final inner = MdDocument.parse(
      block.lines.map((l) => document.text(l.content)).join('\n'),
    );
    return box(
      Container(
        decoration: BoxDecoration(
          color: style.color.withValues(alpha: 0.10),
          border: Border(left: BorderSide(color: style.color, width: 3)),
          borderRadius: BorderRadius.circular(3),
        ),
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(style.icon, size: 12, color: style.color),
                const SizedBox(width: 5),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: style.name,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: style.color,
                          ),
                        ),
                        if (title.isNotEmpty)
                          TextSpan(
                            text: '  $title',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (inner.blocks.isNotEmpty) ...[
              const SizedBox(height: 4),
              MarkdownView(document: inner),
            ],
          ],
        ),
      ),
    );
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

/// Callout kinds ("blocchi colorati"): name, icon and color by type, with
/// Italian and Obsidian (English) names; `[!type|color]` picks the color.
abstract final class MdCallouts {
  static const colors = <String, Color>{
    'azzurro': Color(0xff0288d1),
    'blu': Color(0xff1e5bb8),
    'verde': Color(0xff2e7d32),
    'rosso': Color(0xffc62828),
    'arancio': Color(0xffef6c00),
    'arancione': Color(0xffef6c00),
    'giallo': Color(0xffc49000),
    'viola': Color(0xff6a1b9a),
    'rosa': Color(0xffad1457),
    'grigio': Color(0xff616161),
    'blue': Color(0xff1e5bb8),
    'green': Color(0xff2e7d32),
    'red': Color(0xffc62828),
    'orange': Color(0xffef6c00),
    'yellow': Color(0xffc49000),
    'purple': Color(0xff6a1b9a),
    'gray': Color(0xff616161),
    'grey': Color(0xff616161),
  };

  /// The kinds offered by the Insert menu, in order.
  static const kinds =
      <(String type, String name, IconData icon, String color)>[
        ('teorema', 'Teorema', Icons.workspace_premium_outlined, 'blu'),
        ('definizione', 'Definizione', Icons.menu_book_outlined, 'verde'),
        ('esercizio', 'Esercizio', Icons.edit_outlined, 'arancio'),
        ('esempio', 'Esempio', Icons.lightbulb_outline, 'viola'),
        ('nota', 'Nota', Icons.info_outline, 'azzurro'),
        ('attenzione', 'Attenzione', Icons.warning_amber_outlined, 'rosso'),
        ('dimostrazione', 'Dimostrazione', Icons.done_all, 'grigio'),
      ];

  static const _aliases = <String, String>{
    'theorem': 'teorema',
    'lemma': 'teorema',
    'proposizione': 'teorema',
    'corollario': 'teorema',
    'definition': 'definizione',
    'def': 'definizione',
    'exercise': 'esercizio',
    'example': 'esempio',
    'note': 'nota',
    'info': 'nota',
    'tip': 'nota',
    'warning': 'attenzione',
    'danger': 'attenzione',
    'caution': 'attenzione',
    'proof': 'dimostrazione',
  };

  static ({String name, IconData icon, Color color}) of(
    String? type,
    String? color,
  ) {
    final raw = type ?? 'nota';
    final key = _aliases[raw] ?? raw;
    final kind = kinds.where((k) => k.$1 == key).firstOrNull;
    final name = switch (raw) {
      'lemma' => 'Lemma',
      'proposizione' => 'Proposizione',
      'corollario' => 'Corollario',
      _ =>
        kind?.$2 ??
            (raw.isEmpty ? 'Nota' : raw[0].toUpperCase() + raw.substring(1)),
    };
    return (
      name: name,
      icon: kind?.$3 ?? Icons.label_outline,
      color: colors[color] ?? colors[kind?.$4] ?? colors['grigio']!,
    );
  }
}
