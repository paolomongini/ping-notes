import 'package:material_ui/material_ui.dart';
import 'package:perfect_freehand/perfect_freehand.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/data/tools/highlighter.dart';
import 'package:ping_notes/data/tools/pen.dart';
import 'package:ping_notes/data/tools/pencil.dart';
import 'package:ping_notes/pin/editor/recent_colors.dart';
import 'package:ping_notes/pin/editor/shapes.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:sbn/tool_id.dart';

enum PinTool {
  fountainPen,
  ballpointPen,
  highlighter,
  pencil,

  eraser,

  /// Picks strokes, images and free texts to move, resize, copy…
  lasso,

  /// Selects and copies PDF text; a click follows links.
  text,

  /// Writes Markdown: page text inside the margins, free blocks.
  write,

  /// Puts a post-it where the page is clicked.
  postIt,

  /// A glowing trail that fades, to show something: writes nothing.
  laser,

  /// Pen and mouse scroll instead of drawing.
  hand;

  bool get draws =>
      this == fountainPen ||
      this == ballpointPen ||
      this == highlighter ||
      this == pencil;
}

/// Saber's pen sizes are in units of a 1000-wide page; Pin pages are in
/// points (A4 is 595 wide). Converting keeps a pen as thick relative to the
/// page as it is in Saber.
const penUnitsToPoints = 595.2756 / 1000;

/// The current tool and the settings of each pen. Pens are Saber's own
/// objects, and changes are saved in Saber's preferences, so Pin and Saber
/// share colors and sizes.
class PinToolState extends ChangeNotifier {
  PinTool _tool = PinTool.ballpointPen;
  PinTool get tool => _tool;
  set tool(PinTool tool) {
    if (tool == _tool) return;
    _tool = tool;
    notifyListeners();
  }

  /// The last drawing tool, to return to after the eraser or the hand.
  PinTool lastPen = PinTool.ballpointPen;

  late final pens = <PinTool, Pen>{
    PinTool.fountainPen: Pen.fountainPen(),
    PinTool.ballpointPen: Pen.ballpointPen(),
    PinTool.highlighter: Highlighter(),
    PinTool.pencil: Pencil(),
  };

  /// The pens that share one button, which takes the last one used.
  static const plainPens = [
    PinTool.ballpointPen,
    PinTool.fountainPen,
    PinTool.pencil,
  ];

  PinTool get plainPen => _plainPen;
  PinTool _plainPen = PinTool.ballpointPen;

  /// The tools for text, which share a button in the same way.
  static const textTools = [PinTool.write, PinTool.text];

  PinTool get textTool => _textTool;
  PinTool _textTool = PinTool.write;

  void select(PinTool tool) {
    if (plainPens.contains(tool)) _plainPen = tool;
    if (textTools.contains(tool)) _textTool = tool;
    if (tool.draws) lastPen = tool;
    this.tool = tool;
  }

  /// Whether the plain pens draw shapes ([shapeKind]), with their own color
  /// and thickness. Off at first.
  bool get drawsShapes => _drawsShapes;
  var _drawsShapes = false;
  set drawsShapes(bool value) {
    if (value == _drawsShapes) return;
    _drawsShapes = value;
    notifyListeners();
  }

  /// What the pen in use turns into a shape; null if nothing.
  ShapeKind? get activeShape =>
      _drawsShapes && plainPens.contains(_tool) ? _shapeKind : null;

  /// What the pens draw with [drawsShapes].
  ShapeKind get shapeKind => _shapeKind;
  var _shapeKind = ShapeKind.freehand;
  set shapeKind(ShapeKind kind) {
    if (kind == _shapeKind) return;
    _shapeKind = kind;
    notifyListeners();
  }

  /// Body size (points) of the text being written and of new texts.
  double get writeFontSize => stows.pinWriteFontSize.value;
  set writeFontSize(double size) {
    if (size == writeFontSize) return;
    stows.pinWriteFontSize.value = size;
    notifyListeners();
  }

  /// Whether highlighter strokes over PDF text become text marks.
  bool get highlighterSnapsToText => stows.pinHighlighterSnapsToText.value;
  set highlighterSnapsToText(bool value) {
    stows.pinHighlighterSnapsToText.value = value;
    notifyListeners();
  }

