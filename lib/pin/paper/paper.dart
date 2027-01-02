import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/canvas/_canvas_background_painter.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/paper/text_grid.dart';
import 'package:ping_notes/pin/ruler/guide.dart';
import 'package:sbn/canvas_background_pattern.dart';

/// Points in a millimetre.
const millimetre = 72 / 25.4;

/// A paper the user can choose. [spacing]: how far apart its lines or dots
/// can be, in millimetres; null for blank paper.
typedef PaperChoice = ({
  CanvasBackgroundPattern pattern,
  String label,
  String spacingLabel,
  ({double min, double usual, double max})? spacing,
});

const paperChoices = <PaperChoice>[
  (pattern: .none, label: 'Blank', spacingLabel: '', spacing: null),
  (
    pattern: .grid,
    label: 'Grid',
    spacingLabel: 'Squares',
    spacing: (min: 2, usual: 5, max: 20),
  ),
  (
    pattern: .lined,
    label: 'Lines',
    spacingLabel: 'Distance',
    spacing: (min: 4, usual: 8, max: 20),
  ),
  (
    pattern: .collegeLtr,
    label: 'Lines and margin',
    spacingLabel: 'Distance',
    spacing: (min: 4, usual: 8, max: 20),
  ),
  (
    pattern: .dots,
    label: 'Dots',
    spacingLabel: 'Distance',
    spacing: (min: 2, usual: 5, max: 20),
  ),
  (
    pattern: .staffs,
    label: 'Music',
    spacingLabel: 'Distance',
    spacing: (min: 1.5, usual: 2, max: 5),
  ),
  (
    pattern: .cornell,
    label: 'Cornell',
    spacingLabel: 'Distance',
    spacing: (min: 4, usual: 8, max: 15),
  ),
];

/// How thick the lines (or the dots) of a paper can be, in millimetres.
({double min, double usual, double max}) thicknessRange(
  CanvasBackgroundPattern pattern,
) => pattern == .dots
    ? (min: 0.2, usual: 0.5, max: 2)
    : (min: 0.1, usual: 0.2, max: 1);

/// How wide the margin can be, in millimetres.
const marginRange = (min: 5.0, usual: 25.0, max: 80.0);

PaperChoice? choiceOf(CanvasBackgroundPattern pattern) =>
    paperChoices.where((choice) => choice.pattern == pattern).firstOrNull;

CanvasBackgroundPattern patternOf(PatternBackground paper) =>
    CanvasBackgroundPattern.fromName(paper.pattern);

/// Paper with [pattern] and its usual measures, all written down.
PatternBackground usualPaper(CanvasBackgroundPattern pattern) =>
    pattern == .none
    ? const PatternBackground()
    : PatternBackground(
        pattern: pattern.name,
        spacing:
            (choiceOf(pattern)?.spacing?.usual ??
                (pattern == .tablature ? 2 : 8)) *
            millimetre,
        thickness: thicknessRange(pattern).usual * millimetre,
        margin: pattern == .collegeLtr ? marginRange.usual * millimetre : null,
      );

/// [paper] with all its measures, as drawn in a notebook with these
/// [settings]. The distance follows the text (see [TextGrid]). If they go
/// each their own way it is the one written down, or that of the Saber note
/// the notebook comes from, or the usual one; the margin is then two lines
/// wide, as in Saber.
///
/// A damaged file must not ask for millions of lines.
PatternBackground measured(PatternBackground paper, Json settings) {
  final pattern = patternOf(paper);
  if (pattern == .none) return paper.withLinesOf(const PatternBackground());
  final usual = usualPaper(pattern);
  final imported = settings['lineHeight'];
  final grid = TextGrid.of(settings);
  final byText = grid.rules(pattern);
  final spacing = byText
      ? (pattern == .grid || pattern == .dots ? grid.square : grid.line)
      : (paper.spacing ??
                (imported is num && imported.isFinite && imported > 0
                    ? imported.toDouble()
                    : usual.spacing!))
            .clamp(4.0, 1000.0);
  return paper.withLinesOf(
    PatternBackground(
      pattern: paper.pattern,
      spacing: spacing,
      thickness: (paper.thickness ?? usual.thickness!).clamp(0.1, 20),
      margin: pattern == .collegeLtr || pattern == .collegeRtl
          ? paper.margin ?? (byText ? PageGrid.usualMargin : spacing * 2)
          : null,
    ),
  );
}

/// The paper of the whole notebook with these [settings]: new pages have it.
/// Null if it was never chosen.
PatternBackground? notebookPaper(Json settings) =>
    PageBackground.patternFrom(settings[_paperKey]);

/// [settings] with [paper] for the whole notebook.
Json withNotebookPaper(Json settings, PatternBackground paper) => {
  ...settings,
  _paperKey: paper.toJson(),
};

const _paperKey = 'paper';

/// The paper of a new page: that of the notebook, or else that of the page
/// [beside] it, whose color it takes anyway.
PatternBackground paperForNewPage(Json settings, {PageBackground? beside}) {
  final chosen = notebookPaper(settings);
  return switch (beside) {
    PatternBackground() when chosen != null => beside.withLinesOf(chosen),
    PatternBackground() => beside,
    PdfBackground(:final over) => chosen ?? over ?? const PatternBackground(),
    _ => chosen ?? const PatternBackground(),
  };
}

