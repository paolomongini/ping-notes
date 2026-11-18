import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/editor/text_selection_controller.dart';
import 'package:saber/pin/viewport/viewport_camera.dart';

/// Paints the selected PDF text, in screen coordinates.
class TextSelectionPainter extends CustomPainter {
  new({required this.selection, required this.camera, required this.color})
    : super(repaint: Listenable.merge([selection, camera]));

  final ValueListenable<PdfTextSelection?> selection;
  final ViewportCamera camera;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final current = selection.value;
    if (current == null) return;
    final paint = Paint()..color = color;
    final origin = current.slot.rect.topLeft;
    for (final rect in current.rects) {
      canvas.drawRect(camera.rectToScreen(rect.shift(origin)), paint);
    }
  }

  @override
  bool shouldRepaint(TextSelectionPainter old) =>
      old.selection != selection || old.color != color || old.camera != camera;
}

/// The small menu above a text selection. Place it in a [Stack] over the
/// viewport: it fills the stack and lets pointers through except on the
/// menu itself.
class TextSelectionMenu extends StatelessWidget {
  const new({
    super.key,
    required this.selection,
    required this.camera,
    required this.onCopy,
  });

  final ValueListenable<PdfTextSelection?> selection;
  final ViewportCamera camera;
  final VoidCallback onCopy;

  static const _height = 40.0;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: ListenableBuilder(
      listenable: Listenable.merge([selection, camera]),
      // A Positioned must be a direct child of a Stack: hence this inner one.
      builder: (context, _) => Stack(children: [?_menu()]),
    ),
  );

  Widget? _menu() {
    final current = selection.value;
    final rects = current?.rects ?? const [];
    if (current == null || rects.isEmpty) return null;
    final first = camera.rectToScreen(
      rects.first.shift(current.slot.rect.topLeft),
    );
    final view = camera.viewSize;
    // Above the first line, or below it when there is no room.
    var top = first.top - _height - 8;
    if (top < 4) top = first.bottom + 8;
    if (top > view.height - _height || first.bottom < 0) return null;
    final left = first.left.clamp(
      4.0,
      (view.width - 120).clamp(4.0, double.infinity),
    );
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
              label: const Text('Copia'),
            ),
          ],
        ),
      ),
    );
  }
}
