import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/editor/ink_controller.dart';
import 'package:ping_notes/pin/editor/laser.dart';
import 'package:ping_notes/pin/editor/lasso_controller.dart';
import 'package:ping_notes/pin/editor/markdown_editing.dart';
import 'package:ping_notes/pin/editor/pin_tools.dart';
import 'package:ping_notes/pin/editor/text_selection_controller.dart';
import 'package:ping_notes/pin/ruler/ruler_controller.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

/// Sends each pointer to the input of the current tool: the Text tool
/// selects, the others draw or erase. The back of the pen and its side
/// buttons always erase, even with the Text tool.
class PinToolInput extends ChangeNotifier implements ViewportInput {
  new({
    required this.tools,
    required this.ink,
    required this.text,
    this.markdown,
    this.onPlacePostIt,
    this.onGuest,
    this.lasso,
    this.laser,
    this.camera,
    this.ruler,
  }) {
    tools.addListener(_onToolChanged);
    // The ink controller already forwards tool changes.
    ink.addListener(notifyListeners);
  }

  final PinToolState tools;
  final InkController ink;
  final TextSelectionController text;

  /// Writing Markdown with the Text tool (takes presses on text, blank
  /// pages, double clicks on PDF pages).
  final MarkdownEditing? markdown;

  final LassoController? lasso;
  final LaserController? laser;

  /// Where the pages are on screen: the Hand tool takes only the presses on
  /// what is picked, the others scroll.
  final ViewportCamera? camera;

  final RulerController? ruler;

  /// Whether a press moves the ruler: no tool gets it.
  bool movesRuler(PointerDownEvent event) =>
      !InkController.wantsEraser(event) &&
      (ruler?.takes(event, drawing: tools.tool.draws) ?? false);

  /// A tool that writes was used on a page only to read.
  final VoidCallback? onGuest;

  /// A click with the Post-it tool.
  final void Function(PageHit hit)? onPlacePostIt;

  /// Where the Post-it tool was pressed: a click puts one there, a drag or a
  /// cancelled press does not.
  ({PageHit hit, Offset position})? _placing;

  /// The current pointer belongs to [markdown].
  var _toMarkdown = false;

  /// The input that took the current pointer.
  ViewportInput? _target;

  bool get _textTool => tools.tool == PinTool.text;
  bool get _lassoTool => tools.tool == PinTool.lasso && lasso != null;
  bool get _laserTool => tools.tool == PinTool.laser && laser != null;
  bool get _handTool => tools.tool == PinTool.hand && lasso != null;
  bool get _postItTool => tools.tool == PinTool.postIt;
  bool get _writeTool => tools.tool == PinTool.write && markdown != null;

  void _onToolChanged() {
    if (!_textTool) text.clear();
    if (!_lassoTool && !_handTool) lasso?.clear();
    if (!_writeTool) markdown?.stop();
  }

  @override
  Set<PointerDeviceKind>? get scrollDevices =>
      _textTool || _writeTool || _postItTool || _lassoTool
      ? text.scrollDevices
      : ink.scrollDevices;

  @override
  bool accepts(PointerDownEvent event) {
    // The last press may have ended on a strip, without getting here.
    _toMarkdown = false;
    _consumed = false;
    if (movesRuler(event)) {
      _target = null;
      return false;
    }
    _placesPostIt = _postItTool && !InkController.wantsEraser(event);
    if (_placesPostIt) {
      _target = null;
      return text.accepts(event);
    }
    if (_writeTool && !InkController.wantsEraser(event)) {
      // Writing takes the pen and the mouse, like the Text tool.
      if (!text.accepts(event)) return false;
      _target = null;
      _toMarkdown = true;
      return true;
    }
    if (_handTool && !InkController.wantsEraser(event)) {
      if (!_onPicked(event)) return false;
      _target = lasso;
      return true;
    }
    final ViewportInput target = InkController.wantsEraser(event)
        ? ink
        : _textTool
        ? text
        : _lassoTool
        ? lasso!
        : _laserTool
        ? laser!
        : ink;
    if (!target.accepts(event)) return false;
    _target = target;
    return true;
  }

  /// Whether a press with the Hand tool, by any device, moves or resizes
  /// what is picked.
  bool _onPicked(PointerDownEvent event) {
    final lasso = this.lasso!, camera = this.camera;
    if (camera == null || !lasso.canChangePicked) return false;
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons != kPrimaryMouseButton) {
      return false;
    }
    final over = lasso.at(
      camera.toWorld(event.localPosition),
      camera.scale,
      touch: event.kind == PointerDeviceKind.touch,
    );
    return over.inside || over.corner != null;
  }

  /// The current pointer is the Post-it tool's.
  var _placesPostIt = false;

  /// The press hit a code block's copy button: nothing else happens.
  var _consumed = false;

  @override
  void pointerDown(PointerDownEvent event, PageHit hit, double scale) {
    _slot = hit.slot;
    if (ink.notebook.isGuest(hit.slot.pageId) &&
        _target is! LaserController &&
        _target is! LassoController &&
        _target is! TextSelectionController) {
      _consumed = true;
      if (markdown?.tryCopy(hit.slot.pageId, event.position) ?? false) return;
      markdown?.stop();
      onGuest?.call();
      return;
    }
    if (_placesPostIt) {
      _placing = (hit: hit, position: event.position);
      return;
    }
    if (markdown?.tryCopy(hit.slot.pageId, event.position) ?? false) {
      _consumed = true;
      return;
    }
    if (_toMarkdown) {
      markdown?.pointerDown(event, hit);
      return;
    }
    markdown?.stop(); // drawing or erasing ends the writing
    _target?.pointerDown(event, hit, scale);
  }

  PageSlot? _slot;

  @override
  void pointerMove(PointerMoveEvent event, Offset pagePoint, double scale) {
    if (_consumed) return;
    final slot = _slot;
    if (_toMarkdown && slot != null) {
      markdown?.pointerMove(event, (slot: slot, point: pagePoint));
      return;
    }
    _target?.pointerMove(event, pagePoint, scale);
  }

  @override
  void pointerUp(PointerEvent event) {
    if (_placesPostIt) {
      final placing = _placing;
      _placesPostIt = false;
      _placing = null;
      _slot = null;
      if (placing != null &&
          event is PointerUpEvent &&
          (event.position - placing.position).distance < kTouchSlop) {
        onPlacePostIt?.call(placing.hit);
      }
      return;
    }
    if (_consumed) {
      _consumed = false;
      _toMarkdown = false;
      _target = null;
      _slot = null;
      return;
    }
    if (_toMarkdown) {
      markdown?.pointerUp(event);
    } else {
      _target?.pointerUp(event);
    }
    _toMarkdown = false;
    _target = null;
    _slot = null;
  }

  @override
  void dispose() {
    tools.removeListener(_onToolChanged);
    ink.removeListener(notifyListeners);
    super.dispose();
  }
}