  /// With the Text tool, the color bar sets the color of highlights (true)
  /// or of underlines and strikes (false): two separate colors.
  bool get editsHighlightColor => _editsHighlightColor;
  var _editsHighlightColor = true;
  set editsHighlightColor(bool value) {
    if (value == _editsHighlightColor) return;
    _editsHighlightColor = value;
    notifyListeners();
  }

  /// The color new text marks of [style] take.
  Color markColor(TextMarkStyle style) => Color(
    style == TextMarkStyle.highlight
        ? stows.pinMarkHighlightColor.value
        : stows.pinMarkLineColor.value,
  );

  /// The pen that draws with [tool] (or the last pen used).
  Pen penFor(PinTool tool) => pens[tool.draws ? tool : lastPen]!;

  Pen get currentPen => penFor(_tool);

  /// The last color given to what the lasso picked: the pens keep theirs.
  Color? _lassoColor;

  /// The color the color bar shows and sets: the pen's, the paper of the
  /// next post-it with the Post-it tool, or with the Text tool the marks' (see [editsHighlightColor]). Picked colors join
  /// Saber's recent colors.
  Color get color => _tool == PinTool.lasso
      ? _lassoColor ?? currentPen.color.withAlpha(255)
      : _tool == PinTool.postIt
      ? Color(stows.pinPostItColor.value)
      : _tool == PinTool.text
      ? markColor(
          _editsHighlightColor
              ? TextMarkStyle.highlight
              : TextMarkStyle.underline,
        )
      : currentPen.color;
  set color(Color color) {
    if (color.withAlpha(255) == this.color.withAlpha(255)) return;
    addRecentColor(color.withAlpha(255));
    if (_tool == PinTool.lasso) {
      _lassoColor = color.withAlpha(255);
      notifyListeners();
      return;
    }
    if (_tool == PinTool.postIt) {
      stows.pinPostItColor.value = color.withAlpha(255).toARGB32();
      notifyListeners();
      return;
    }
    if (_tool == PinTool.text) {
      if (_editsHighlightColor) {
        stows.pinMarkHighlightColor.value = color
            .withAlpha(Highlighter.alpha)
            .toARGB32();
      } else {
        stows.pinMarkLineColor.value = color.withAlpha(255).toARGB32();
      }
      notifyListeners();
      return;
    }
    final pen = currentPen;
    pen.color = pen is Highlighter
        ? color.withAlpha(Highlighter.alpha)
        : color.withAlpha(255);
    final value = pen.color.toARGB32();
    switch (pen) {
      case Highlighter():
        stows.lastHighlighterColor.value = value;
      case Pencil():
        stows.lastPencilColor.value = value;
      case _ when pen.toolId == ToolId.ballpointPen:
        stows.lastBallpointPenColor.value = value;
      case _:
        stows.lastFountainPenColor.value = value;
    }
    notifyListeners();
  }

  /// How thick the pen is on paper. Saber's units are thousandths of the
  /// width of a page, here an A4.
  double get millimetres => size * _unit;
  set millimetres(double value) => size = value / _unit;
  double get minMillimetres => currentPen.sizeMin * _unit;
  double get maxMillimetres => currentPen.sizeMax * _unit;
  static const _unit = 210 / 1000;

  /// Pen size in Saber units (as in Saber's size slider).
  double get size => currentPen.options.size;
  set size(double size) {
    final pen = currentPen;
    pen.options.size = size.clamp(pen.sizeMin, pen.sizeMax);
    final StrokeOptions options = pen.options;
    switch (pen) {
      case Highlighter():
        stows.lastHighlighterOptions.value = options;
        stows.lastHighlighterOptions.notifyListeners();
      case Pencil():
        stows.lastPencilOptions.value = options;
        stows.lastPencilOptions.notifyListeners();
      case _ when pen.toolId == ToolId.ballpointPen:
        stows.lastBallpointPenOptions.value = options;
        stows.lastBallpointPenOptions.notifyListeners();
      case _:
        stows.lastFountainPenOptions.value = options;
        stows.lastFountainPenOptions.notifyListeners();
    }
    notifyListeners();
  }
}
