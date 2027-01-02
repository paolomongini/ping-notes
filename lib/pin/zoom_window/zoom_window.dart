import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/editor/ink_controller.dart';
import 'package:ping_notes/pin/editor/pin_tools.dart';
import 'package:ping_notes/pin/ruler/guide.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

/// A part of the page shown large under the others, to write small and tidy
/// while the whole page stays in sight.
///
/// It is a second view of the same pages: [camera] says which part, and that
/// part is the [box] drawn on the page. Near the end of the box it goes on
/// by itself, and at the end of the line to the next one.
class ZoomWindow extends ChangeNotifier implements ViewportInput {
  new({
    required Offset left,
    required this.layout,
    required this.textOf,
    required this.linesAt,
    required this.ink,
    required this.tools,
    required TickerProvider vsync,
    required this.onFollow,
  }) : camera = ViewportCamera(
         minScale: 0.5,
         maxScale: 14,
         start: (
           left: left,
           width: stows.pinZoomWindowWidth.value.clamp(narrowest, widest),
         ),
       ),
       _lineStart = left.dx,
       _lineMiddle = left.dy {
    _slide =
        AnimationController(
            vsync: vsync,
            duration: const Duration(milliseconds: 180),
          )
          ..addListener(_onSlide)
          // Not when it is cancelled: another move may have begun.
          ..addStatusListener((status) {
            if (status.isCompleted) _sliding = false;
          });
    camera.addListener(_onCamera);
    ink.addListener(notifyListeners);
  }

  final ViewportCamera camera;
  final ContinuousLayout Function() layout;

  /// Where the text of a page goes, in the world.
  final Rect Function(PageSlot slot) textOf;
  final PaperLines? Function(Offset world) linesAt;
  final InkController ink;
  final PinToolState tools;

  /// The box went somewhere else by itself, or was written in: the page
  /// must show it.
  final void Function(Rect box) onFollow;

  /// How much of the page it can show, in points.
  static const narrowest = 70.0;
  static const widest = 900.0;

  /// The part of the page in the window, in the world.
  Rect get box => camera.visibleWorld;

  // ---- The next piece ----

  /// Ink in this part of the window, at its end, makes it go on.
  static const ahead = 0.25;

  /// How much of what was written stays in sight then.
  static const _behind = 0.2;

  /// Near the end of the line: how much room is left for the last word.
  static const _lastWord = 0.12;

  /// How far past the text the window shows, at both ends of the lines.
  static const _margin = 0.04;

  static const _pause = Duration(milliseconds: 400);
  static const _linePause = Duration(milliseconds: 800);

  bool get advances => stows.pinZoomWindowAdvances.value;
  set advances(bool value) {
    stows.pinZoomWindowAdvances.value = value;
    if (!value) _next?.cancel();
    notifyListeners();
  }

  /// Where the line being written begins: the next one begins there too, so
  /// that columns and lists stay in line.
  double _lineStart;

  /// The middle of the box on that line: zooming does not move it.
  double _lineMiddle;

  /// The farthest ink since the window last moved.
  double? _reach;
  Timer? _next;

  /// How much lower the next line is, in points.
  double get line {
    final chosen = stows.pinZoomWindowLine.value;
    return chosen > 0 ? chosen : usualLine;
  }

  /// A line of the paper, or as many squares as it takes to write.
  double get usualLine {
    final step = linesAt(box.center)?.step;
    if (step == null || step <= 0) return _usualLine;
    return (_leastLine / step - 0.01).ceil() * step;
  }

  static const _usualLine = 8 * 72 / 25.4;
  static const _leastLine = 6.5 * 72 / 25.4;

  /// Where it is, or where it is going: quick taps add up.
  Rect get _place => _sliding ? _to & box.size : box;

  PageSlot? get _slot => layout().nearest(_place.center, canChange: true);

  void _wrote() {
    onFollow(box);
    final slot = _slot, reach = _reach;
    if (!advances || slot == null || reach == null) return;
    final box_ = box, width = box_.width;
    final end = textOf(slot).right;
    if (box_.right < end - width * 0.02) {
      if (reach < box_.right - width * ahead) return;
      _next = Timer(_pause, () {
        _goTo(
          Offset(
            min(reach - width * _behind, end + width * _margin - width),
            box_.top,
          ),
        );
      });
    } else {
      // Written beside the text: there is no line to begin again.
      if (_lineStart + width * 0.6 > end) return;
      if (reach < end - width * _lastWord) return;
      _next = Timer(_linePause, newLine);
    }
  }

  /// To the beginning of the next line, also on the next page. False if
  /// there is none.
  bool newLine() {
    final slot = _slot;
    if (slot == null) return false;
    final text = textOf(slot), box = _place;
    var to = Offset(_lineStart, box.top + line);
    if (to.dy + box.height / 2 > max(text.bottom, slot.rect.bottom - line)) {
      final pages = [
        for (final page in layout().slots)
          if (!page.isAttached) page,
      ];
      final at = pages.indexWhere((page) => page.pageId == slot.pageId);
      if (at < 0 || at + 1 >= pages.length) return false;
      final next = pages[at + 1];
      to = Offset(
        _lineStart - slot.rect.left + next.rect.left,
        textOf(next).top + line / 2 - box.height / 2,
      );
    }
    _lineStart = to.dx;
    _lineMiddle = to.dy + box.height / 2;
    _goTo(to);
    return true;
  }

