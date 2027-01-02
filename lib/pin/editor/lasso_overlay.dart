import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/editor/lasso_controller.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

/// What the lasso shows above the pages: the elements being moved, the loop
/// and the frame around what is picked. In screen coordinates.
class LassoOverlay extends StatelessWidget {
  const new({
    super.key,
    required this.lasso,
    required this.camera,
    required this.buildElements,
  });

  final LassoController lasso;
  final ViewportCamera camera;

  /// Draws only the elements [ids] of the page of [slot], without its paper.
  final Widget Function(PageSlot slot, Set<String> ids) buildElements;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: lasso,
    builder: (context, _) {
      final live = lasso.live, selection = lasso.selection;
      final slot = selection == null ? null : lasso.slotOf(selection.pageId);
      return Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          if (live != null && slot != null)
            Positioned.fromRect(
              rect: camera.rectToScreen(slot.rect),
              child: Transform(
                transform: Matrix4.identity()
                  ..translateByDouble(
                    (live.anchor.dx * (1 - live.scale) + live.shift.dx) *
                        camera.scale,
                    (live.anchor.dy * (1 - live.scale) + live.shift.dy) *
                        camera.scale,
                    0,
                    1,
                  )
                  ..scaleByDouble(live.scale, live.scale, 1, 1),
                child: RepaintBoundary(
                  child: buildElements(slot, selection!.ids),
                ),
              ),
            ),
          CustomPaint(
            painter: _LassoPainter(
              lasso: lasso,
              camera: camera,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ],
      );
    },
  );
}

class _LassoPainter extends CustomPainter {
  new({required this.lasso, required this.camera, required this.color})
    : super(repaint: Listenable.merge([lasso, camera]));

  final LassoController lasso;
  final ViewportCamera camera;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final slot = lasso.slotOf(lasso.loopPageId ?? '');
    if (slot != null && lasso.loop.length > 1) {
      final path = Path()
        ..addPolygon([
          for (final point in lasso.loop)
            camera.toScreen(slot.rect.topLeft + point),
        ], true);
      canvas
        ..drawPath(path, Paint()..color = color.withValues(alpha: 0.08))
        ..drawPath(_dashed(path), line);
    }
    final box = lasso.worldBounds;
    if (box == null) return;
    final frame = camera.rectToScreen(box).inflate(4);
    canvas
      ..drawRect(frame, Paint()..color = color.withValues(alpha: 0.05))
      ..drawPath(_dashed(Path()..addRect(frame)), line);
    if (lasso.notebook.readOnly) return;
    for (final each in LassoController.corners) {
      final corner = camera
          .rectToScreen(LassoController.cornerOf(box, camera.scale, each))
          .center;
      canvas
        ..drawCircle(corner, 6, Paint()..color = Colors.white)
        ..drawCircle(corner, 6, line);
    }
  }

  static Path _dashed(Path path) {
    final dashes = Path();
    for (final ui.PathMetric metric in path.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += 9) {
        dashes.addPath(metric.extractPath(at, at + 5), Offset.zero);
      }
    }
    return dashes;
  }

  @override
  bool shouldRepaint(_LassoPainter old) =>
      old.lasso != lasso || old.camera != camera || old.color != color;
}

/// The small menu above what is picked. Place it in a [Stack] over the
/// viewport: it lets pointers through except on the menu itself.
class LassoMenu extends StatelessWidget {
  const new({super.key, required this.lasso, required this.camera});

  final LassoController lasso;
  final ViewportCamera camera;

  static const _height = 40.0;
  static const _width = 176.0;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: ListenableBuilder(
      listenable: Listenable.merge([lasso, camera]),
      builder: (context, _) => Stack(children: [?_menu(context)]),
    ),
  );

  Widget? _menu(BuildContext context) {
    final canChange = !lasso.notebook.readOnly;
    final box = lasso.worldBounds;
    if (box == null || lasso.isBusy || lasso.live != null) return null;
    final frame = camera.rectToScreen(box);
    final view = camera.viewSize;
    if (!frame.overlaps(Offset.zero & view)) return null;
    // Above it, or below when there is no room, or else at the top of it.
    var top = frame.top - _height - 22;
    if (top < 4) top = frame.bottom + 22;
    if (top > view.height - _height - 4) top = 4;
    return Positioned(
      left: frame.left.clamp(
        4.0,
        (view.width - _width).clamp(4.0, double.infinity),
      ),
      top: top,
      height: _height,
      child: Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (icon, label, action) in [
              if (canChange)
                (Icons.control_point_duplicate, 'Duplicate', lasso.duplicate),
              (Icons.copy, 'Copy (Ctrl+C)', lasso.copy),
              if (canChange) ...[
                (Icons.cut, 'Cut (Ctrl+X)', lasso.cut),
                (Icons.delete_outline, 'Delete (Del)', lasso.delete),
              ],
            ])
              IconButton(
                tooltip: label,
                icon: Icon(icon, size: 20),
                onPressed: action,
              ),
          ],
        ),
      ),
    );
  }
}
