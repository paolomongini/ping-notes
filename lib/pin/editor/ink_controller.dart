import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:perfect_freehand/perfect_freehand.dart';
import 'package:ping_notes/components/canvas/_stroke.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/data/tools/eraser.dart';
import 'package:ping_notes/data/tools/highlighter.dart';
import 'package:ping_notes/pin/editor/pin_tools.dart';
import 'package:ping_notes/pin/editor/shapes.dart';
import 'package:ping_notes/pin/elements/ink_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_render.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/ruler/guide.dart';
import 'package:ping_notes/pin/ruler/ruler_controller.dart';
import 'package:ping_notes/pin/text/page_text.dart';
import 'package:ping_notes/pin/text/pdf_text_cache.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:sbn/has_size.dart';
import 'package:sbn/tool_id.dart';

/// The stroke being drawn, shown above the pages until the pen lifts.
final class LiveStroke {
  const new({
    required this.slot,
    required this.stroke,
    this.shape,
    this.hidden = false,
  });

  final PageSlot slot;

  /// A Saber stroke, so the live ink looks exactly like the saved ink.
  final Stroke stroke;

  /// The shape the stroke will become.
  final StrokeElement? shape;

  /// A shape is being dragged: the way the pointer went is not shown.
  final bool hidden;

  /// The same ink with [shape]; a new object, so the live layer repaints.
  LiveStroke withShape(StrokeElement? shape) =>
      LiveStroke(slot: slot, stroke: stroke, shape: shape, hidden: hidden);
}

/// Turns pen and mouse input into notebook commands: a stroke becomes one
/// `addElements`, an eraser pass one `removeElements` (one undo each).
///
/// Fingers and trackpads always scroll and zoom, so a palm resting on the
/// screen never draws. The back of the pen and the pen's side buttons
/// erase, whatever the tool.
class InkController extends ChangeNotifier implements ViewportInput {
  new({required this.notebook, required this.tools, this.texts, this.ruler}) {
    tools.addListener(notifyListeners);
  }

  final OpenNotebook notebook;
  final PinToolState tools;

  /// PDF text, for the highlighter's "snap to text" option.
  final PdfTextCache? texts;

  /// A stroke that starts beside it follows it.
  final RulerController? ruler;

  /// Off in the zoom window, where the ruler is not shown.
  var followsRuler = true;

  /// The eraser has erased something and was lifted.
  VoidCallback? onErased;

  /// What the stroke being drawn follows.
  Guide? _guide;

  /// Set while drawing a highlighter stroke that may snap to PDF text.
  ({PdfBackground source, PageSize size})? _snap;

  /// The stroke being drawn; repaints only the live layer.
  final live = ValueNotifier<LiveStroke?>(null);

  /// Elements the eraser has touched during the current pass, hidden until
  /// the pass ends and they are removed in one command.
  final hidden = ValueNotifier<Set<String>>(const {});

  // Current gesture.
  _Mode? _mode;
  String? _pageId;
  final _points = <double>[];

  /// The shape the pen is drawing; null if it draws freely.
  ShapeKind? _shape;

  /// Next look at which shape a freehand stroke resembles.
  Timer? _recognizing;
  Eraser? _eraser;
  final _erasing = <String>{};

  @override
  Set<PointerDeviceKind>? get scrollDevices => tools.tool == PinTool.hand
      ? null
      : const {PointerDeviceKind.touch, PointerDeviceKind.trackpad};

  @override
  bool accepts(PointerDownEvent event) {
    if (tools.tool == PinTool.hand || notebook.readOnly) return false;
    return switch (event.kind) {
      PointerDeviceKind.stylus || PointerDeviceKind.invertedStylus => true,
      PointerDeviceKind.mouse => event.buttons == kPrimaryMouseButton,
      _ => false,
    };
  }

  /// The back of the pen or a pen side button: erase, whatever the tool.
  static bool wantsEraser(PointerEvent event) =>
      event.kind == PointerDeviceKind.invertedStylus ||
      event.buttons & (kPrimaryStylusButton | kSecondaryStylusButton) != 0;

