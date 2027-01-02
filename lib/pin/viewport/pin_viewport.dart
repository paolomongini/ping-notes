import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/editor/tap_gestures.dart';
import 'package:ping_notes/pin/merge/versions_beside.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/sheets/sheet_strip_view.dart';
import 'package:ping_notes/pin/sheets/sheets_controller.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pen_presence.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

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

/// A point on a page, found from a screen position.
typedef PageHit = ({PageSlot slot, Offset point});

/// Receives the pointers the viewport does not use for scrolling, e.g. a
/// pen drawing. Positions are given in page points of the page hit when the
/// pointer went down (a stroke stays on the page it started on).
abstract class ViewportInput implements Listenable {
  /// Devices whose drags scroll and zoom; the others go to this input.
  /// Null means every device scrolls. A press of a device that scrolls comes
  /// here too if [accepts] takes it, and then it does not scroll.
  Set<PointerDeviceKind>? get scrollDevices;

  /// Whether this input takes over [event]'s pointer.
  bool accepts(PointerDownEvent event);

  void pointerDown(PointerDownEvent event, PageHit hit, double scale);
  void pointerMove(PointerMoveEvent event, Offset pagePoint, double scale);
  void pointerUp(PointerEvent event);
}

/// Shows the pages of an [OpenNotebook] in a zoomable vertical column.
///
/// Only pages on screen (plus a margin) become widgets, so a notebook with
/// thousands of pages costs the same as one with ten.
class PinViewport extends StatefulWidget {
  const new({
    super.key,
    required this.notebook,
    this.pageBuilder,
    this.camera,
    this.input,
    this.overlayBuilder,
    this.onTap,
    this.onDoubleTap,
    this.onFingerTaps,
    this.pen,
    this.takesTouch,
    this.onWheel,
    this.cursorAt,
    this.sheets,
    this.onMenu,
    this.menuOnLongPress,
    this.buildStrip,
    this.buildNoteStrip,
    this.versions,
  });

  /// The versions of the pages in doubt, shown beside them.
  final VersionsBeside? versions;

  /// Which sheets at the sides of the pages are open; null = none can be.
  final SheetsController? sheets;

  /// A right click on a page or a sheet.
  final void Function(PageHit hit, Offset global)? onMenu;

  /// Whether a finger held still asks for the menu too, with the current
  /// tool. Never a pen; nor a finger while a pen is down (it is the palm).
  final bool Function()? menuOnLongPress;

  /// The strip of a sheet, drawn at its place.
  final Widget Function(BuildContext context, SheetStrip strip, double scale)?
  buildStrip;

  /// The sticky side of a post-it, drawn at its place.
  final Widget Function(BuildContext context, PostItStrip strip, double scale)?
  buildNoteStrip;

  final OpenNotebook notebook;

  /// Defaults to [PagePlaceholder].
  final PageBuilder? pageBuilder;

  /// Pass one to control or observe the view from outside.
  final ViewportCamera? camera;

  /// Drawing and other tools.
  final ViewportInput? input;

  /// Drawn above the pages in screen coordinates (e.g. the live stroke).
  final Widget Function(BuildContext context, ViewportCamera camera)?
  overlayBuilder;

  /// A tap on a page by a device that scrolls (a finger; any device with
  /// the hand tool), e.g. to follow a link.
  final void Function(PageHit hit, Offset global)? onTap;

  /// Two taps by a device that scrolls; whether the tool has used them. If
  /// not, they fit the page to the width.
  final bool Function(PageHit hit, Offset global)? onDoubleTap;

  /// Two or three quick taps of one or more fingers, unless [onDoubleTap]
  /// took them; where they were, in the view. Without it two taps of one
  /// finger fit the width.
  final void Function(int fingers, int times, Offset at)? onFingerTaps;

  /// Shared with the other views of the same screen.
  final PenPresence? pen;

  /// Whether something above the pages takes this touch.
  final bool Function(PointerDownEvent event)? takesTouch;

  /// The wheel at a point of the view, before it scrolls or zooms; whether
  /// something there has used it.
  final bool Function(PointerScrollEvent event)? onWheel;

