import 'dart:math';
import 'dart:ui' as ui;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_parser.dart';
import 'package:ping_notes/pin/model/geometry.dart';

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

  /// Margins of `flow` text on the page: 1.27 cm, as Word's narrow ones.
  static const pageMargin = 36.0;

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
  static const selection = Color(0x401e5bb8);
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

/// How tall lines and blocks are. With squares, every line of text and
/// every block takes whole ones, so the text stays on squared paper.
/// Measures are in the units of [MarkdownView]: about points at the default
/// size, see [zoom].
@immutable
final class MdMetrics {
  /// For squares of [side] points under a text of the default size.
  factory onSquares(double side) {
    // Lines are laid out as a whole number of units, or each would be a bit
    // off and the last ones of a page far from their squares.
    final square = max(1, side.round()).toDouble();
    return MdMetrics._(square, square / side);
  }

  const new _(this.square, this.zoom);

  /// Heights of their own, as in a text that is not on squares.
  static const free = MdMetrics._(0, 1);

  /// The side of a square; 0 if there are none.
  final double square;

  /// The units in a point, for a text of the default size.
  final double zoom;

  bool get isFree => square == 0;

  /// The body of the text.
  double get body => MdTypography.body * zoom;

  /// A font of [size] needs this much of its size for a line.
  static const _room = 1.15;

  /// The line height of a font of [size]: the fewest squares it fits in, or
  /// [natural] times the size.
  double _lineOf(double size, double natural) => isFree
      ? size * natural
      : max(1, (size * _room / square - 1e-6).ceil()) * square;

  TextStyle _on(TextStyle style) {
    if (isFree) return style;
    final size = style.fontSize! * zoom;
    return style.copyWith(
      fontSize: size,
      height: _lineOf(size, style.height!) / size,
    );
  }

  /// The height of a line of the body, also of an empty one.
  double get line => _lineOf(body, MdTypography.lineHeight);

  TextStyle get base => _on(MdTypography.base);
  TextStyle heading(int level) => _on(MdTypography.headingStyle(level));
  TextStyle get code => _on(
    MdTypography.base.copyWith(
      fontFamily: MdTypography.monoFamily,
      fontSize: 9.5,
      height: 1.35,
    ),
  );

  /// The lowest whole number of squares [height] fits in. Texts say they are
  /// up to a point taller than they are: that does not take one more.
  double snap(double height) =>
      isFree ? height : max(0, ((height - 1) / square).ceil()) * square;

  /// Every line as tall as [style] says, whatever fonts are in it.
  StrutStyle? strut(TextStyle style) =>
      isFree ? null : StrutStyle.fromTextStyle(style, forceStrutHeight: true);

  static final _baselines = <(String?, FontWeight?, double, double), double>{};

  /// How far down a line of [style] its letters stand.
  double baselineOf(TextStyle style) {
    final key = (
      style.fontFamily,
      style.fontWeight,
      style.fontSize!,
      style.height!,
    );
    return _baselines[key] ??= () {
      final painter = TextPainter(
        text: TextSpan(text: 'x', style: style),
        strutStyle: strut(style),
        textDirection: TextDirection.ltr,
      )..layout();
      final baseline = painter.computeDistanceToActualBaseline(
        TextBaseline.alphabetic,
      );
      painter.dispose();
      return baseline;
    }();
  }

  /// How much lower than Flutter puts it a text of [style] is drawn, so
  /// that the letters stand just above the rule under their line, as when
  /// writing by hand. Only drawn there: it takes the same squares.
  double dropOf(TextStyle style) => isFree
      ? 0
      : style.fontSize! * style.height! - body * 0.08 - baselineOf(style);

  /// The most that a text goes down: a title does. Less than a line.
  double get mostDrop => dropOf(heading(1));

  /// [child], a text of [style], on its rule (see [dropOf]).
  Widget dropped(TextStyle style, Widget child) => isFree
      ? child
      : Transform.translate(offset: Offset(0, dropOf(style)), child: child);

  /// Lines follow each other like on a notebook page: no hidden space
  /// between blocks (an empty line is a line). Without squares, just a
  /// little air above a heading and around boxes.
  double spaceBefore(MdBlock block) => !isFree
      ? 0
      : switch (block.kind) {
          MdBlockKind.heading => 3,
          MdBlockKind.code ||
          MdBlockKind.math ||
          MdBlockKind.callout ||
          MdBlockKind.table => 2,
          _ => 0,
        };