  @override
  void pointerDown(PointerDownEvent event, PageHit hit, double scale) {
    final page = notebook.loadedPage(hit.slot.pageId);
    if (page == null) return; // Not loaded yet: ignore this touch.
    _pageId = hit.slot.pageId;

    if (tools.tool == PinTool.eraser || wantsEraser(event)) {
      _mode = _Mode.erase;
      // About 12 screen pixels, whatever the zoom.
      _eraser = Eraser(size: 12 / scale);
      _erase(hit.point);
      return;
    }

    _mode = _Mode.draw;
    final pen = tools.currentPen;
    _snap = null;
    _shape = tools.activeShape;
    final background = page.background;
    final texts = this.texts;
    if (pen is Highlighter &&
        tools.highlighterSnapsToText &&
        texts != null &&
        background is PdfBackground) {
      final size = notebook.pageSize(hit.slot.pageId);
      _snap = (source: background, size: size);
      // Usually ready before the pen lifts.
      texts.of(background.asset, background.page, size).ignore();
    }
    var options = pen.options.copyWith(
      size: pen.options.size * penUnitsToPoints,
      isComplete: false,
    );
    final guide = _guide = followsRuler
        ? ruler?.startGuide(hit.slot.rect.topLeft + hit.point)
        : null;
    if (guide != null) {
      _snap = null;
      _shape = null;
      // Exactly on the guide, and as thick all along.
      options = options.copyWith(
        thinning: 0,
        smoothing: 0,
        streamline: 0,
        simulatePressure: false,
        start: StrokeEndOptions.start(taperEnabled: false),
        end: StrokeEndOptions.end(taperEnabled: false),
      );
    }
    final stroke = Stroke(
      color: pen.color,
      pressureEnabled: pen.pressureEnabled,
      options: options,
      pageIndex: 0,
      page: const HasSize(Size.zero),
      toolId: pen.toolId,
    );
    _points.clear();
    live.value = LiveStroke(
      slot: hit.slot,
      stroke: stroke,
      hidden: guide != null || _shape != null && _shape != ShapeKind.freehand,
    );
    if (guide == null) {
      _addPoint(hit.point, _pressure(event));
    } else {
      _follow(guide, hit.point);
    }
  }

  /// Shows the line along [guide] as far as [point].
  void _follow(Guide guide, Offset point) {
    final current = live.value;
    if (current == null) return;
    final corner = current.slot.rect.topLeft;
    live.value = current.withShape(
      _element(current.stroke, [
        for (final on in guide.extend(corner + point)) ...[
          on.dx - corner.dx,
          on.dy - corner.dy,
          double.nan,
        ],
      ]),
    );
    ruler?.guideMoved();
  }

  @override
  void pointerMove(PointerMoveEvent event, Offset pagePoint, double scale) {
    switch (_mode) {
      case _Mode.draw when _guide != null:
        _follow(_guide!, pagePoint);
      case _Mode.draw:
        _addPoint(pagePoint, _pressure(event));
        _previewShape(scale);
      case _Mode.erase:
        _erase(pagePoint);
      case null:
        break;
    }
  }

  @override
  void pointerUp(PointerEvent event) {
    // A pointer the system cancelled (palm, system gesture) did not finish:
    // drop its stroke or eraser pass instead of saving half of it.
    final pageId = event is PointerCancelEvent ? null : _pageId;
    final erased =
        _mode == _Mode.erase && pageId != null && _erasing.isNotEmpty;
    switch (_mode) {
      case _Mode.draw when pageId != null:
        _commitStroke(pageId);
      case _Mode.erase when pageId != null && _erasing.isNotEmpty:
        notebook.removeElements(pageId, {..._erasing});
      case _:
        break;
    }
    _mode = null;
    _guide = null;
    ruler?.endGuide();
    _snap = null;
    _shape = null;
    _recognizing?.cancel();
    _recognizing = null;
    _pageId = null;
    _eraser = null;
    _erasing.clear();
    hidden.value = const {};
    live.value = null;
    if (erased) onErased?.call();
  }

