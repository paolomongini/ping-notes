import 'dart:math';
import 'dart:ui';

import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_view.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:sbn/canvas_background_pattern.dart';

/// The text of a notebook and the squares that follow it: a line of text is
/// always one or two whole squares, whatever the font size.
final class TextGrid {
  const new({
    this.size = MarkdownElement.defaultFontSize,
    this.squaresPerLine = 1,
  });

  /// The one in the [settings] of a notebook; the usual one if there is none
  /// or it cannot be read.
  factory of(Json settings) {
    const usual = TextGrid();
    final json = settings[_key];
    if (json is! Map) return usual;
    final size = json['size'], squares = json['squaresPerLine'];
    return TextGrid(
      size: size is num && size >= minSize && size <= maxSize
          ? size.toDouble()
          : usual.size,
      squaresPerLine: squares is int && squares >= 0 && squares <= 2
          ? squares
          : usual.squaresPerLine,
    );
  }

  static const _key = 'text';
  static const minSize = 6.0;
  static const maxSize = 48.0;

  /// Of the body of the text, in points.
  final double size;

  /// 1 or 2; 0 if squares and text go each their own way.
  final int squaresPerLine;

  bool get isFree => squaresPerLine == 0;

  /// The height of a line, in points.
  double get line => size * MdTypography.lineHeight;

  /// The side of a square, in points; 0 if free.
  double get square => isFree ? 0 : line / squaresPerLine;

  /// [settings] with this in them.
  Json writtenIn(Json settings) => {
    ...settings,
    _key: {
      // What a newer Ping may have added.
      if (settings[_key] case final Map<Object?, Object?> old)
        for (final MapEntry(:key, :value) in old.entries)
          if (key is String) key: value,
      'size': size,
      'squaresPerLine': squaresPerLine,
    },
  };

  /// The measures to lay [element] out with.
  MdMetrics metricsOf(MarkdownElement element) =>
      metricsFor(element.effectiveFontSize);

  /// The same for a text of [fontSize] points.
  MdMetrics metricsFor(double fontSize) => isFree
      ? MdMetrics.free
      : MdMetrics.onSquares(
          square * MarkdownElement.defaultFontSize / fontSize,
        );

  /// Page points in a unit of the layout of [element].
  double scaleOf(MarkdownElement element) =>
      scaleFor(element.effectiveFontSize);

  double scaleFor(double fontSize) => fontSize / metricsFor(fontSize).body;

  /// Whether the distance between the lines of [pattern] follows the text.
  bool rules(CanvasBackgroundPattern pattern) =>
      !isFree &&
      switch (pattern) {
        .none || .staffs || .tablature => false,
        .grid ||
        .dots ||
        .lined ||
        .collegeLtr ||
        .collegeRtl ||
        .cornell => true,
      };

  TextGrid copyWith({double? size, int? squaresPerLine}) => TextGrid(
    size: size ?? this.size,
    squaresPerLine: squaresPerLine ?? this.squaresPerLine,
  );

  @override
  bool operator ==(Object other) =>
      other is TextGrid &&
      other.size == size &&
      other.squaresPerLine == squaresPerLine;

  @override
  int get hashCode => Object.hash(size, squaresPerLine);
}

/// Where the text and the squares of a page are, in points.
final class PageGrid {
  const new _({
    required this.text,
    required this.squares,
    required this.square,
  });