  @override
  bool operator ==(Object other) =>
      other is MdMetrics && other.square == square && other.zoom == zoom;

  @override
  int get hashCode => Object.hash(square, zoom);
}

/// Makes [child] take whole squares; it stays in the middle of them, or at
/// the top if [atTop].
class MdSnap extends SingleChildRenderObjectWidget {
  const new({
    super.key,
    required this.metrics,
    this.atTop = false,
    required Widget super.child,
  });

  final MdMetrics metrics;
  final bool atTop;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSnap(metrics, atTop: atTop);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderSnap).update(metrics, atTop: atTop);
}

class _RenderSnap extends RenderShiftedBox {
  new(this._metrics, {required this._atTop}) : super(null);

  MdMetrics _metrics;
  bool _atTop;

  void update(MdMetrics metrics, {required bool atTop}) {
    if (metrics == _metrics && atTop == _atTop) return;
    _metrics = metrics;
    _atTop = atTop;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      _metrics.snap(super.computeMinIntrinsicHeight(width));

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _metrics.snap(super.computeMaxIntrinsicHeight(width));

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final inner = constraints.copyWith(minHeight: 0);
    final size = child?.getDryLayout(inner) ?? Size.zero;
    return constraints.constrain(Size(size.width, _metrics.snap(size.height)));
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints.copyWith(minHeight: 0), parentUsesSize: true);
    size = constraints.constrain(
      Size(child.size.width, _metrics.snap(child.size.height)),
    );
    (child.parentData! as BoxParentData).offset = Offset(
      0,
      _atTop ? 0 : (size.height - child.size.height) / 2,
    );
  }
}

/// A formula among the words of a line, in the middle of its height. One
/// that fits in the line does not make it taller; a taller one adds whole
/// squares above and below, so the words stay on their rule.
class _InlineSnap extends SingleChildRenderObjectWidget {
  const new({
    required this.square,
    required this.line,
    required this.baseline,
    required Widget super.child,
  });

  final double square;

  /// The height of the line, and how far down it the words stand.
  final double line;
  final double baseline;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderInlineSnap((square: square, line: line, baseline: baseline));

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderInlineSnap).measures = (
        square: square,
        line: line,
        baseline: baseline,
      );
}

typedef _LineMeasures = ({double square, double line, double baseline});

class _RenderInlineSnap extends RenderShiftedBox {
  new(this._measures) : super(null);

  _LineMeasures _measures;
  set measures(_LineMeasures measures) {
    if (measures == _measures) return;
    _measures = measures;
    markNeedsLayout();
  }

  /// The room above and below the line for a formula of [height].
  ({double above, double below}) _roomFor(double height) {
    final (:square, :line, baseline: _) = _measures;
    final out = (height - line) / 2;
    // What sticks out a little is still far from the other lines; below
    // there is more air.
    double squares(double length) => max(0, (length / square).ceil()) * square;
    return (
      above: squares(out - line * 0.05),
      below: squares(out - line * 0.15),
    );
  }

  Size _sizeFor(Size child) {
    final (:above, :below) = _roomFor(child.height);
    return Size(child.width, above + _measures.line + below);
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      _sizeFor(Size(0, super.computeMinIntrinsicHeight(width))).height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _sizeFor(Size(0, super.computeMaxIntrinsicHeight(width))).height;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(
    _sizeFor(child?.getDryLayout(constraints.loosen()) ?? Size.zero),
  );

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final height = child?.getDryLayout(constraints.loosen()).height ?? 0;
    return _roomFor(height).above + _measures.baseline;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      _roomFor(child?.size.height ?? 0).above + _measures.baseline;

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints.loosen(), parentUsesSize: true);
    size = constraints.constrain(_sizeFor(child.size));
    (child.parentData! as BoxParentData).offset = Offset(
      0,
      _roomFor(child.size.height).above +
          (_measures.line - child.size.height) / 2,
    );
  }
}

/// A piece of shown text and where it comes from in the source: [length]
/// characters shown as they are, standing for [span] source characters (a
/// formula is one shown character for its whole TeX).
typedef _Segment = ({int shown, int source, int length, int span});

/// Something drawn that can be clicked and selected: a text with its [map],
/// or (null) a block taken as a whole. Positions are relative to the start
/// of the block, so a block that only moved in the source stays valid.
typedef _Entry = ({GlobalKey key, MdRange range, List<_Segment>? map});

/// A block as drawn. As long as its source stays the same, so does its
/// widget: typing in a block costs nothing for the others.
class _ShownBlock {
  final entries = <_Entry>[];