  double? _pressure(PointerEvent event) {
    if (event.kind != PointerDeviceKind.stylus &&
        event.kind != PointerDeviceKind.invertedStylus) {
      return null;
    }
    final range = event.pressureMax - event.pressureMin;
    if (range <= 0) return null;
    return ((event.pressure - event.pressureMin) / range).clamp(0.0, 1.0);
  }

  void _addPoint(Offset point, double? pressure) {
    final current = live.value;
    if (current == null) return;
    current.stroke.addPoint(point, pressure);
    _points
      ..add(point.dx)
      ..add(point.dy)
      ..add(pressure ?? double.nan);
    // Same value, new identity: tells the live layer to repaint.
    live.value = current.withShape(current.shape);
  }

  /// Shows the shape being dragged, or from time to time the one a freehand
  /// stroke resembles (Saber's setting for how often; negative: never).
  void _previewShape(double scale) {
    final kind = _shape, current = live.value;
    if (kind == null || current == null) return;
    if (kind == ShapeKind.freehand) {
      final delay = stows.shapeRecognitionDelay.value;
      if (delay < 0 || _recognizing != null) return;
      _recognizing = Timer(Duration(milliseconds: delay), () {
        _recognizing = null;
        final current = live.value;
        if (current == null) return;
        _showShape(current, DrawnShape.recognize(_drawnLine));
      });
      return;
    }
    final from = Offset(_points[0], _points[1]);
    final to = Offset(_points[_points.length - 3], _points[_points.length - 2]);
    // A click, or a drag back to where it began, draws nothing.
    final shape = (to - from).distance * scale < _shortestDrag
        ? null
        : DrawnShape.between(
            kind,
            from,
            to,
            penSize: current.stroke.options.size,
          );
    _showShape(current, shape);
  }

  List<Offset> get _drawnLine => [
    for (var i = 0; i < _points.length; i += 3)
      Offset(_points[i], _points[i + 1]),
  ];

  /// In screen pixels.
  static const _shortestDrag = 4;

  void _showShape(LiveStroke current, DrawnShape? shape) => live.value = current
      .withShape(shape == null ? null : _shapeElement(current.stroke, shape));

  static StrokeElement _shapeElement(Stroke stroke, DrawnShape shape) =>
      _element(
        stroke,
        [
          for (final point in shape.points) ...[point.dx, point.dy, double.nan],
        ],
        shape: shape.shape,
        isExact: true,
      );

  void _commitStroke(String pageId) {
    final current = live.value;
    if (_guide != null) {
      if (current?.shape case final line?) {
        notebook.addElements(pageId, [line]);
      }
      return;
    }
    if (current == null || _points.isEmpty) return;
    final stroke = current.stroke;
    switch (_shape) {
      case null:
        break;
      case ShapeKind.freehand:
        final shape = DrawnShape.recognize(_drawnLine);
        if (shape == null) break;
        notebook.addElements(pageId, [_shapeElement(stroke, shape)]);
        return;
      case _:
        if (current.shape case final shape?) {
          notebook.addElements(pageId, [shape]);
        }
        return;
    }
    final element = _element(stroke, _points);
    final snap = _snap, texts = this.texts;
    if (snap == null || texts == null) {
      notebook.addElements(pageId, [element]);
      return;
    }
    // The text was requested at pen-down. If it is still not there, keep
    // the stroke as drawn: never wait with the ink off screen.
    final text = texts.peek(snap.source.asset, snap.source.page, snap.size);
    notebook.addElements(pageId, [
      if (text == null) element else _snapped(element, text, snap.source),
    ]);
  }

