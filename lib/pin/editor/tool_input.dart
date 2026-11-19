import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/editor/ink_controller.dart';
import 'package:saber/pin/editor/markdown_editing.dart';
import 'package:saber/pin/editor/pin_tools.dart';
import 'package:saber/pin/editor/text_selection_controller.dart';
import 'package:saber/pin/viewport/page_layout.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

/// Sends each pointer to the input of the current tool: the Text tool
/// selects, the others draw or erase. The back of the pen and its side
/// buttons always erase, even with the Text tool.
class PinToolInput extends ChangeNotifier implements ViewportInput {
  new({
    required this.tools,
    required this.ink,
    required this.text,
    this.markdown,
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

  /// The current pointer belongs to [markdown].
  var _toMarkdown = false;

  /// The input that took the current pointer.
  ViewportInput? _target;

  bool get _textTool => tools.tool == PinTool.text;
  bool get _writeTool => tools.tool == PinTool.write && markdown != null;

  void _onToolChanged() {
    if (!_textTool) text.clear();
    if (!_writeTool) markdown?.stop();
  }

  @override
  Set<PointerDeviceKind>? get scrollDevices =>
      _textTool || _writeTool ? text.scrollDevices : ink.scrollDevices;

  @override
  bool accepts(PointerDownEvent event) {
    if (_writeTool && !InkController.wantsEraser(event)) {
      // Writing takes the pen and the mouse, like the Text tool.
      if (!text.accepts(event)) return false;
      _target = null;
      _toMarkdown = true;
      return true;
    }
    final ViewportInput target = _textTool && !InkController.wantsEraser(event)
        ? text
        : ink;
    if (!target.accepts(event)) return false;
    _target = target;
    return true;
  }

  /// The press hit a code block's copy button: nothing else happens.
  var _consumed = false;

  @override
  void pointerDown(PointerDownEvent event, PageHit hit, double scale) {
    _slot = hit.slot;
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