  /// Copy buttons of code blocks: where they are and what they copy.
  final copies = <({GlobalKey key, String text})>[];
  final _keys = <GlobalKey>[];
  late final Widget widget;

  /// Where the block starts in the source now.
  var start = 0;

  /// Starts recording again (its widget is being built).
  void clear() {
    entries.clear();
    copies.clear();
    _used = 0;
  }

  var _used = 0;

  /// The same keys at every build, so the text is not mounted again.
  GlobalKey nextKey() {
    if (_used == _keys.length) _keys.add(GlobalKey(debugLabel: 'md $_used'));
    return _keys[_used++];
  }
}

/// Records where the pieces of a block are, while it is built.
class _Recorder {
  const new(this.block, this.toBlock);

  final _ShownBlock block;

  /// From a position in the document being drawn (the content of a callout
  /// is a document of its own) to one in the block's source.
  final int Function(int offset) toBlock;

  GlobalKey key() => block.nextKey();

  void add(GlobalKey key, MdRange range, [List<_Segment>? map]) =>
      block.entries.add((
        key: key,
        range: (start: toBlock(range.start), end: toBlock(range.end)),
        map: map,
      ));
}

/// Where each shown piece of a [MarkdownView] comes from in the source, to
/// turn a click on formatted text (where the syntax is hidden) into a
/// position in the source, and to show a selection on it.
class MdHitMap {
  /// The whole view, for "is this point on the text?".
  final rootKey = GlobalKey(debugLabel: 'markdown');

  /// The source range shown as selected; if empty, a caret is shown there.
  /// The block being written shows its own part itself.
  final selection = ValueNotifier<MdRange?>(null);

  /// The blocks shown, in source order.
  var _blocks = <_ShownBlock>[];

  /// The blocks of the last build not used yet by this one, by source.
  var _pool = <String, List<_ShownBlock>>{};
  var _ids = <_ShownBlock, String>{};

  void _begin() {
    _pool = {};
    for (final block in _blocks) {
      (_pool[_ids[block]!] ??= []).add(block);
    }
    _blocks = [];
    _ids = {};
  }

  /// The block with source [id] as it was drawn before, or a new one.
  _ShownBlock _take(
    String id,
    int start,
    Widget Function(_ShownBlock block) build,
  ) {
    final old = _pool[id];
    final block = old == null || old.isEmpty ? null : old.removeAt(0);
    final shown = block ?? _ShownBlock();
    if (block == null) shown.widget = build(shown);
    shown.start = start;
    _blocks.add(shown);
    _ids[shown] = id;
    return shown;
  }