  /// The mouse cursor over a point of a page.
  final MouseCursor Function(PageHit hit)? cursorAt;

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

  ContinuousLayout get layout => _layout ??= _buildLayout();

  /// Of the last layout.
  Rect? _bounds;

  /// The place in the world of a point of the screen.
  Offset worldAt(Offset global) => camera.toWorld(
    (context.findRenderObject()! as RenderBox).globalToLocal(global),
  );

  ContinuousLayout _buildLayout() {
    final notebook = widget.notebook, sheets = widget.sheets;
    _layoutVersion = notebook.layoutVersion;
    final moving = sheets?.moving;
    final layout = ContinuousLayout(
      [
        for (final id in notebook.outline.pageIds)
          (id: id, size: notebook.pageSize(id)),
      ],
      attachments: sheets == null ? const {} : notebook.outline.attachments,
      sizeOf: (id) => sheets?.resizing[id] ?? notebook.pageSize(id),
      isOpen: sheets?.isOpen,
      isLifted: sheets?.isLifted,
      moving: moving,
      versionsOf: widget.versions?.beside,
      notesOnVersion: widget.versions?.notesOn,
      boundsWhileMoving: moving == null ? null : _bounds,
    );
    _bounds = layout.bounds;
    return layout;
  }

  @override
  void initState() {
    super.initState();
    widget.notebook.addListener(_onNotebookChanged);
    widget.input?.addListener(_onInputChanged);
    widget.sheets?.addListener(_relayout);
    _inertia.addListener(_onInertiaTick);
    _pen.addListener(_onPenDown);
  }

  /// The tool may change which devices scroll, and the cursor.
  void _onInputChanged() => setState(() => _cursor = MouseCursor.defer);