/// Draws the lines, squares or dots of a sheet, in gray, over its color or
/// its PDF page.
class PaperPainter extends CustomPainter {
  const new({
    required this.paper,
    required this.page,
    this.grid,
    this.opacity = 1,
  });

  /// Null if [background] has nothing to draw.
  static PaperPainter? of(
    PageBackground? background, {
    required PageSize page,
    required Json settings,
    double opacity = 1,
    StickSide? stick,
  }) {
    final paper = switch (background) {
      PatternBackground() => background,
      PdfBackground(:final over) => over,
      _ => null,
    };
    if (paper == null || patternOf(paper) == .none) return null;
    final text = TextGrid.of(settings);
    return PaperPainter(
      paper: measured(paper, settings),
      page: page,
      grid: text.rules(patternOf(paper))
          ? PageGrid.of(page, background, text, stick: stick)
          : null,
      opacity: opacity,
    );
  }

  /// See [measured].
  final PatternBackground paper;

  /// The page, in points: it fills the canvas.
  final PageSize page;

  /// The squares of the text, if the paper follows them.
  final PageGrid? grid;

  /// See-through paper has see-through lines.
  final double opacity;

  /// The lines a ruler can follow, in points of the page; null on paper that
  /// has none at equal distances, like music.
  PaperLines? get lines {
    final grid = this.grid, step = paper.spacing!;
    return switch (patternOf(paper)) {
      .grid || .dots => (
        corner: grid?.squares.topLeft ?? Offset.zero,
        step: step,
        columns: true,
      ),
      .lined || .collegeLtr || .collegeRtl || .cornell => (
        corner: Offset(0, grid?.text.top ?? 0),
        step: step,
        columns: false,
      ),
      .none || .staffs || .tablature => null,
    };
  }

  /// Seen on white, on a colored post-it and over a PDF.
  static const _gray = Color(0xff757575);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || this.page.width <= 0) return;
    final pattern = patternOf(paper);
    final spacing = paper.spacing!, thickness = paper.thickness!;
    final scale = size.width / this.page.width;
    final page = size / scale;
    final grid = this.grid;
    final lines = <double>[], margins = <double>[], dots = <double>[];
    if (grid != null && pattern != .cornell) {
      final squares = grid.squares;
      final columns = (squares.width / spacing).round();
      final rows = (squares.height / spacing).round();
      double x(int column) => squares.left + column * spacing;
      double y(int row) => squares.top + row * spacing;
      switch (pattern) {
        case .dots:
          for (var row = 0; row <= rows; row++) {
            for (var column = 0; column <= columns; column++) {
              dots.addAll([x(column), y(row)]);
            }
          }
        case .grid:
          for (var row = 0; row <= rows; row++) {
            lines.addAll([squares.left, y(row), squares.right, y(row)]);
          }
          for (var column = 0; column <= columns; column++) {
            lines.addAll([x(column), squares.top, x(column), squares.bottom]);
          }
        default:
          // A rule above and below each line of the text.
          for (
            var at = grid.text.top;
            at < squares.bottom + 0.1;
            at += spacing
          ) {
            lines.addAll([0, at, page.width, at]);
          }
      }
    } else if (pattern == .grid || pattern == .dots) {
      // Up to the edges, like squared paper.
      final columns = (page.width / spacing).ceil();
      final rows = (page.height / spacing).ceil();
      if (pattern == .dots) {
        for (var y = 1; y < rows; y++) {
          for (var x = 1; x < columns; x++) {
            dots.addAll([x * spacing, y * spacing]);
          }
        }
      } else {
        for (var y = 1; y < rows; y++) {
          lines.addAll([0, y * spacing, page.width, y * spacing]);
        }
        for (var x = 1; x < columns; x++) {
          lines.addAll([x * spacing, 0, x * spacing, page.height]);
        }
      }
    } else {
      // Saber wants a whole number between the lines.
      const unit = 100;
      final k = spacing / unit;
      // The lines of the text are among these.
      final down = grid == null ? 0.0 : grid.text.top % spacing;
      for (final element in CanvasBackgroundPainter.getPatternElements(
        // The margin is drawn below.
        pattern: paper.margin == null ? pattern : .lined,
        size: page / k,
        lineHeight: unit,
      )) {
        lines.addAll([
          element.start.dx * k,
          element.start.dy * k + down,
          element.end.dx * k,
          element.end.dy * k + down,
        ]);
      }
    }
    if (paper.margin case final wanted?) {
      final margin = grid == null
          ? wanted
          : PageGrid.marginLineOf(paper, page.width) ?? wanted;
      final x = pattern == .collegeRtl ? page.width - margin : margin;
      margins.addAll([x, 0, x, page.height]);
    }

    final paint = Paint()
      ..color = _gray.withValues(alpha: 0.5 * opacity)
      ..strokeWidth = thickness;
    void draw(ui.PointMode mode, List<double> points) {
      if (points.isEmpty) return;
      canvas.drawRawPoints(mode, Float32List.fromList(points), paint);
    }

    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..scale(scale);
    draw(.lines, lines);
    paint.color = _gray.withValues(alpha: 0.9 * opacity);
    draw(.lines, margins);
    paint.strokeCap = StrokeCap.round;
    draw(.points, dots);
    canvas.restore();
  }

  @override
  bool shouldRepaint(PaperPainter old) =>
      old.paper != paper ||
      old.page != page ||
      old.grid != grid ||
      old.opacity != opacity;
}