  static RenderBox? _boxOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    return box != null && box.attached && box.hasSize ? box : null;
  }

  /// The code a copy button under [global] copies, or null.
  String? copyTextAt(Offset global) {
    for (final block in _blocks) {
      for (final copy in block.copies) {
        final box = _boxOf(copy.key);
        if (box == null) continue;
        final local = box.globalToLocal(global);
        if ((Offset.zero & box.size).inflate(2).contains(local)) {
          return copy.text;
        }
      }
    }
    return null;
  }

  /// The view's height in its own units (points at the default text size),
  /// or null if not laid out.
  double? get height => _boxOf(rootKey)?.size.height;

  /// Whether [global] (screen position) is on the view, with [slack] pixels.
  bool contains(Offset global, {double slack = 0}) {
    final box = _boxOf(rootKey);
    if (box == null) return false;
    final local = box.globalToLocal(global);
    // The view is laid out in points and scaled: slack in points.
    final scale =
        box.localToGlobal(const Offset(1, 0)).dx -
        box.localToGlobal(Offset.zero).dx;
    return (Offset.zero & box.size)
        .inflate(scale > 0 ? slack / scale : slack)
        .contains(local);
  }

  /// How far [local] is from a box of [size]: rows first, then columns.
  static double distanceTo(Size size, Offset local) {
    final dy = max(0.0, max(-local.dy, local.dy - size.height));
    final dx = max(0.0, max(-local.dx, local.dx - size.width));
    return dy * 1000 + dx;
  }

  /// The source position under (or nearest to) [global], and how far it is
  /// ([distanceTo]).
  ({int offset, double distance})? nearest(Offset global) {
    _ShownBlock? bestBlock;
    _Entry? best;
    late RenderBox bestBox;
    late Offset bestLocal;
    var bestDistance = double.infinity;
    for (final block in _blocks) {
      for (final entry in block.entries) {
        final box = _boxOf(entry.key);
        if (box == null) continue;
        final local = box.globalToLocal(global);
        final distance = distanceTo(box.size, local);
        if (distance < bestDistance) {
          (bestBlock, best, bestBox, bestLocal) = (block, entry, box, local);
          bestDistance = distance;
        }
      }
    }
    if (best == null || bestBlock == null) return null;
    return (
      offset: bestBlock.start + _offsetIn(best, bestBox, bestLocal),
      distance: bestDistance,
    );
  }

  static int _offsetIn(_Entry entry, RenderBox box, Offset local) {
    final map = entry.map;
    if (map == null || box is! RenderParagraph) {
      // Taken as a whole: the nearer end of it.
      final before =
          local.dy < 0 ||
          (local.dy <= box.size.height && local.dx < box.size.width / 2);
      return before ? entry.range.start : entry.range.end;
    }
    if (map.isEmpty) return entry.range.end;
    final shown = box
        .getPositionForOffset(
          Offset(
            local.dx.clamp(0, box.size.width),
            local.dy.clamp(0, max(0, box.size.height - 1)),
          ),
        )
        .offset;
    for (final segment in map.reversed) {
      if (shown >= segment.shown) {
        return segment.source +
            (shown - segment.shown).clamp(0, segment.length);
      }
    }
    return map.first.source;
  }

  /// What to paint, in the view's units, to show [range] as selected.
  Iterable<Rect> _selectedRects(MdRange range, RenderBox root) sync* {
    for (final block in _blocks) {
      for (final entry in block.entries) {
        final from = range.start - block.start, to = range.end - block.start;
        if (to < entry.range.start || from > entry.range.end) continue;
        final box = _boxOf(entry.key);
        if (box == null) continue;
        final toRoot = box.getTransformTo(root);
        final map = entry.map;
        if (map == null || box is! RenderParagraph) {
          final empty = entry.range.start == entry.range.end;
          if (from > entry.range.start || (!empty && to < entry.range.end)) {
            continue;
          }
          yield MatrixUtils.transformRect(
            toRoot,
            // An empty line: a mark, to show that it is selected.
            Offset.zero & (empty ? Size(4, box.size.height) : box.size),
          );
          continue;
        }
        int? first;
        var last = 0;
        for (final segment in map) {
          final a = max(from, segment.source);
          final b = min(to, segment.source + segment.span);
          if (a >= b) continue;
          final whole = segment.length != segment.span;
          first ??= segment.shown + (whole ? 0 : a - segment.source);
          last = segment.shown + (whole ? 1 : b - segment.source);
        }
        if (first == null) continue;
        for (final text in box.getBoxesForSelection(
          TextSelection(baseOffset: first, extentOffset: last),
          boxHeightStyle: ui.BoxHeightStyle.max,
        )) {
          yield MatrixUtils.transformRect(toRoot, text.toRect());
        }
      }
    }
  }

  /// The caret at source position [offset], in the view's units.
  Rect? _caretRect(int offset, RenderBox root) {
    for (final block in _blocks) {
      for (final entry in block.entries) {
        final at = offset - block.start;
        if (at < entry.range.start || at > entry.range.end) continue;
        final box = _boxOf(entry.key);
        if (box == null) continue;
        var caret = Offset.zero & const Size(1.2, MdTypography.body);
        if (entry.map case final map? when box is RenderParagraph) {
          var shown = 0;
          for (final segment in map) {
            if (at < segment.source) break;
            shown =
                segment.shown + (at - segment.source).clamp(0, segment.length);
          }
          final position = TextPosition(offset: shown);
          caret =
              box.getOffsetForCaret(position, Rect.zero) &
              Size(1.2, box.getFullHeightForCaret(position));
        } else if (at > entry.range.start) {
          caret = caret.shift(Offset(box.size.width, 0));
        }
        return MatrixUtils.transformRect(box.getTransformTo(root), caret);
      }
    }
    return null;
  }
}

/// Colors the selected part of the formatted blocks. Selecting only paints:
/// nothing is built or laid out again.
class _SelectionPainter extends CustomPainter {
  new(this.map) : super(repaint: map.selection);

  final MdHitMap map;

