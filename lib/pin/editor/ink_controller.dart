import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/data/tools/eraser.dart';
import 'package:saber/data/tools/highlighter.dart';
import 'package:saber/pin/editor/pin_tools.dart';
import 'package:saber/pin/elements/ink_element.dart';
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/elements/stroke/stroke_element.dart';
import 'package:saber/pin/elements/stroke/stroke_render.dart';
import 'package:saber/pin/elements/text_mark/text_mark_element.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/text/page_text.dart';
import 'package:saber/pin/text/pdf_text_cache.dart';
import 'package:saber/pin/viewport/page_layout.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';
import 'package:sbn/has_size.dart';
import 'package:sbn/tool_id.dart';

/// The stroke being drawn, shown above the pages until the pen lifts.
final class LiveStroke {
  const new({required this.slot, required this.stroke});

  final PageSlot slot;

  /// A Saber stroke, so the live ink looks exactly like the saved ink.
  final Stroke stroke;
}

/// Turns pen and mouse input into notebook commands: a stroke becomes one
/// `addElements`, an eraser pass one `removeElements` (one undo each).
///
/// Fingers and trackpads always scroll and zoom, so a palm resting on the
/// screen never draws. The back of the pen and the pen's side buttons
/// erase, whatever the tool.
class InkController extends ChangeNotifier implements ViewportInput {
  new({required this.notebook, required this.tools, this.texts}) {
    tools.addListener(notifyListeners);
  }

  final OpenNotebook notebook;
  final PinToolState tools;

  /// PDF text, for the highlighter's "snap to text" option.
  final PdfTextCache? texts;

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
    final options = pen.options.copyWith(
      size: pen.options.size * saberUnitsToPoints,
      isComplete: false,
    );
    final stroke = Stroke(
      color: pen.color,
      pressureEnabled: pen.pressureEnabled,
      options: options,
      pageIndex: 0,
      page: const HasSize(Size.zero),
      toolId: pen.toolId,
    );
    _points.clear();
    live.value = LiveStroke(slot: hit.slot, stroke: stroke);
    _addPoint(hit.point, _pressure(event));
  }

  @override
  void pointerMove(PointerMoveEvent event, Offset pagePoint, double scale) {
    switch (_mode) {
      case _Mode.draw:
        _addPoint(pagePoint, _pressure(event));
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
    switch (_mode) {
      case _Mode.draw when pageId != null:
        _commitStroke(pageId);
      case _Mode.erase when pageId != null && _erasing.isNotEmpty:
        notebook.removeElements(pageId, {..._erasing});
      case _:
        break;
    }
    _mode = null;
    _snap = null;
    _pageId = null;
    _eraser = null;
    _erasing.clear();
    hidden.value = const {};
    live.value = null;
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
    live.value = LiveStroke(slot: current.slot, stroke: current.stroke);
  }

  void _commitStroke(String pageId) {
    final current = live.value;
    if (current == null || _points.isEmpty) return;
    final stroke = current.stroke;
    final options = stroke.options;
    final element = StrokeElement(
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
      points: Float32List.fromList(_points),
    );
    final snap = _snap, texts = this.texts;
    if (snap == null || texts == null) {
      notebook.addElements(pageId, [element]);
      return;
    }
    final text = texts.peek(snap.source.asset, snap.source.page, snap.size);
    if (text != null) {
      notebook.addElements(pageId, [_snapped(element, text, snap.source)]);
    } else {
      texts
          .of(snap.source.asset, snap.source.page, snap.size)
          .then(
            (text) => notebook.addElements(pageId, [
              _snapped(element, text, snap.source),
            ]),
          )
          .ignore();
    }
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
    return TextMarkElement(
      id: stroke.id,
      style: TextMarkStyle.highlight,
      color: stroke.color,
      rects: text.rectsFor(start, end),
      source: TextMarkSource(
        pdf: source.asset,
        page: source.page,
        start: start,
        end: end,
      ),
      text: text.copyText(start, end),
    );
  }

  void _erase(Offset point) {
    final pageId = _pageId;
    final eraser = _eraser;
    if (pageId == null || eraser == null) return;
    final page = notebook.loadedPage(pageId);
    if (page == null) return;
    final byStroke = <Stroke, String>{
      for (final element in page.elements.whereType<InkElement>())
        if (!_erasing.contains(element.id))
          for (final stroke in element.inkStrokes)
            StrokeRender.saberStroke(stroke): element.id,
    };
    final hits = eraser.checkForOverlappingStrokes(
      point,
      byStroke.keys.toList(),
    );
    if (hits.isEmpty) return;
    _erasing.addAll(hits.map((s) => byStroke[s]!));
    hidden.value = {..._erasing};
  }

  @override
  void dispose() {
    tools.removeListener(notifyListeners);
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
    canvas
      ..drawPath(stroke.highQualityPath, paint)
      ..restore();
  }

  @override
  bool shouldRepaint(LiveInkPainter old) =>
      old.origin != origin || old.scale != scale || old.live != live;
}