  /// A piece back or ahead on the same line; at its end, the next line.
  void step(int way) {
    final slot = _slot;
    if (slot == null) return;
    final text = textOf(slot), box = _place, width = box.width;
    if (way > 0 && box.right >= text.right - width * 0.02) {
      newLine();
      return;
    }
    final to = box.left + way * width * (1 - _behind);
    _goTo(
      Offset(
        way > 0
            ? min(to, text.right + width * _margin - width)
            : max(to, text.left - width * _margin),
        box.top,
      ),
    );
  }

  // ---- Moving it ----

  /// To write at [world], a point of a page.
  void focusOn(Offset world) {
    final to = Offset(world.dx - box.width * 0.1, world.dy - box.height / 2);
    _lineStart = to.dx;
    _lineMiddle = world.dy;
    _goTo(to);
  }

  /// By hand: [by] in the world.
  void moveBy(Offset by) {
    _stop();
    camera.goBack(box.topLeft + by, camera.scale);
  }

  /// As wide as [width] points, from the same corner.
  void resize(double width) {
    _stop();
    final scale = camera.viewSize.width / width.clamp(narrowest, widest);
    // Still the same line.
    _lineMiddle += (camera.viewSize.height / scale - box.height) / 2;
    camera.goBack(box.topLeft, scale);
  }

  /// Around the middle of its left side, where one writes.
  void zoomBy(double factor) {
    _stop();
    final width = (box.width / factor).clamp(narrowest, widest);
    camera.zoomAt(Offset(0, camera.viewSize.height / 2), box.width / width);
  }

  late final AnimationController _slide;
  Offset _from = Offset.zero, _to = Offset.zero;

  /// The camera moves by itself: it does not begin another line.
  var _sliding = false;

  void _goTo(Offset corner) {
    _next?.cancel();
    _reach = null;
    _from = camera.origin;
    _to = corner;
    _sliding = true;
    _slide.forward(from: 0);
    onFollow(corner & box.size);
  }

  void _onSlide() => camera.goBack(
    Offset.lerp(_from, _to, Curves.easeInOut.transform(_slide.value))!,
    camera.scale,
  );

  void _stop() {
    _next?.cancel();
    if (_slide.isAnimating) _slide.stop();
    _sliding = false;
  }

  void _onCamera() {
    if (_sliding) return;
    // Moved by hand: what was written before does not take it ahead.
    _reach = null;
    _next?.cancel();
    final left = box.left, middle = box.center.dy;
    if ((middle - _lineMiddle).abs() > line / 2) {
      _lineMiddle = middle;
      _lineStart = left;
    } else if (left < _lineStart) {
      _lineStart = left;
    }
  }

  // ---- The pen in the window ----

  @override
  Set<PointerDeviceKind>? get scrollDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.trackpad,
  };

  @override
  bool accepts(PointerDownEvent event) {
    final writes =
        event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus ||
        event.kind == PointerDeviceKind.mouse &&
            event.buttons == kPrimaryMouseButton;
    if (!writes) return false;
    // It is for handwriting: the other tools work on the page.
    if (!tools.tool.draws && tools.tool != PinTool.eraser) {
      tools.select(tools.lastPen);
    }
    return ink.accepts(event);
  }

  PageSlot? _writing;
  double _right = 0;

  @override
  void pointerDown(PointerDownEvent event, PageHit hit, double scale) {
    _stop();
    final erases =
        tools.tool == PinTool.eraser || InkController.wantsEraser(event);
    _writing = erases ? null : hit.slot;
    _right = hit.slot.rect.left + hit.point.dx;
    ink
      ..followsRuler = false
      ..pointerDown(event, hit, scale)
      ..followsRuler = true;
  }

  @override
  void pointerMove(PointerMoveEvent event, Offset pagePoint, double scale) {
    if (_writing case final slot?) {
      _right = max(_right, slot.rect.left + pagePoint.dx);
    }
    ink.pointerMove(event, pagePoint, scale);
  }

  @override
  void pointerUp(PointerEvent event) {
    ink.pointerUp(event);
    final wrote = _writing != null && event is! PointerCancelEvent;
    _writing = null;
    if (!wrote) return;
    _reach = max(_reach ?? _right, _right);
    _wrote();
  }

  /// Remembers how large it was.
  void save() =>
      stows.pinZoomWindowWidth.value = box.width.clamp(narrowest, widest);

  @override
  void dispose() {
    _next?.cancel();
    _slide.dispose();
    camera
      ..removeListener(_onCamera)
      ..dispose();
    ink.removeListener(notifyListeners);
    super.dispose();
  }
}