  @override
  void paint(Canvas canvas, Size size) {
    final range = map.selection.value;
    final root = MdHitMap._boxOf(map.rootKey);
    if (range == null || root == null) return;
    if (range.start == range.end) {
      final caret = map._caretRect(range.start, root);
      if (caret != null) {
        canvas.drawRect(caret, Paint()..color = MdTypography.accent);
      }
      return;
    }
    final paint = Paint()..color = MdTypography.selection;
    for (final rect in map._selectedRects(range, root)) {
      canvas.drawRect(rect, paint);
    }
  }

  /// The blocks may be elsewhere after a build.
  @override
  bool shouldRepaint(_SelectionPainter old) => true;
}

/// Markdown shown formatted, laid out in page points (1 point = 1 logical
/// pixel): the page view scales it with the zoom, so zooming never lays it
/// out again.
///
/// While a block is being written, [active] replaces the blocks in its
/// range with the editor.
class MarkdownView extends StatelessWidget {
  const new({
    super.key,
    required this.document,
    this.metrics = MdMetrics.free,
    this.hitMap,
    this.active,
    this.marks = const [],
  });

  /// Lines with a color behind them; they need a [hitMap].
  final List<({MdRange range, Color color})> marks;

  final MdDocument document;
  final MdMetrics metrics;
  final MdHitMap? hitMap;
  final ({MdRange range, Widget editor})? active;

  /// Blocks and the blank lines that show as space, in source order.
  static List<(MdRange, MdBlock?)> _itemsOf(MdDocument document) => [
    for (final block in document.blocks) (block.range, block),
    for (final line in document.blankLines) (line, null),
  ]..sort((a, b) => a.$1.start.compareTo(b.$1.start));

  @override
  Widget build(BuildContext context) {
    final hitMap = this.hitMap;
    hitMap?._begin();
    final active = this.active;
    final children = <Widget>[];
    var editorPlaced = false;
    void placeEditor() {
      if (active == null || editorPlaced) return;
      children.add(
        KeyedSubtree(
          key: const ValueKey('editor'),
          child: MdSnap(metrics: metrics, atTop: true, child: active.editor),
        ),
      );
      editorPlaced = true;
    }

    for (final (range, block) in _itemsOf(document)) {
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
      final top = children.isEmpty || block == null
          ? 0.0
          : metrics.spaceBefore(block);
      if (hitMap == null) {
        children.add(
          block == null
              ? SizedBox(height: metrics.line)
              : Padding(
                  padding: EdgeInsets.only(top: top),
                  child: MarkdownBlockView(
                    document: document,
                    block: block,
                    metrics: metrics,
                  ),
                ),
        );
        continue;
      }
      final shown = hitMap._take(
        '${metrics.square}/${metrics.zoom}:'
        '${block == null ? '' : '${block.kind.name}:${document.text(range)}'}',
        range.start,
        (shown) {
          if (block != null) {
            return MarkdownBlockView._(
              document: document,
              block: block,
              metrics: metrics,
              shown: shown,
            );
          }
          // An empty line the writer left: space, clickable to write there.
          final key = shown.nextKey();
          shown.entries.add((key: key, range: (start: 0, end: 0), map: null));
          return metrics.dropped(
            metrics.base,
            SizedBox(key: key, height: metrics.line),
          );
        },
      );
      children.add(
        Padding(
          key: ObjectKey(shown),
          padding: EdgeInsets.only(top: top),
          child: shown.widget,
        ),
      );
    }
    placeEditor();
    final column = Column(
      key: hitMap?.rootKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
    return MediaQuery.withNoTextScaling(
      child: DefaultTextStyle(
        style: metrics.base,
        child: hitMap == null
            ? column
            : CustomPaint(
                painter: marks.isEmpty ? null : _MarksPainter(hitMap, marks),
                foregroundPainter: _SelectionPainter(hitMap),
                child: column,
              ),
      ),
    );
  }
}

/// Colors whole lines, with a bar at their right: on colored paper a light
/// tint alone would look like another.
class _MarksPainter extends CustomPainter {
  const new(this.hitMap, this.marks);

  final MdHitMap hitMap;
  final List<({MdRange range, Color color})> marks;

  @override
  void paint(Canvas canvas, Size size) {
    final root = MdHitMap._boxOf(hitMap.rootKey);
    if (root == null) return;
    for (final (:range, :color) in marks) {
      // The pieces of a line (bold, links…) share its height.
      final rows = <(double, double)>{
        for (final rect in hitMap._selectedRects(range, root))
          (rect.top.roundToDouble(), rect.bottom.roundToDouble()),
      };
      for (final (top, bottom) in rows) {
        canvas
          ..drawRect(
            Rect.fromLTRB(-3, top, size.width + 3, bottom),
            Paint()..color = color,
          )
          ..drawRect(
            Rect.fromLTRB(size.width, top, size.width + 3, bottom),
            Paint()..color = color.withValues(alpha: 1),
          );
      }
    }
  }

