import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/viewport/page_layout.dart';
import 'package:saber/pin/viewport/viewport_camera.dart';

/// What a page widget needs to know about how it is shown.
final class PageViewInfo {
  const new({required this.slot, required this.scale, required this.visible});

  final PageSlot slot;

  /// Screen (logical) pixels per point.
  final double scale;

  /// The part of the page on screen, in page points (empty if the page is
  /// only built ahead of scrolling).
  final Rect visible;

  String get pageId => slot.pageId;
}

/// Builds what is drawn for one page, sized to the page.
typedef PageBuilder = Widget Function(BuildContext context, PageViewInfo info);

/// Shows the pages of an [OpenNotebook] in a zoomable vertical column.
///
/// Only pages on screen (plus a margin) become widgets, so a notebook with
/// thousands of pages costs the same as one with ten.
class PinViewport extends StatefulWidget {
  const new({super.key, required this.notebook, this.pageBuilder, this.camera});

  final OpenNotebook notebook;

  /// Defaults to [PagePlaceholder].
  final PageBuilder? pageBuilder;

  /// Pass one to control or observe the view from outside.
  final ViewportCamera? camera;

  /// Extra world area around the screen whose pages are built ahead of
  /// scrolling, as a fraction of the screen height.
  static const prefetch = 0.5;

  @override
  State<PinViewport> createState() => PinViewportState();
}

class PinViewportState extends State<PinViewport>
    with SingleTickerProviderStateMixin {
  late ViewportCamera camera = widget.camera ?? ViewportCamera();
  ContinuousLayout? _layout;

  late final _inertia = AnimationController.unbounded(vsync: this);
  Offset _inertiaDirection = Offset.zero;
  double _inertiaLast = 0;

  double _gestureLastScale = 1;

  ContinuousLayout get layout => _layout ??= ContinuousLayout([
    for (final id in widget.notebook.outline.pageIds)
      (id: id, size: widget.notebook.pageSize(id)),
  ]);

  @override
  void initState() {
    super.initState();
    widget.notebook.addListener(_onNotebookChanged);
    _inertia.addListener(_onInertiaTick);
  }

  @override
  void didUpdateWidget(PinViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.notebook != widget.notebook) {
      oldWidget.notebook.removeListener(_onNotebookChanged);
      widget.notebook.addListener(_onNotebookChanged);
      _layout = null;
    }
    if (oldWidget.camera != widget.camera) {
      camera = widget.camera ?? ViewportCamera();
    }
  }

  @override
  void dispose() {
    widget.notebook.removeListener(_onNotebookChanged);
    _inertia.dispose();
    if (widget.camera == null) camera.dispose();
    super.dispose();
  }

  void _onNotebookChanged() => setState(() => _layout = null);

  // ---- Gestures ----

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    _stopInertia();
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed) {
      camera.zoomAt(
        event.localPosition,
        ViewportCamera.wheelZoomFactor(event.scrollDelta.dy),
      );
    } else if (keys.isShiftPressed) {
      camera.panByScreen(Offset(-event.scrollDelta.dy, 0));
    } else {
      camera.panByScreen(-event.scrollDelta);
    }
  }

  void _onScaleStart(ScaleStartDetails details) {
    _stopInertia();
    _gestureLastScale = 1;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    if (details.scale != _gestureLastScale) {
      camera.zoomAt(details.localFocalPoint, details.scale / _gestureLastScale);
      _gestureLastScale = details.scale;
    }
    camera.panByScreen(details.focalPointDelta);
  }

  void _onScaleEnd(ScaleEndDetails details) {
    final velocity = details.velocity.pixelsPerSecond;
    final speed = velocity.distance;
    if (speed < 50) return;
    _inertiaDirection = velocity / speed;
    _inertiaLast = 0;
    _inertia.animateWith(FrictionSimulation(0.135, 0, speed));
  }

  void _onInertiaTick() {
    final value = _inertia.value;
    camera.panByScreen(_inertiaDirection * (value - _inertiaLast));
    _inertiaLast = value;
  }

  void _stopInertia() {
    if (_inertia.isAnimating) _inertia.stop();
  }

  // ---- Build ----

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        camera.configure(constraints.biggest, layout.bounds);
        return ClipRect(
          child: ColoredBox(
            color: colors.surfaceContainerHighest,
            child: Listener(
              onPointerSignal: _onPointerSignal,
              onPointerDown: (_) => _stopInertia(),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onScaleStart: _onScaleStart,
                onScaleUpdate: _onScaleUpdate,
                onScaleEnd: _onScaleEnd,
                onDoubleTapDown: (details) =>
                    camera.fitWidth(focal: details.localPosition),
                onDoubleTap: () {},
                child: ListenableBuilder(
                  listenable: camera,
                  builder: (context, _) => _buildPages(context),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPages(BuildContext context) {
    final visible = camera.visibleWorld;
    final margin = visible.height * PinViewport.prefetch;
    final slots = layout.visible(
      Rect.fromLTRB(
        visible.left,
        visible.top - margin,
        visible.right,
        visible.bottom + margin,
      ),
    );
    final builder = widget.pageBuilder ?? _placeholder;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        for (final slot in slots)
          Positioned.fromRect(
            key: ValueKey(slot.pageId),
            rect: camera.rectToScreen(slot.rect),
            child: RepaintBoundary(
              child: builder(
                context,
                PageViewInfo(
                  slot: slot,
                  scale: camera.scale,
                  visible: _visibleInPage(slot.rect, visible),
                ),
              ),
            ),
          ),
      ],
    );
  }

  static Rect _visibleInPage(Rect page, Rect visibleWorld) {
    final overlap = page.intersect(visibleWorld);
    if (overlap.width <= 0 || overlap.height <= 0) return Rect.zero;
    return overlap.shift(-page.topLeft);
  }

  static Widget _placeholder(BuildContext context, PageViewInfo info) =>
      PagePlaceholder(number: info.slot.index + 1, scale: info.scale);
}

/// A blank sheet with its page number, used until a page's content is drawn.
class PagePlaceholder extends StatelessWidget {
  const new({super.key, required this.number, required this.scale});

  final int number;
  final double scale;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      color: Colors.white,
      boxShadow: [
        BoxShadow(
          color: Color(0x33000000),
          blurRadius: 6,
          offset: Offset(0, 2),
        ),
      ],
    ),
    child: Center(
      child: Text(
        '$number',
        style: TextStyle(color: Colors.black26, fontSize: max(8, 72 * scale)),
      ),
    ),
  );
}
