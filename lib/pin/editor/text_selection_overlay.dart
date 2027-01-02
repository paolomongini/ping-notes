import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/editor/text_selection_controller.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

/// What the Text tool has picked: selected text or a text mark, with its
/// boxes in world coordinates (page offset applied).
({List<Rect> boxes, TextMarkStyle? markStyle})? _picked(
  ValueListenable<PinTextSelection?> selection,
  ValueListenable<SelectedMark?> selectedMark,
) {
  final text = selection.value;
  if (text != null) {
    final origin = text.slot.rect.topLeft;
    return (
      boxes: [for (final r in text.rects) r.shift(origin)],
      markStyle: null,
    );
  }
  final mark = selectedMark.value;
  if (mark != null) {
    final origin = mark.slot.rect.topLeft;
    return (
      boxes: [for (final r in mark.mark.rects) r.shift(origin)],
      markStyle: mark.mark.style,
    );
  }
  return null;
}

/// Paints the selected PDF text (filled) or the picked mark (outlined), in
/// screen coordinates.
class TextSelectionPainter extends CustomPainter {
  new({
    required this.selection,
    required this.selectedMark,
    required this.camera,
    required this.color,
  }) : super(repaint: Listenable.merge([selection, selectedMark, camera]));

  final ValueListenable<PinTextSelection?> selection;
  final ValueListenable<SelectedMark?> selectedMark;
  final ViewportCamera camera;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final picked = _picked(selection, selectedMark);
    if (picked == null) return;
    final paint = Paint()..color = color;
    if (picked.markStyle != null) {
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = color.withValues(alpha: 1);
    }
    for (final box in picked.boxes) {
      var rect = camera.rectToScreen(box);
      if (picked.markStyle != null) rect = rect.inflate(2);
      canvas.drawRect(rect, paint);
    }
  }

  @override
  bool shouldRepaint(TextSelectionPainter old) =>
      old.selection != selection ||
      old.selectedMark != selectedMark ||
      old.color != color ||
      old.camera != camera;
}

/// The small menu above selected text (copy, highlight, underline,
/// strike) or a picked mark (copy, change style, delete). Place it in a
/// [Stack] over the viewport: it fills the stack and lets pointers through
/// except on the menu itself.
class TextSelectionMenu extends StatelessWidget {
  const new({
    super.key,
    required this.selection,
    required this.selectedMark,
    required this.camera,
    required this.onCopy,
    required this.onMark,
    required this.onDelete,
    this.canEdit,
  });

  final ValueListenable<PinTextSelection?> selection;
  final ValueListenable<SelectedMark?> selectedMark;
  final ViewportCamera camera;
  final VoidCallback onCopy;

  /// Marks the selected text, or changes the picked mark, with a style.
  final void Function(TextMarkStyle style) onMark;

  /// Deletes the picked mark.
  final VoidCallback onDelete;

  /// Whether the page can be changed; if not, only Copy is offered.
  final bool Function(String pageId)? canEdit;

  static const _height = 40.0;
  static const _width = 380.0;

  static const _styles = {
    TextMarkStyle.highlight: (Icons.border_color_outlined, 'Highlight'),
    TextMarkStyle.underline: (Icons.format_underlined, 'Underline'),
    TextMarkStyle.strike: (Icons.format_strikethrough, 'Strikethrough'),
  };

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: ListenableBuilder(
      listenable: Listenable.merge([selection, selectedMark, camera]),
      // A Positioned must be a direct child of a Stack: hence this inner one.
      builder: (context, _) => Stack(children: [?_menu(context)]),
    ),
  );

  Widget? _menu(BuildContext context) {
    final picked = _picked(selection, selectedMark);
    if (picked == null || picked.boxes.isEmpty) return null;
    final slot = selection.value?.slot ?? selectedMark.value?.slot;
    final canEdit = slot == null || (this.canEdit?.call(slot.pageId) ?? true);
    final first = camera.rectToScreen(picked.boxes.first);
    final view = camera.viewSize;
    // Above the first line, or below it when there is no room.
    var top = first.top - _height - 8;
    if (top < 4) top = first.bottom + 8;
    if (top > view.height - _height || first.bottom < 0) return null;
    final left = first.left.clamp(
      4.0,
      (view.width - _width).clamp(4.0, double.infinity),
    );
    final colors = Theme.of(context).colorScheme;
    final markStyle = picked.markStyle;
    return Positioned(
      left: left,
      top: top,
      height: _height,
      child: Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton.icon(
              onPressed: onCopy,
              icon: const Icon(Icons.copy, size: 18),
              label: const Text('Copy'),
            ),
            if (canEdit)
              for (final MapEntry(key: style, value: (icon, label))
                  in _styles.entries)
                IconButton(
                  tooltip: label,
                  isSelected: style == markStyle,
                  style: IconButton.styleFrom(
                    backgroundColor: style == markStyle
                        ? colors.primaryContainer
                        : null,
                  ),
                  icon: Icon(icon, size: 20),
                  onPressed: () => onMark(style),
                ),
            if (canEdit && markStyle != null)
              IconButton(
                tooltip: 'Delete',
                icon: const Icon(Icons.delete_outline, size: 20),
                onPressed: onDelete,
              ),
          ],
        ),
      ),
    );
  }
}