  @override
  void didUpdateWidget(PinViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.notebook != widget.notebook) {
      oldWidget.notebook.removeListener(_onNotebookChanged);
      widget.notebook.addListener(_onNotebookChanged);
      _layout = null;
    }
    if (oldWidget.input != widget.input) {
      oldWidget.input?.removeListener(_onInputChanged);
      widget.input?.addListener(_onInputChanged);
    }
    if (oldWidget.sheets != widget.sheets) {
      oldWidget.sheets?.removeListener(_relayout);
      widget.sheets?.addListener(_relayout);
      _layout = null;
    }
    if (oldWidget.camera != widget.camera) {
      camera = widget.camera ?? ViewportCamera();
    }
  }

  @override
  void dispose() {
    widget.notebook.removeListener(_onNotebookChanged);
    widget.input?.removeListener(_onInputChanged);
    widget.sheets?.removeListener(_relayout);
    _inertia.dispose();
    _pen.removeListener(_onPenDown);
    if (widget.pen == null) _pen.dispose();
    _landing?.cancel();
    _taps.dispose();
    if (widget.camera == null) camera.dispose();
    super.dispose();
  }

  int? _layoutVersion;

  /// Relayout only when pages move (outline or sizes), not on every edit:
  /// pages redraw themselves through [OpenNotebook.watchPage].
  void _onNotebookChanged() {
    if (widget.notebook.layoutVersion != _layoutVersion) _relayout();
  }

  void _relayout() {
    setState(() => _layout = null);
    // Another page may be on screen even if the camera stays where it is.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) camera.notifyConfigured();
    });
  }

  // ---- Tool input ----

  int? _toolPointer;
  PageSlot? _toolSlot;

  /// The last press went to the tool although its device scrolls: until the
  /// next one, the gestures that see it too do nothing.
  var _toolTookGesture = false;

  /// Where that press began, and whether it has moved since.
  Offset _toolStart = Offset.zero;
  var _toolMoved = false;

  // ---- The palm ----

  /// Fingers, or a palm, on the pages now.
  final _touches = <int>{};

  late final _pen = widget.pen ?? PenPresence();

  /// What touches the screen is the hand that holds the pen: until all of it
  /// is lifted, it does not scroll, zoom or tap. It is so if the pen is down,
  /// came down meanwhile, or was lifted just before.
  var _isPalm = false;

  /// What the view showed when the first finger came down, for a while: if
  /// the pen follows, it was the palm, and what it moved goes back.
  ({Offset origin, double scale})? _beforeTouch;
  Timer? _landing;
  static const _landingTime = Duration(milliseconds: 500);

  late final _taps = FingerTaps(
    onTaps: (fingers, times, at) {
      if (_isPalm || _toolTookGesture) return;
      widget.onFingerTaps?.call(fingers, times, at);
    },
    waitsForThird: (fingers) =>
        fingers == 2 && stows.pinTwoFingerTripleTap.value != TapAction.nothing,
  );

  static bool _isPen(PointerEvent event) =>
      event.kind == PointerDeviceKind.stylus ||
      event.kind == PointerDeviceKind.invertedStylus;

  void _watchPalmDown(PointerDownEvent event) {
    if (_isPen(event)) {
      // With the Hand tool the pen scrolls, like the fingers.
      if (widget.input?.scrollDevices?.contains(event.kind) ?? true) return;
      _pen.down(event.pointer);
    } else if (event.kind == PointerDeviceKind.touch) {
      if (_touches.isEmpty) {
        _isPalm = false;
        _beforeTouch = (origin: camera.origin, scale: camera.scale);
        _landing?.cancel();
        _landing = Timer(_landingTime, () => _beforeTouch = null);
      }
      _touches.add(event.pointer);
      if (_pen.isNear) _isPalm = true;
      _taps.down(
        event,
        counts:
            !(widget.takesTouch?.call(event) ?? false) &&
            !_onSheetControl(camera.toWorld(event.localPosition)),
      );
    }
  }

  void _watchPalmUp(PointerEvent event) {
    _taps.up(event);
    _touches.remove(event.pointer);
    _pen.up(event.pointer);
  }

  /// Here, or in another view.
  void _onPenDown() {
    _taps.cancel();
    if (_touches.isEmpty) return;
    _isPalm = true;
    if (_beforeTouch case (:final origin, :final scale)?) {
      camera.goBack(origin, scale);
    }
    _beforeTouch = null;
  }

  void _onPointerDown(PointerDownEvent event) {
    stopInertia();
    _watchPalmDown(event);
    final input = widget.input;
    if (input == null) return;
    if (_toolPointer != null) {
      // A second finger: they zoom, and what the first one did is undone.
      if (_toolTookGesture && event.kind == PointerDeviceKind.touch) {
        _cancelTool(event);
      }
      return;
    }
    _toolTookGesture = false;
    if (!input.accepts(event)) return;
    final world = camera.toWorld(event.localPosition);
    if (_onSheetControl(world)) return;
    final slot = layout.nearest(world);
    if (slot == null) return;
    _toolPointer = event.pointer;
    _toolSlot = slot;
    _toolTookGesture = input.scrollDevices?.contains(event.kind) ?? true;
    _toolStart = event.localPosition;
    _toolMoved = false;
    input.pointerDown(event, (
      slot: slot,
      point: _toPage(slot, event.localPosition),
    ), camera.scale);
  }

  void _cancelTool(PointerEvent event) {
    _toolPointer = null;
    _toolSlot = null;
    _toolTookGesture = false;
    widget.input?.pointerUp(PointerCancelEvent(kind: event.kind));
  }

  /// Whether [world] is on a strip or on the corner that resizes a sheet or
  /// a post-it: the tools do not act there.
  bool _onSheetControl(Offset world) {
    if (widget.buildNoteStrip != null) {
      final notes = layout.visibleNotes(world & const Size(1, 1));
      for (final note in notes.reversed) {
        if (note.rect.contains(world)) return true;
        if (note.lifted || !note.note.contains(world)) continue;
        // What is under this one cannot be reached here.
        return _noteCorner(note)?.contains(world) ?? false;
      }
    }
    if (widget.buildStrip == null) return false;
    for (final strip in layout.visibleStrips(world & const Size(1, 1))) {
      if (strip.rect.contains(world)) return true;
      final corner = cornerOf(strip);
      if (corner != null && corner.contains(world)) return true;
    }
    return false;
  }

  /// The corner that resizes the sheet of [strip], the same size on screen
  /// at any zoom; null if it is closed or cannot change.
  Rect? cornerOf(SheetStrip strip) {
    final sheet = strip.sheet;
    if (sheet == null || widget.input == null || widget.notebook.readOnly) {
      return null;
    }
    if (strip.side == SheetSide.right) return _rightCorner(sheet);
    final side = _cornerSide(sheet);
    return Rect.fromLTRB(
      sheet.left,
      sheet.bottom - side,
      sheet.left + side,
      sheet.bottom,
    );
  }

  double _cornerSide(Rect sheet) =>
      min(22 / camera.scale, sheet.shortestSide / 3);

  Rect _rightCorner(Rect sheet) {
    final side = _cornerSide(sheet);
    return Rect.fromLTRB(
      sheet.right - side,
      sheet.bottom - side,
      sheet.right,
      sheet.bottom,
    );
  }

  Rect? _noteCorner(PostItStrip note) =>
      note.lifted || widget.input == null || widget.notebook.readOnly
      ? null
      : _rightCorner(note.note);

  void _onPointerMove(PointerMoveEvent event) {
    _taps.move(event);
    final slot = _toolSlot;
    if (event.pointer != _toolPointer || slot == null) return;
    if ((event.localPosition - _toolStart).distance >= 8) _toolMoved = true;
    widget.input?.pointerMove(
      event,
      _toPage(slot, event.localPosition),
      camera.scale,
    );
  }

  void _onPointerEnd(PointerEvent event) {
    _watchPalmUp(event);
    if (event.pointer != _toolPointer) return;
    _toolPointer = null;
    _toolSlot = null;
    widget.input?.pointerUp(event);
  }

  Offset _toPage(PageSlot slot, Offset screen) =>
      camera.toWorld(screen) - slot.rect.topLeft;

  /// The page under [screen], if any (not the nearest one).
  PageHit? _hitAt(Offset screen) {
    final world = camera.toWorld(screen);
    final slot = layout.nearest(world);
    if (slot == null || !slot.rect.contains(world)) return null;
    return (slot: slot, point: world - slot.rect.topLeft);
  }

  /// Scrolls so that height [y] of page [pageId] (its start by default) is
  /// at the top of the view.
  void showPage(String pageId, {double y = 0}) {
    final slot = layout.slotOf(pageId);
    if (slot == null) return;
    stopInertia();
    camera.jumpTo(slot.rect.top + y - layout.gap / 2);
  }

  var _cursor = MouseCursor.defer;

  void _onHover(PointerHoverEvent event) {
    final cursorAt = widget.cursorAt;
    if (cursorAt == null) return;
    final hit = _hitAt(event.localPosition);
    final cursor = hit == null ? MouseCursor.defer : cursorAt(hit);
    if (cursor != _cursor) setState(() => _cursor = cursor);
  }

  void _onTapUp(TapUpDetails details) {
    if (_toolTookGesture || _isPalm) return;
    if (details.kind == PointerDeviceKind.touch && _taps.fingers > 1) return;
    final hit = _hitAt(details.localPosition);
    if (hit != null) widget.onTap?.call(hit, details.globalPosition);
  }

  void _onMenu(TapUpDetails details) {
    final hit = _hitAt(details.localPosition);
    if (hit != null) widget.onMenu!(hit, details.globalPosition);
  }

  void _onLongPress(LongPressStartDetails details) {
    if (_isPalm) return;
    if (_toolPointer != null) {
      if (!_toolTookGesture || _toolMoved) return;
      _cancelTool(const PointerCancelEvent(kind: PointerDeviceKind.touch));
    }
    final hit = _hitAt(details.localPosition);
    if (hit == null) return;
    Feedback.forLongPress(context);
    widget.onMenu!(hit, details.globalPosition);
  }

  // ---- Gestures ----

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final keys = HardwareKeyboard.instance;
    final zooms = keys.isControlPressed || keys.isMetaPressed;
    if (!zooms && (widget.onWheel?.call(event) ?? false)) return;
    stopInertia();
    if (zooms) {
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
    stopInertia();
    _gestureLastScale = 1;
    _dragged = Offset.zero;
    _onlyVertical = null;
  }

  /// With versions beside the pages there is room at the right everywhere: a
  /// drag that begins up or down does not go sideways, if the page fits.
  bool? _onlyVertical;
  Offset _dragged = Offset.zero;

  Offset _along(Offset delta) {
    if (!layout.hasVersions ||
        _gestureLastScale != 1 ||
        camera.visibleWorld.width < layout.column.width * 0.98) {
      return delta;
    }
    _dragged += delta;
    if (_onlyVertical == null && _dragged.distance >= 4) {
      _onlyVertical = _dragged.dy.abs() > 1.5 * _dragged.dx.abs();
    }
    return _onlyVertical ?? true ? Offset(0, delta.dy) : delta;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    if (_toolTookGesture || _isPalm) return;
    if (details.scale != _gestureLastScale) {
      camera.zoomAt(details.localFocalPoint, details.scale / _gestureLastScale);
      _gestureLastScale = details.scale;
    }
    camera.panByScreen(_along(details.focalPointDelta));
  }

  void _onScaleEnd(ScaleEndDetails details) {
    if (_toolTookGesture || _isPalm) return;
    final velocity = _along(details.velocity.pixelsPerSecond);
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

  /// Moves the view by [away], in the world, letting see where it goes.
  void glide(Offset away) {
    stopInertia();
    final distance = away.distance * camera.scale;
    if (distance == 0) return;
    _inertiaDirection = -away / away.distance;
    _inertiaLast = 0;
    _inertia.value = 0;
    _inertia.animateTo(
      distance,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeInOut,
    );
  }

  /// Stops the scrolling that goes on after a fling.
  void stopInertia() {
    if (_inertia.isAnimating) _inertia.stop();
  }

  // ---- Build ----

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (camera.configure(
          constraints.biggest,
          layout.bounds,
          column: layout.column,
          fit: layout.fitted,
        )) {
          // Whoever shows the zoom or the current page hears about it, but
          // not while building.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) camera.notifyConfigured();
          });
        }
        return ClipRect(
          child: ColoredBox(
            color: colors.surfaceContainerHighest,
            child: MouseRegion(
              cursor: _cursor,
              onHover: _onHover,
              child: Listener(
                onPointerSignal: _onPointerSignal,
                onPointerDown: _onPointerDown,
                // Two fingers on a trackpad always scroll.
                onPointerPanZoomStart: (_) =>
                    _toolTookGesture = _isPalm = false,
                onPointerMove: _onPointerMove,
                onPointerUp: _onPointerEnd,
                onPointerCancel: _onPointerEnd,
                child: GestureDetector(
                  // On its own: the tools take the mouse from the one below.
                  supportedDevices: const {PointerDeviceKind.mouse},
                  onSecondaryTapUp: widget.onMenu == null ? null : _onMenu,
                  child: GestureDetector(
                    supportedDevices: const {PointerDeviceKind.touch},
                    onLongPressStart:
                        widget.onMenu != null &&
                            widget.input != null &&
                            (widget.menuOnLongPress?.call() ?? false)
                        ? _onLongPress
                        : null,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          supportedDevices: widget.input?.scrollDevices,
                          onScaleStart: _onScaleStart,
                          onScaleUpdate: _onScaleUpdate,
                          onScaleEnd: _onScaleEnd,
                          onTapUp: widget.onTap == null ? null : _onTapUp,
                          onDoubleTapDown: (details) {
                            if (_toolTookGesture || _isPalm) return;
                            final hit = _hitAt(details.localPosition);
                            if (hit != null &&
                                (widget.onDoubleTap?.call(
                                      hit,
                                      details.globalPosition,
                                    ) ??
                                    false)) {
                              _taps.spoil();
                              return;
                            }
                            if (details.kind == PointerDeviceKind.touch &&
                                widget.onFingerTaps != null) {
                              return; // see [FingerTaps]
                            }
                            // A palm that settles looks like a double tap.
                            if (_pen.wasUsed &&
                                widget.input?.scrollDevices != null) {
                              return;
                            }
                            camera.fitWidth(focal: details.localPosition);
                          },
                          onDoubleTap: () {},
                          child: ListenableBuilder(
                            listenable: camera,
                            builder: (context, _) => Stack(
                              fit: StackFit.expand,
                              children: [
                                _buildPages(context),
                                if (widget.overlayBuilder case final overlay?)
                                  IgnorePointer(
                                    child: overlay(context, camera),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        // Above the pages' gestures: a tap on a strip is only
                        // for it, at once. Drags from a strip scroll as well.
                        if (widget.buildStrip case final build?)
                          GestureDetector(
                            supportedDevices: widget.input?.scrollDevices,
                            onScaleStart: _onScaleStart,
                            onScaleUpdate: _onScaleUpdate,
                            onScaleEnd: _onScaleEnd,
                            child: ListenableBuilder(
                              listenable: camera,
                              builder: (context, _) => Stack(
                                children: [
                                  for (final strip in layout.visibleStrips(
                                    camera.visibleWorld,
                                  ))
                                    ..._stripAndCorner(
                                      context,
                                      strip,
                                      layout.visibleNotes(camera.visibleWorld),
                                      build,
                                    ),
                                  if (widget.buildNoteStrip case final build?)
                                    ..._noteControls(context, build),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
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

  /// A strip or a corner at [world], without the parts under [above].
  Widget _control(
    Object key,
    Rect world,
    Iterable<PostItStrip> above,
    Widget child,
  ) {
    final rect = camera.rectToScreen(world);
    return Positioned.fromRect(
      key: ValueKey(key),
      rect: rect,
      child: ClipPath(
        clipper: _Uncovered([
          for (final note in above)
            if (!note.lifted && note.note.overlaps(world))
              camera.rectToScreen(note.note).shift(-rect.topLeft),
        ]),
        child: child,
      ),
    );
  }

  List<Widget> _stripAndCorner(
    BuildContext context,
    SheetStrip strip,
    List<PostItStrip> notes,
    Widget Function(BuildContext, SheetStrip, double) build,
  ) => [
    _control(
      ('strip', strip.pageId),
      strip.rect,
      notes,
      build(context, strip, camera.scale),
    ),
    if (cornerOf(strip) case final corner?)
      _control(
        ('corner', strip.pageId),
        corner,
        notes,
        SheetCorner(
          pageId: strip.pageId,
          onRight: strip.side == SheetSide.right,
          notebook: widget.notebook,
          sheets: widget.sheets!,
          scaleOf: () => camera.scale,
        ),
      ),
  ];

  /// The sticky sides and the corners of the post-its on screen, without the
  /// parts under other post-its.
  Iterable<Widget> _noteControls(
    BuildContext context,
    Widget Function(BuildContext, PostItStrip, double) build,
  ) sync* {
    final notes = layout.visibleNotes(camera.visibleWorld);
    for (final (index, note) in notes.indexed) {
      final above = notes.skip(index + 1);
      yield _control(
        ('sticky', note.pageId),
        note.rect,
        above,
        build(context, note, camera.scale),
      );
      if (_noteCorner(note) case final corner?) {
        yield _control(
          ('corner', note.pageId),
          corner,
          above,
          SheetCorner(
            pageId: note.pageId,
            onRight: true,
            notebook: widget.notebook,
            sheets: widget.sheets!,
            scaleOf: () => camera.scale,
          ),
        );
      }
    }
  }

  static Rect _visibleInPage(Rect page, Rect visibleWorld) {
    final overlap = page.intersect(visibleWorld);
    if (overlap.width <= 0 || overlap.height <= 0) return Rect.zero;
    return overlap.shift(-page.topLeft);
  }

  static Widget _placeholder(BuildContext context, PageViewInfo info) =>
      PagePlaceholder(number: info.slot.index + 1, scale: info.scale);
}

/// Leaves out what is under [covers]: not drawn, and not to be clicked.
class _Uncovered extends CustomClipper<Path> {
  const new(this.covers);

  final List<Rect> covers;

  @override
  Path getClip(Size size) {
    var path = Path()..addRect(Offset.zero & size);
    for (final cover in covers) {
      path = Path.combine(
        PathOperation.difference,
        path,
        Path()..addRect(cover),
      );
    }
    return path;
  }

  @override
  bool shouldReclip(_Uncovered old) => !listEquals(old.covers, covers);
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