  /// [stroke] as an element through [points] (x, y, pressure), or as an exact
  /// [shape].
  static StrokeElement _element(
    Stroke stroke,
    List<double> points, {
    StrokeShape? shape,
    bool isExact = false,
  }) {
    // A shape keeps its corners, and is as thick all along.
    final options = isExact
        ? stroke.options.copyWith(
            thinning: 0,
            smoothing: 0,
            streamline: 0,
            simulatePressure: false,
            start: StrokeEndOptions.start(taperEnabled: false),
            end: StrokeEndOptions.end(taperEnabled: false),
          )
        : stroke.options;
    return StrokeElement(
      id: PinId.element(),
      tool: stroke.toolId.id,
      color: stroke.color.toARGB32(),
      size: options.size,
      pressure: stroke.pressureEnabled,
      pen: {
        'thinning': options.thinning,
        'smoothing': options.smoothing,
        'streamline': options.streamline,
        'simulatePressure': options.simulatePressure,
        'taperStart': options.start.taperEnabled
            ? (options.start.customTaper ?? -1.0)
            : null,
        'taperEnd': options.end.taperEnabled
            ? (options.end.customTaper ?? -1.0)
            : null,
        'capStart': options.start.cap,
        'capEnd': options.end.cap,
      },
      shape: shape,
      points: Float32List.fromList(points),
    );
  }

  /// [stroke] as a highlight of the PDF text under it, or [stroke] itself
  /// if it is mostly not over text.
  static PinElement _snapped(
    StrokeElement stroke,
    PageText text,
    PdfBackground source,
  ) {
    final points = [
      for (var i = 0; i + 1 < stroke.points.length; i += 3)
        Offset(stroke.points[i], stroke.points[i + 1]),
    ];
    final range = text.rangeUnderStroke(points, stroke.size);
    if (range == null) return stroke;
    final (start, end) = range;
    return TextMarkElement.fromText(
      id: stroke.id,
      style: TextMarkStyle.highlight,
      color: stroke.color,
      text: text,
      start: start,
      end: end,
      pdf: source.asset,
      page: source.page,
    );
  }

  void _erase(Offset point) {
    final pageId = _pageId;
    final eraser = _eraser;
    if (pageId == null || eraser == null) return;
    final page = notebook.loadedPage(pageId);
    if (page == null) return;
    // Saber's eraser looks at the points of a stroke, too far apart on
    // shapes: for those, the distance from the line counts.
    final hits = <String>{};
    final byStroke = <Stroke, String>{};
    for (final element in page.elements.whereType<InkElement>()) {
      if (_erasing.contains(element.id)) continue;
      for (final stroke in element.inkStrokes) {
        if (!stroke.isExact) {
          byStroke[StrokeRender.penStroke(stroke)] = element.id;
        } else if (stroke.hits(point, eraser.size, 0)) {
          hits.add(element.id);
        }
      }
    }
    for (final stroke in eraser.checkForOverlappingStrokes(
      point,
      byStroke.keys.toList(),
    )) {
      hits.add(byStroke[stroke]!);
    }
    if (hits.isEmpty) return;
    _erasing.addAll(hits);
    hidden.value = {..._erasing};
  }

  @override
  void dispose() {
    tools.removeListener(notifyListeners);
    _recognizing?.cancel();
    live.dispose();
    hidden.dispose();
    super.dispose();
  }
}

enum _Mode { draw, erase }

/// Paints the live stroke in screen coordinates.
class LiveInkPainter extends CustomPainter {
  new({required this.live, required this.origin, required this.scale})
    : super(repaint: live);

  final ValueNotifier<LiveStroke?> live;
  final Offset origin;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final current = live.value;
    if (current == null) return;
    final stroke = current.stroke;
    canvas
      ..save()
      ..scale(scale)
      ..translate(
        current.slot.rect.left - origin.dx,
        current.slot.rect.top - origin.dy,
      );
    final paint = Paint()..color = stroke.color;
    if (stroke.toolId == ToolId.highlighter) {
      paint.color = stroke.color.withAlpha(Highlighter.alpha);
    }
    final shape = current.shape;
    if (shape == null) {
      if (!current.hidden) canvas.drawPath(stroke.highQualityPath, paint);
    } else {
      // The ink stays faintly visible under the shape it will become.
      if (!current.hidden) {
        paint.color = stroke.color.withValues(alpha: stroke.color.a * 0.25);
        canvas.drawPath(stroke.highQualityPath, paint);
      }
      InkPainter(
        strokes: [shape],
        pageWidth: 1,
        scale: scale,
      ).paint(canvas, const Size(1, 1));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(LiveInkPainter old) =>
      old.origin != origin || old.scale != scale || old.live != live;
}