  @override
  bool shouldRepaint(_MarksPainter old) =>
      old.hitMap != hitMap || !listEquals(old.marks, marks);
}

/// One block, formatted.
class MarkdownBlockView extends StatelessWidget {
  const new({
    super.key,
    required this.document,
    required this.block,
    this.metrics = MdMetrics.free,
  }) : _shown = null;

  const new _({
    required this.document,
    required this.block,
    required this.metrics,
    required _ShownBlock this._shown,
  });

  final MdDocument document;
  final MdBlock block;
  final MdMetrics metrics;
  final _ShownBlock? _shown;

  @override
  Widget build(BuildContext context) {
    final shown = _shown?..clear();
    final start = block.range.start;
    return _BlockBuilder(
      document,
      block,
      metrics,
      shown == null ? null : _Recorder(shown, (offset) => offset - start),
    ).build();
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
}

/// Builds a block, telling [recorder] where its pieces are.
class _BlockBuilder {
  const new(this.document, this.block, this.metrics, this.recorder);

  final MdDocument document;
  final MdBlock block;
  final MdMetrics metrics;
  final _Recorder? recorder;

  /// The block; with squares it takes whole ones.
  Widget build() =>
      metrics.isFree ? _build() : MdSnap(metrics: metrics, child: _build());

  Widget _build() {
    // Without [drop] what is around the text puts it on its rule.
    Widget text(List<MdRange> lines, TextStyle style, {bool drop = true}) {
      final spans = <InlineSpan>[];
      final map = <_Segment>[];
      var shown = 0;
      var formulas = false;
      void add(int source, {required int length, required int span}) {
        final at = recorder?.toBlock(source) ?? 0;
        map.add((shown: shown, source: at, length: length, span: span));
        shown += max(1, length);
      }

      for (final (i, line) in lines.indexed) {
        if (i > 0) {
          // Every line break is kept (as in Obsidian with strict line
          // breaks off): what you type is what you see.
          spans.add(const TextSpan(text: '\n'));
          add(lines[i - 1].end, length: 0, span: 1);
        }
        for (final run in document.inline(line)) {
          if (run.marker) continue;
          if (run.math) {
            formulas = true;
            final tex = document.text(run.range);
            final formula = MarkdownBlockView.mathView(
              tex,
              fontSize: style.fontSize,
            );
            spans.add(
              WidgetSpan(
                alignment: metrics.isFree ? .middle : .baseline,
                baseline: metrics.isFree ? null : .alphabetic,
                child: metrics.isFree
                    ? formula
                    : _InlineSnap(
                        square: metrics.square,
                        line: style.fontSize! * style.height!,
                        baseline: metrics.baselineOf(style),
                        child: formula,
                      ),
              ),
            );
            add(run.range.start, length: 0, span: tex.length);
          } else {
            final t = document.text(run.range);
            spans.add(
              TextSpan(
                text: t,
                style: MarkdownBlockView.styleFor(run.styles, style),
              ),
            );
            add(run.range.start, length: t.length, span: t.length);
          }
        }
      }
      final words = Text.rich(
        TextSpan(style: style, children: spans),
        key: _record((start: lines.first.start, end: lines.last.end), map),
        // A tall formula may need more than a line.
        strutStyle: formulas ? null : metrics.strut(style),
      );
      return drop ? _snapped(metrics.dropped(style, words)) : words;
    }

    Widget box(Widget child) =>
        KeyedSubtree(key: _record(block.range), child: child);

    return switch (block.kind) {
      MdBlockKind.heading => text([
        block.lines.single.content,
      ], metrics.heading(block.level)),
      MdBlockKind.paragraph => text([
        for (final l in block.lines) l.content,
      ], metrics.base),
      MdBlockKind.quote => metrics.dropped(
        metrics.base,
        Container(
          padding: const EdgeInsets.only(left: 10),
          decoration: const BoxDecoration(
            border: Border(
              left: BorderSide(color: MdTypography.rule, width: 3),
            ),
          ),
          child: text(
            [for (final l in block.lines) l.content],
            metrics.base.copyWith(color: MdTypography.muted),
            drop: false,
          ),
        ),
      ),
      MdBlockKind.list => _list(text),
      MdBlockKind.code => metrics.dropped(metrics.code, _code()),
      MdBlockKind.math => metrics.dropped(
        metrics.base,
        box(
          Center(
            child: MarkdownBlockView.mathView(
              block.lines
                  .map((l) => document.text(l.content))
                  .join('\n')
                  .trim(),
              display: true,
              fontSize: metrics.body,
            ),
          ),
        ),
      ),
      MdBlockKind.table => _table(text),
      MdBlockKind.callout => _callout(),
      MdBlockKind.rule => metrics.dropped(
        metrics.base,
        box(
          Divider(
            height: metrics.isFree ? 12 : metrics.line,
            thickness: 1,
            color: MdTypography.rule,
          ),
        ),
      ),
    };
  }

