import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/editor/ink_controller.dart';
import 'package:saber/pin/editor/pin_tools.dart';
import 'package:saber/pin/editor/text_selection_controller.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

/// Sends each pointer to the input of the current tool: the Text tool
/// selects, the others draw or erase. The back of the pen and its side
/// buttons always erase, even with the Text tool.
class PinToolInput extends ChangeNotifier implements ViewportInput {
  new({required this.tools, required this.ink, required this.text}) {
    tools.addListener(_onToolChanged);
    // The ink controller already forwards tool changes.
    ink.addListener(notifyListeners);
  }

  final PinToolState tools;
  final InkController ink;
  final TextSelectionController text;

  /// The input that took the current pointer.
  ViewportInput? _target;

  bool get _textTool => tools.tool == PinTool.text;

  void _onToolChanged() {
    if (!_textTool) text.clear();
  }

  @override
  Set<PointerDeviceKind>? get scrollDevices =>
      _textTool ? text.scrollDevices : ink.scrollDevices;

  @override
  bool accepts(PointerDownEvent event) {
    final ViewportInput target = _textTool && !InkController.wantsEraser(event)
        ? text
        : ink;
    if (!target.accepts(event)) return false;
    _target = target;
    return true;
  }

  @override
  void pointerDown(PointerDownEvent event, PageHit hit, double scale) =>
      _target?.pointerDown(event, hit, scale);

  @override
  void pointerMove(PointerMoveEvent event, Offset pagePoint, double scale) =>
      _target?.pointerMove(event, pagePoint, scale);

  @override
  void pointerUp(PointerEvent event) {
    _target?.pointerUp(event);
    _target = null;
  }

  @override
  void dispose() {
    tools.removeListener(_onToolChanged);
    ink.removeListener(notifyListeners);
    super.dispose();
  }
}