  /// For a page of this [size] with this [background]. A post-it has its
  /// sticky side at [stick].
  factory of(
    PageSize size,
    PageBackground? background,
    TextGrid grid, {
    StickSide? stick,
  }) {
    final page = PageGrid._ofPage(size, background, grid);
    if (stick == null) return page;
    // Small: only the sticky side keeps its margin. Up and down what the
    // squares leave, as the lines of the text are on them.
    final edge = Offset(
      _postItMargin,
      grid.isFree ? _postItMargin : page.squares.top,
    );
    // The text starts after the margin line, if the paper has one.
    final lined = switch (background) {
      final PatternBackground paper => paper,
      PdfBackground(:final over) => over,
      _ => null,
    };
    final line = lined != null && marginLineOf(lined, size.width) != null
        ? CanvasBackgroundPattern.fromName(lined.pattern) == .collegeRtl
              ? StickSide.right
              : StickSide.left
        : null;
    double at(StickSide side, double usual, double small) =>
        side == stick || side == line ? usual : small;
    return PageGrid._(
      text: Rect.fromLTRB(
        at(.left, page.text.left, edge.dx),
        at(.top, page.text.top, edge.dy),
        at(.right, page.text.right, size.width - edge.dx),
        at(.bottom, page.text.bottom, size.height - edge.dy),
      ),
      squares: page.squares,
      square: page.square,
    );
  }

  factory _ofPage(PageSize size, PageBackground? background, TextGrid grid) {
    final side = MdTypography.marginOf(size.width);
    final top = MdTypography.topMarginOf(size);
    if (grid.isFree) {
      return PageGrid._(
        text: Rect.fromLTRB(
          side,
          top,
          max(side, size.width - side),
          max(top, size.height - top),
        ),
        squares: Offset.zero & Size(size.width, size.height),
        square: 0,
      );
    }
    final square = grid.square;
    // Whole squares, and a thin white border with what is left.
    int fitting(double length) =>
        max(1, ((length - 2 * _border) / square).floor());
    final columns = fitting(size.width), rows = fitting(size.height);
    final squares = Rect.fromLTWH(
      (size.width - columns * square) / 2,
      (size.height - rows * square) / 2,
      columns * square,
      rows * square,
    );
    // The margin nearest to the usual one, on a line of the squares. Never
    // so small that the text goes under the sticky side of a post-it.
    double snapped(double margin, double from, int count) {
      final least = ((_leastMargin - from) / square).ceil();
      final wanted = max(((margin - from) / square).round(), least);
      return from + max(0, min(wanted, (count - 1) ~/ 2)) * square;
    }

    final x = snapped(side, squares.left, columns);
    final y = snapped(top, squares.top, rows);
    var left = x, right = size.width - x;
    // The text starts after the margin line.
    final paper = switch (background) {
      final PatternBackground paper => paper,
      PdfBackground(:final over) => over,
      _ => null,
    };
    final line = paper == null ? null : marginLineOf(paper, size.width);
    if (line != null) {
      final after =
          squares.left +
          ((line + _afterMargin - squares.left) / square).ceil() * square;
      if (CanvasBackgroundPattern.fromName(paper!.pattern) == .collegeRtl) {
        right = min(right, size.width - after);
      } else {
        left = max(left, after);
      }
    }
    return PageGrid._(
      text: Rect.fromLTRB(left, y, right, size.height - y),
      squares: squares,
      square: square,
    );
  }

  static const _border = 4.0;
  static const _leastMargin = 15.0;
  static const _postItMargin = 8.0;
  static const _afterMargin = 3.0;

  /// The usual distance of the margin line from the edge, in points.
  static const usualMargin = 25 * 72 / 25.4;

  /// How far the margin line of [paper] is from the edge of a page this
  /// wide; null if it has none. The text always has half the page.
  static double? marginLineOf(PatternBackground paper, double width) =>
      switch (CanvasBackgroundPattern.fromName(paper.pattern)) {
        .collegeLtr ||
        .collegeRtl => min(paper.margin ?? usualMargin, width * 0.4),
        _ => null,
      };

  /// Inside the margins.
  final Rect text;

  /// All the squares.
  final Rect squares;

  /// The side of one; 0 if they do not follow the text.
  final double square;

  /// The corner of a square nearest to [point].
  Offset snap(Offset point) => square == 0
      ? point
      : Offset(
          squares.left + ((point.dx - squares.left) / square).round() * square,
          squares.top + ((point.dy - squares.top) / square).round() * square,
        );

  @override
  bool operator ==(Object other) =>
      other is PageGrid &&
      other.text == text &&
      other.squares == squares &&
      other.square == square;

  @override
  int get hashCode => Object.hash(text, squares, square);
}