  /// A text by itself: the ones after it start on a square too.
  Widget _snapped(Widget text) => metrics.isFree
      ? text
      : MdSnap(metrics: metrics, atTop: true, child: text);

  /// The key of something drawn from [range] (see [_Entry]).
  GlobalKey? _record(MdRange range, [List<_Segment>? map]) {
    final recorder = this.recorder;
    if (recorder == null) return null;
    final key = recorder.key();
    recorder.add(key, range, map);
    return key;
  }

  Widget _code() {
    final code = block.lines.map((l) => document.text(l.content)).join('\n');
    final copyKey = recorder?.key();
    if (copyKey != null) {
      recorder!.block.copies.add((key: copyKey, text: code));
    }
    final map = <_Segment>[];
    var shown = 0;
    for (final (i, line) in block.lines.indexed) {
      final (:start, :end) = line.content;
      final length = end - start;
      final last = i == block.lines.length - 1;
      map.add((
        shown: shown,
        source: recorder?.toBlock(start) ?? 0,
        length: length,
        span: length,
      ));
      if (!last) {
        map.add((
          shown: shown + length,
          source: recorder?.toBlock(end) ?? 0,
          length: 0,
          span: 1,
        ));
      }
      shown += length + 1;
    }
    return Container(
      // On squares the lines have air of their own.
      padding: metrics.isFree
          ? const EdgeInsets.fromLTRB(8, 8, 28, 8)
          : const EdgeInsets.only(left: 8, right: 28),
      decoration: BoxDecoration(
        color: MdTypography.codeBackground,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Text(
            code,
            key: _record(block.range, map),
            style: metrics.code,
            strutStyle: metrics.strut(metrics.code),
          ),
          // Copy button (a click on it copies the code, with any tool).
          Positioned(
            top: metrics.isFree ? -4 : 0,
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
    );
  }

  Widget _callout() {
    final style = MdCallouts.of(block.calloutType, block.calloutColor);
    final title = block.title == null ? '' : document.text(block.title!).trim();
    final titleStart = block.title == null || recorder == null
        ? 0
        : recorder!.toBlock(
            block.title!.start + document.text(block.title!).indexOf(title),
          );
    final marks = recorder?.toBlock(block.range.start) ?? 0;
    final titleMap = <_Segment>[
      // The name stands for the `> [!type]` before the title.
      (shown: 0, source: marks, length: 0, span: max(1, titleStart - marks)),
      if (title.isNotEmpty)
        (
          shown: style.name.length + 2,
          source: titleStart,
          length: title.length,
          span: title.length,
        ),
    ];
    final inner = MdDocument.parse(
      block.lines.map((l) => document.text(l.content)).join('\n'),
    );
    final drop = metrics.dropOf(metrics.base);
    final content = Padding(
      // The border is 3 wide.
      padding: metrics.isFree
          ? const EdgeInsets.fromLTRB(13, 6, 10, 8)
          : const EdgeInsets.only(left: 13, right: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              metrics.dropped(
                metrics.base,
                Icon(style.icon, size: 12, color: style.color),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _snapped(
                  metrics.dropped(
                    metrics.base,
                    Text.rich(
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
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                        ],
                      ),
                      key: _record((
                        start: block.range.start,
                        end: block.title!.end,
                      ), titleMap),
                      strutStyle: metrics.strut(metrics.base),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (inner.blocks.isNotEmpty) ...[
            if (metrics.isFree) const SizedBox(height: 4),
            ..._innerBlocks(inner),
          ],
        ],
      ),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        // As low as the text in it (the blocks inside go down by themselves).
        Positioned(
          left: 0,
          right: 0,
          top: drop,
          bottom: -drop,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: style.color.withValues(alpha: 0.10),
              border: Border(left: BorderSide(color: style.color, width: 3)),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
        content,
      ],
    );
  }

  /// The blocks inside a callout: a document of its own, whose lines are
  /// those of the callout without their `> `.
  List<Widget> _innerBlocks(MdDocument inner) {
    final recorder = this.recorder;
    final starts = <int>[];
    var at = 0;
    for (final line in block.lines) {
      starts.add(at);
      at += line.content.end - line.content.start + 1;
    }
    int toOuter(int offset) {
      final found = lowerBound<num>(starts, offset + 0.5) - 1;
      final line = block.lines[found].content;
      return recorder!.toBlock(
        min(line.start + offset - starts[found], line.end),
      );
    }

    final nested = recorder == null ? null : _Recorder(recorder.block, toOuter);
    final children = <Widget>[];
    for (final (range, block) in MarkdownView._itemsOf(inner)) {
      if (block == null) {
        final key = nested?.key();
        if (key != null) {
          nested!.add(key, (start: range.start, end: range.start));
        }
        children.add(
          metrics.dropped(
            metrics.base,
            SizedBox(key: key, height: metrics.line),
          ),
        );
        continue;
      }
      children.add(
        Padding(
          padding: EdgeInsets.only(
            top: children.isEmpty ? 0 : metrics.spaceBefore(block),
          ),
          child: _BlockBuilder(inner, block, metrics, nested).build(),
        ),
      );
    }
    return children;
  }

  Widget _list(Widget Function(List<MdRange>, TextStyle) text) {
    var number = 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final item in block.items)
          Padding(
            padding: EdgeInsets.only(
              left: 16.0 * item.indent,
              top: metrics.isFree ? 1 : 0,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 18,
                  child: metrics.dropped(metrics.base, switch (item) {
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
                      style: metrics.base,
                      strutStyle: metrics.strut(metrics.base),
                    ),
                    _ => Text(
                      '•',
                      style: metrics.base,
                      strutStyle: metrics.strut(metrics.base),
                    ),
                  }),
                ),
                Expanded(
                  child: text(
                    [item.line.content],
                    item.task ?? false
                        ? metrics.base.copyWith(
                            color: MdTypography.muted,
                            decoration: TextDecoration.lineThrough,
                          )
                        : metrics.base,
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
                padding: EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: metrics.isFree ? 3 : 0,
                ),
                child: c < row.length
                    ? text(
                        [_trimmed(row[c])],
                        r == 0
                            ? metrics.base.copyWith(fontWeight: FontWeight.w600)
                            : metrics.base,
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
        ('theorem', 'Theorem', Icons.workspace_premium_outlined, 'blu'),
        ('definition', 'Definition', Icons.menu_book_outlined, 'verde'),
        ('exercise', 'Exercise', Icons.edit_outlined, 'arancio'),
        ('example', 'Example', Icons.lightbulb_outline, 'viola'),
        ('note', 'Note', Icons.info_outline, 'azzurro'),
        ('warning', 'Warning', Icons.warning_amber_outlined, 'rosso'),
        ('proof', 'Proof', Icons.done_all, 'grigio'),
      ];

  /// Other words for the same kinds. The Italian ones are in notebooks made
  /// before the interface was in English.
  static const _aliases = <String, String>{
    'lemma': 'theorem',
    'proposition': 'theorem',
    'corollary': 'theorem',
    'def': 'definition',
    'info': 'note',
    'tip': 'note',
    'danger': 'warning',
    'caution': 'warning',
    'teorema': 'theorem',
    'proposizione': 'theorem',
    'corollario': 'theorem',
    'definizione': 'definition',
    'esercizio': 'exercise',
    'esempio': 'example',
    'nota': 'note',
    'attenzione': 'warning',
    'dimostrazione': 'proof',
  };

  static ({String name, IconData icon, Color color}) of(
    String? type,
    String? color,
  ) {
    final raw = type ?? 'note';
    final key = _aliases[raw] ?? raw;
    final kind = kinds.where((k) => k.$1 == key).firstOrNull;
    final name = switch (raw) {
      'lemma' => 'Lemma',
      'proposition' || 'proposizione' => 'Proposition',
      'corollary' || 'corollario' => 'Corollary',
      _ =>
        kind?.$2 ??
            (raw.isEmpty ? 'Note' : raw[0].toUpperCase() + raw.substring(1)),
    };
    return (
      name: name,
      icon: kind?.$3 ?? Icons.label_outline,
      color: colors[color] ?? colors[kind?.$4] ?? colors['grigio']!,
    );
  }
}
