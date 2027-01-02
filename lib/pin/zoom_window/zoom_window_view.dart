import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/editor/number_panel.dart';
import 'package:ping_notes/pin/viewport/pen_presence.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';
import 'package:ping_notes/pin/zoom_window/zoom_window.dart';

/// The window itself: a bar with its buttons, and under it the part of the
/// page to write on ([child]).
class ZoomWindowPanel extends StatefulWidget {
  const new({
    super.key,
    required this.window,
    required this.onClose,
    required this.onLastLine,
    required this.child,
  });

  final ZoomWindow window;
  final VoidCallback onClose;

  /// There is no line after this one.
  final VoidCallback onLastLine;
  final Widget child;

  static const _bar = 40.0;

  @override
  State<ZoomWindowPanel> createState() => _ZoomWindowPanelState();
}

class _ZoomWindowPanelState extends State<ZoomWindowPanel> {
  double? _dragged;

  ZoomWindow get _window => widget.window;

  Future<void> _pickLine(BuildContext context) async {
    final button = context.findRenderObject()! as RenderBox;
    const millimetre = 72 / 25.4;
    final square = _window.linesAt(_window.box.center)?.step;
    final picked = await showNumberPanel(
      context,
      anchor: button.localToGlobal(Offset.zero) & button.size,
      label: 'To the next line',
      value: _window.line / millimetre,
      unit: 'mm',
      usual: const [5, 6, 7, 8, 9, 10, 12, 15],
      other: square == null
          ? null
          : (
              unit: 'lines',
              size: square / millimetre,
              usual: const [1, 2, 3, 4],
            ),
      startsWithOther: true,
    );
    if (picked == null || picked <= 0 || !mounted) return;
    setState(
      () => stows.pinZoomWindowLine.value = picked.clamp(2, 100) * millimetre,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = ColorScheme.of(context);
    final most = MediaQuery.sizeOf(context).height * 0.55;
    final height = (_dragged ?? stows.pinZoomWindowHeight.value).clamp(
      120.0,
      most < 120 ? 120.0 : most,
    );
    Widget button(IconData icon, String label, VoidCallback onPressed) =>
        IconButton(
          tooltip: label,
          icon: Icon(icon, size: 20),
          visualDensity: VisualDensity.compact,
          onPressed: onPressed,
        );
    return Material(
      color: colors.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: ZoomWindowPanel._bar,
              child: LayoutBuilder(
                builder: (context, room) => Row(
                  children: [
                    // On narrow screens it scrolls.
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        // The buttons at the other end, and the handle.
                        maxWidth: (room.maxWidth - 4 * 48).clamp(0, 1e9),
                      ),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: ListenableBuilder(
                          listenable: _window,
                          builder: (context, _) => Row(
                            children: [
                              button(
                                Icons.chevron_left,
                                'Back',
                                () => _window.step(-1),
                              ),
                              button(
                                Icons.chevron_right,
                                'Ahead',
                                () => _window.step(1),
                              ),
                              button(Icons.keyboard_return, 'New line', () {
                                if (!_window.newLine()) widget.onLastLine();
                              }),
                              Builder(
                                builder: (context) => button(
                                  Icons.format_line_spacing,
                                  'How much lower the next line is',
                                  () => _pickLine(context),
                                ),
                              ),
                              IconButton(
                                tooltip: _window.advances
                                    ? 'Goes on by itself: on'
                                    : 'Goes on by itself: off',
                                icon: const Icon(Icons.fast_forward, size: 20),
                                visualDensity: VisualDensity.compact,
                                isSelected: _window.advances,
                                style: IconButton.styleFrom(
                                  backgroundColor: _window.advances
                                      ? colors.primaryContainer
                                      : null,
                                  foregroundColor: _window.advances
                                      ? colors.onPrimaryContainer
                                      : null,
                                ),
                                onPressed: () =>
                                    _window.advances = !_window.advances,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // Dragged up and down, it makes the window taller.
                    Expanded(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.resizeUpDown,
                        child: GestureDetector(
                          key: const ValueKey('zoom window height'),
                          behavior: HitTestBehavior.opaque,
                          onVerticalDragUpdate: (details) => setState(
                            () => _dragged = height - details.delta.dy,
                          ),
                          onVerticalDragEnd: (_) {
                            stows.pinZoomWindowHeight.value = height;
                            _dragged = null;
                          },
                          child: Center(
                            child: Container(
                              width: 36,
                              height: 4,
                              decoration: BoxDecoration(
                                color: colors.onSurfaceVariant.withValues(
                                  alpha: 0.5,
                                ),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    button(
                      Icons.zoom_out,
                      'Smaller',
                      () => _window.zoomBy(1 / 1.15),
                    ),
                    button(Icons.zoom_in, 'Larger', () => _window.zoomBy(1.15)),
                    button(
                      Icons.close,
                      'Close the zoom window',
                      widget.onClose,
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(
              height: height,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.child,
                  // Written here, it goes on.
                  IgnorePointer(
                    child: ListenableBuilder(
                      listenable: _window,
                      builder: (context, _) => !_window.advances
                          ? const SizedBox.shrink()
                          : const Align(
                              alignment: Alignment.centerRight,
                              child: FractionallySizedBox(
                                widthFactor: ZoomWindow.ahead,
                                heightFactor: 1,
                                child: ColoredBox(color: Color(0x142196F3)),
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The part of the page in the window, drawn on the page; it is dragged by
/// its tab, and resized by its corner.
class ZoomWindowBox extends StatelessWidget {
  const new({
    super.key,
    required this.window,
    required this.camera,
    required this.pen,
  });

  final ZoomWindow window;

  /// Of the pages.
  final ViewportCamera camera;
  final PenPresence pen;

  static const _color = Color(0xFF2196F3);
  static const _tab = Size(52, 26);
  static const _corner = 32.0;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([window.camera, camera]),
    builder: (context, _) {
      // Not laid out yet.
      if (window.camera.viewSize.isEmpty || camera.viewSize.isEmpty) {
        return const SizedBox.shrink();
      }
      final box = camera.rectToScreen(window.box);
      final view = Offset.zero & camera.viewSize;
      // Above the box, or inside it at the top of the view.
      final tab = Offset(
        box.left.clamp(0.0, (view.right - _tab.width).clamp(0, 1e9)),
        box.top - _tab.height < 0 ? box.top : box.top - _tab.height,
      );
      return Stack(
        children: [
          Positioned.fromRect(
            rect: box,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: _color.withValues(alpha: 0.05),
                  border: Border.all(color: _color, width: 1.5),
                ),
              ),
            ),
          ),
          Positioned(
            left: tab.dx,
            top: tab.dy,
            width: _tab.width,
            height: _tab.height,
            child: _Handle(
              key: const ValueKey('zoom window tab'),
              pen: pen,
              cursor: SystemMouseCursors.move,
              onDrag: (by) => window.moveBy(by / camera.scale),
              child: const DecoratedBox(
                decoration: BoxDecoration(
                  color: _color,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
                ),
                child: Icon(Icons.drag_handle, size: 18, color: Colors.white),
              ),
            ),
          ),
          Positioned(
            left: box.right - _corner / 2,
            top: box.bottom - _corner / 2,
            width: _corner,
            height: _corner,
            child: _Handle(
              key: const ValueKey('zoom window corner'),
              pen: pen,
              cursor: SystemMouseCursors.resizeUpLeftDownRight,
              onDrag: (by) =>
                  window.resize(window.box.width + by.dx / camera.scale),
              child: const Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: _color,
                    shape: BoxShape.circle,
                  ),
                  child: SizedBox.square(dimension: 14),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// Follows a finger, the pen or the mouse, but not the palm.
class _Handle extends StatelessWidget {
  const new({
    super.key,
    required this.pen,
    required this.cursor,
    required this.onDrag,
    required this.child,
  });

  final PenPresence pen;
  final MouseCursor cursor;
  final ValueChanged<Offset> onDrag;
  final Widget child;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: cursor,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onPanUpdate: (details) {
        if (details.kind == PointerDeviceKind.touch && pen.isNear) return;
        onDrag(details.delta);
      },
      child: child,
    ),
  );
}
