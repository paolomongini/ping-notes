import 'package:flutter/foundation.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_parser.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/merge/text_merge.dart';
import 'package:ping_notes/pin/merge/three_way.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';

/// Why something on a page is marked: both devices changed it ([doubt]), or
/// only one, the first or the second of the versions.
enum MarkKind { doubt, first, second }

typedef LineMark = ({MdRange range, MarkKind kind});

/// What to mark on a page: whole elements, and lines of its texts.
@immutable
final class PageMarks {
  const new({
    this.elements = const {},
    this.lines = const {},
    this.page = false,
  });

  final Map<String, MarkKind> elements;
  final Map<String, List<LineMark>> lines;

  /// The paper or the size is in doubt.
  final bool page;

  bool get isEmpty => elements.isEmpty && lines.isEmpty && !page;

  /// Only what is in doubt.
  PageMarks get doubts => PageMarks(
    elements: {
      for (final MapEntry(:key, :value) in elements.entries)
        if (value == .doubt) key: value,
    },
    lines: {
      for (final MapEntry(:key, :value) in lines.entries)
        if (value.any((mark) => mark.kind == .doubt))
          key: [
            for (final mark in value)
              if (mark.kind == .doubt) mark,
          ],
    },
    page: page,
  );

  /// The same for a page whose elements have other ids.
  PageMarks renamed(String Function(String id) rename) => PageMarks(
    elements: {
      for (final MapEntry(:key, :value) in elements.entries) rename(key): value,
    },
    lines: {
      for (final MapEntry(:key, :value) in lines.entries) rename(key): value,
    },
    page: page,
  );
}

/// Where the views ask what to mark. Notifies when it changes.
abstract interface class MarkSource implements Listenable {
  PageMarks? of(String pageId);
}

/// A page before and after two devices changed it. [base] is null if it is
/// not known.
final class PageVersions {
  const new({
    required this.base,
    required this.first,
    required this.second,
    required this.doubts,
  });

  final PageData? base;
  final PageData first;
  final PageData second;
  final Set<String> doubts;

  /// What to mark on one of the two versions.
  PageMarks ofVersion(Side side) => _marks(
    side.of(first, second),
    textOf: (base, a, b, _, inDoubt) => _linesOf([
      for (final piece in compareTexts(base, a, b))
        (
          lines: side.of(piece.ours, piece.theirs),
          kind: switch (piece.kind) {
            .conflict when inDoubt => MarkKind.doubt,
            .conflict || .bothAdded => side.of(MarkKind.first, MarkKind.second),
            .ours => side.of(MarkKind.first, null),
            .theirs => side.of(null, MarkKind.second),
            .same => null,
          },
        ),
    ]),
    // What this one left as it was has nothing to say.
    kindOf: (id, was, a, b) {
      final mine = side.of(a, b);
      return base != null && _same(mine, was)
          ? null
          : side.of(MarkKind.first, MarkKind.second);
    },
  );

  /// What to mark on [now], the merged page, also if it was changed since.
  PageMarks ofMerged(PageData now) => _marks(
    now,
    textOf: (base, a, b, shown, _) {
      List<({List<String> lines, MarkKind? kind})> merged(Side prefer) => [
        for (final piece in compareTexts(base, a, b))
          for (final (side, lines) in mergedLines(piece, prefer))
            (
              lines: lines,
              kind: piece.kind == .conflict
                  ? MarkKind.doubt
                  : side?.of(MarkKind.first, MarkKind.second),
            ),
      ];
      final shownLines = shown.split('\n');
      var best = const <LineMark>[];
      var bestCount = -1;
      for (final side in Side.values) {
        final lines = [
          for (final piece in merged(side))
            for (final line in piece.lines) (line, piece.kind),
        ];
        final matches = matchLines(shownLines, [
          for (final (line, _) in lines) line,
        ]);
        final count = matches.where((at) => at >= 0).length;
        if (count <= bestCount) continue;
        bestCount = count;
        best = _linesOf([
          for (final (index, line) in shownLines.indexed)
            (
              lines: [line],
              kind: matches[index] < 0 ? null : lines[matches[index]].$2,
            ),
        ]);
      }
      return best;
    },
    kindOf: (id, was, a, b) {
      final firstChanged = base == null ? !_same(a, b) : !_same(a, was);
      final secondChanged = base == null ? !_same(a, b) : !_same(b, was);
      if (firstChanged == secondChanged) {
        return a == null
            ? MarkKind.second
            : b == null
            ? MarkKind.first
            : null;
      }
      return firstChanged ? MarkKind.first : MarkKind.second;
    },
  );

  static bool _same(PinElement? a, PinElement? b) =>
      identical(a, b) || sameJson(a?.toJson(), b?.toJson());

  PageMarks _marks(
    PageData shown, {
    required List<LineMark> Function(
      String? was,
      String a,
      String b,
      String now,
      bool inDoubt,
    )
    textOf,
    required MarkKind? Function(
      String id,
      PinElement? was,
      PinElement? a,
      PinElement? b,
    )
    kindOf,
  }) {
    Map<String, PinElement> byId(PageData? page) => {
      for (final element in page?.elements ?? const <PinElement>[])
        element.id: element,
    };
    final was = byId(base), a = byId(first), b = byId(second);
    final elements = <String, MarkKind>{};
    final lines = <String, List<LineMark>>{};
    for (final element in shown.elements) {
      final id = element.id;
      final w = was[id], x = a[id], y = b[id];
      if (x == null && y == null) continue; // written after the merge
      if (element is MarkdownElement &&
          x is MarkdownElement &&
          y is MarkdownElement &&
          (w is MarkdownElement || w == null)) {
        // The text is marked by lines; its box only if it was moved.
        final marks = textOf(
          (w as MarkdownElement?)?.source,
          x.source,
          y.source,
          element.source,
          doubts.contains(id),
        );
        if (marks.isNotEmpty) lines[id] = marks;
        final ox = x.copyWith(source: ''), oy = y.copyWith(source: '');
        final ow = w?.copyWith(source: '');
        if (_same(ox, oy)) continue;
        final both = ow == null || (!_same(ox, ow) && !_same(oy, ow));
        final kind = doubts.contains(id) && both
            ? MarkKind.doubt
            : kindOf(id, ow, ox, oy);
        if (kind != null) elements[id] = kind;
        continue;
      }
      if (_same(x, y)) continue;
      final kind = doubts.contains(id) ? MarkKind.doubt : kindOf(id, w, x, y);
      if (kind != null) elements[id] = kind;
    }
    return PageMarks(
      elements: elements,
      lines: lines,
      page: doubts.contains(PageConflict.pageItself),
    );
  }

  static List<LineMark> _linesOf(
    List<({List<String> lines, MarkKind? kind})> pieces,
  ) {
    final marks = <LineMark>[];
    var at = 0;
    for (final (:lines, :kind) in pieces) {
      for (final line in lines) {
        final end = at + line.length;
        if (kind != null && line.trim().isNotEmpty) {
          marks.add((range: (start: at, end: end), kind: kind));
        }
        at = end + 1;
      }
    }
    return marks;
  }
}
