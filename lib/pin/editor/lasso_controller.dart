import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/tools/select.dart';
import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/elements/ink_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/placed_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/images/image_clipboard.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

/// Elements of one page picked with the lasso.
typedef LassoSelection = ({String pageId, Set<String> ids});

enum _Mode { loop, move, resize }

/// The Lasso tool: a loop (or a tap) picks strokes, images and free texts;
/// dragging them moves them, also to another page, sheet or post-it; the
/// corners resize them. Each is one undo step. The Hand tool uses it too, for
/// what a tap has picked.
///
/// What is inside a loop is decided as in Saber (see [Select]).
class LassoController extends ChangeNotifier implements ViewportInput {
  new({
    required this.notebook,
    required this.hidden,
    required this.slotOf,
    required this.targetAt,
    required this.heightOf,
    required this.assetPath,
    required this.putAsset,
    this.onMessage,
  }) {
    notebook.addListener(_onNotebookChanged);
  }

  final OpenNotebook notebook;

  /// Elements the pages do not draw: those being moved are drawn above.
  final ValueNotifier<Set<String>> hidden;

  /// Where a page is now; null if it is not shown.
  final PageSlot? Function(String pageId) slotOf;

  /// The page, sheet or post-it under a point of the world.
  final PageSlot? Function(Offset world) targetAt;

  /// How tall an element without a height of its own is drawn; null if it is
  /// not on screen. Asked only between frames.
  final double? Function(PinElement element) heightOf;

  /// The file of an asset of this notebook.
  final String Function(String asset) assetPath;

  /// Stores a file in this notebook and returns its asset name.
  final Future<String> Function(Uint8List bytes, String extension) putAsset;

  /// The last heights seen: what is being moved is not drawn on its page.
  final _heights = <String, double>{};

  double _height(PinElement element) => _heights[element.id] ?? 20;

  bool _measure(Iterable<PinElement> elements) {
    var changed = false;
    for (final element in elements) {
      final height = heightOf(element);
      if (height == null || height == _heights[element.id]) continue;
      _heights[element.id] = height;
      changed = true;
    }
    return changed;
  }

  /// Measures what is picked once it is drawn as it is now.
  void _measureLater() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_disposed || _mode != null || _live != null) return;
    if (_measure(picked)) notifyListeners();
  });

  final void Function(String message)? onMessage;

  LassoSelection? get selection => _selection;
  LassoSelection? _selection;

  /// The loop being drawn, in points of page [loopPageId].
  List<Offset> get loop => _loop;
  final _loop = <Offset>[];
  String? loopPageId;

  /// What a drag has done so far; null if there is none.
  PlacedTransform? get live => _live;
  PlacedTransform? _live;

  _Mode? _mode;

  /// The corner a resize pulls.
  Alignment _corner = Alignment.bottomRight;

  /// Where the pointer went down, in the world, and the box picked then.
  Offset _start = Offset.zero;
  Offset _pointer = Offset.zero;
  Rect _startBounds = Rect.zero;
  PageSlot? _downSlot;
  double _scale = 1;
  var _disposed = false;

  bool get isBusy => _mode != null;

  /// Not on a page only to read: there it can only be copied.
  bool get canChangePicked {
    final selection = _selection;
    return selection != null && notebook.canChange(selection.pageId);
  }

  @override
  void dispose() {
    _disposed = true;
    notebook.removeListener(_onNotebookChanged);
    super.dispose();
  }

  /// The elements picked, from the lowest to the one in front.
  List<PlacedElement> get picked {
    final selection = _selection;
    if (selection == null) return const [];
    return [
      for (final element
          in notebook.loadedPage(selection.pageId)?.elements ??
              const <PinElement>[])
        if (element is PlacedElement && selection.ids.contains(element.id))
          element,
    ];
  }

  /// The box around them, in page points, as it is during a drag.
  Rect? get bounds {
    final box = _boundsOf(picked);
    return box == null ? null : _live?.applyToRect(box) ?? box;
  }

  Rect? _boundsOf(Iterable<PlacedElement> elements) {
    Rect? box;
    for (final element in elements) {
      final own = element.boundsWith(_height(element));
      box = box?.expandToInclude(own) ?? own;
    }
    return box;
  }

  Rect? get worldBounds {
    final slot = slotOf(_selection?.pageId ?? '');
    return slot == null ? null : bounds?.shift(slot.rect.topLeft);
  }

  static const corners = [
    Alignment.bottomRight,
    Alignment.topLeft,
    Alignment.topRight,
    Alignment.bottomLeft,
  ];

  /// A corner that resizes, always as big on screen, and outside of the
  /// box: even a dot can be grabbed to move it.
  static Rect cornerOf(
    Rect box,
    double scale, [
    Alignment corner = Alignment.bottomRight,
  ]) => Rect.fromCircle(
    center: corner.withinRect(box) + Offset(corner.x, corner.y) * 10 / scale,
    radius: 10 / scale,
  );

  static double _around(double scale) => 6 / scale;

  /// Whether a press at [world] would move what is picked, or which corner it
  /// would pull. A finger reaches the corners from farther ([touch]).
  ({bool inside, Alignment? corner}) at(
    Offset world,
    double scale, {
    bool touch = false,
  }) {
    final box = worldBounds;
    if (box == null) return (inside: false, corner: null);
    Alignment? corner;
    for (final each in corners) {
      final spot = cornerOf(box, scale, each);
      if (spot.contains(world) ||
          touch &&
              !box.contains(world) &&
              spot.inflate(12 / scale).contains(world)) {
        corner = each;
        break;
      }
    }
    return (
      inside: box.inflate(_around(scale)).contains(world),
      corner: corner,
    );
  }

  void select(String pageId, Iterable<String> ids) {
    _selection = ids.isEmpty ? null : (pageId: pageId, ids: ids.toSet());
    _measureLater();
    notifyListeners();
  }

  void clear() {
    if (_selection == null && _mode == null) return;
    _reset();
    _selection = null;
    notifyListeners();
  }

  void _reset() {
    _mode = null;
    _live = null;
    _loop.clear();
    loopPageId = null;
    if (hidden.value.isNotEmpty) hidden.value = const {};
  }

  /// Undo, or something else, may have taken away what is picked.
  void _onNotebookChanged() {
    final selection = _selection;
    if (selection == null) return;
    final left = {for (final element in picked) element.id};
    if (left.length < selection.ids.length) {
      _reset();
      _selection = left.isEmpty ? null : (pageId: selection.pageId, ids: left);
    }
    _measureLater();
    notifyListeners();
  }

  // ---- Pointer ----

  @override
  Set<PointerDeviceKind>? get scrollDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.trackpad,
  };

  @override
  bool accepts(PointerDownEvent event) => switch (event.kind) {
    PointerDeviceKind.stylus => true,
    PointerDeviceKind.mouse => event.buttons == kPrimaryMouseButton,
    _ => false,
  };

  @override
  void pointerDown(PointerDownEvent event, PageHit hit, double scale) {
    _downSlot = null;
    // The last drop is waiting for its page.
    if (_live != null) return;
    _scale = scale;
    _downSlot = hit.slot;
    _start = _pointer = hit.slot.rect.topLeft + hit.point;
    final over = at(
      _start,
      scale,
      touch: event.kind == PointerDeviceKind.touch,
    );
    if (over.corner != null || over.inside) {
      _mode = over.corner != null ? _Mode.resize : _Mode.move;
      _corner = over.corner ?? _corner;
      _startBounds = bounds!;
      return;
    }
    _selection = null;
    if (notebook.loadedPage(hit.slot.pageId) != null) {
      _mode = _Mode.loop;
      loopPageId = hit.slot.pageId;
      _loop
        ..clear()
        ..add(hit.point);
    }
    notifyListeners();
  }

  @override
  void pointerMove(PointerMoveEvent event, Offset pagePoint, double scale) {
    final slot = _downSlot;
    if (_mode == null || slot == null) return;
    _pointer = slot.rect.topLeft + pagePoint;
    final moved = _pointer - _start;
    switch (_mode!) {
      case _Mode.loop:
        _loop.add(pagePoint);
      case _Mode.move || _Mode.resize when !canChangePicked:
        // Only to pick and copy.
        return;
      case _Mode.move:
        // A finger is never still: it may be a tap or a long press.
        final slop = event.kind == PointerDeviceKind.touch ? 8 : 3;
        if (_live == null && moved.distance * scale < slop) return;
        _live = PlacedTransform(shift: moved);
      case _Mode.resize:
        final box = _startBounds;
        // By its longer side: a flat line has almost no height to follow.
        final (side, now) = box.width >= box.height
            ? (box.width, box.width + moved.dx * _corner.x)
            : (box.height, box.height + moved.dy * _corner.y);
        if (side <= 0) return;
        var by = (now / side).clamp(min(1.0, 8 / side), 20.0).toDouble();
        for (final element in picked) {
          by = element.allowedScale(by);
        }
        _live = PlacedTransform(anchor: (-_corner).withinRect(box), scale: by);
    }
    if (_live != null && hidden.value.isEmpty) {
      hidden.value = {..._selection!.ids};
    }
    notifyListeners();
  }

  @override
  void pointerUp(PointerEvent event) {
    final mode = _mode, live = _live, pageId = loopPageId;
    final loop = [..._loop];
    if (event is PointerUpEvent && mode != null) {
      if (mode == _Mode.loop && pageId != null) {
        _reset();
        _pick(pageId, loop);
      } else if (live == null && mode == _Mode.move && _downSlot != null) {
        // A click inside the box, not a drag.
        final slot = _downSlot!;
        _reset();
        tap(slot.pageId, _start - slot.rect.topLeft, _scale);
      } else if (live != null) {
        unawaited(_commit(live, move: mode == _Mode.move));
        return;
      }
    }
    _reset();
    notifyListeners();
  }

  void _pick(String pageId, List<Offset> loop) {
    final page = notebook.loadedPage(pageId);
    if (page == null || loop.isEmpty) return;
    _measure(page.elements);
    final path = Path()..addPolygon(loop, true);
    final size = path.getBounds();
    if (size.longestSide * _scale < 6) {
      tap(pageId, loop.first, _scale);
      return;
    }
    select(pageId, [
      for (final element in page.elements)
        if (element is PlacedElement && element.isPlaced)
          if (element.lassoPoints(_height(element)) case final points
              when points.isNotEmpty &&
                  Select.polygonPercentInside(path, points) >
                      Select.minPercentInside)
            element.id,
    ]);
  }

  /// Picks the element in front at [point], or nothing.
  void tap(String pageId, Offset point, double scale) {
    // E.g. the palm while the pen drags.
    if (_mode != null || _live != null) return;
    final page = notebook.loadedPage(pageId);
    _measure(page?.elements ?? const []);
    final elements = page?.elements.reversed ?? const <PinElement>[];
    for (final element in [
      // Pages draw the ink above the rest, whatever the order.
      ...elements.whereType<InkElement>(),
      ...elements.where((e) => e is! InkElement),
    ]) {
      if (element is PlacedElement &&
          element.isPlaced &&
          element.hits(point, 6 / scale, _height(element))) {
        select(pageId, [element.id]);
        return;
      }
    }
    clear();
  }

  /// What a menu asked at [point] acts on: what is picked if it is there, or
  /// else the element in front.
  void pickAt(String pageId, Offset point, double scale) {
    final selection = _selection;
    if (selection?.pageId == pageId &&
        (bounds?.inflate(_around(scale)).contains(point) ?? false)) {
      return;
    }
    tap(pageId, point, scale);
  }

  Future<void> _commit(PlacedTransform live, {required bool move}) async {
    _mode = null;
    final selection = _selection!;
    final from = slotOf(selection.pageId);
    var to = move ? targetAt(_pointer) : from;
    if (from != null && to != null) {
      if (to.pageId != from.pageId) {
        try {
          await notebook.page(to.pageId);
        } on Object {
          onMessage?.call('This page cannot be read: not moved.');
          to = null;
        }
        if (_disposed || !identical(_live, live)) return;
      }
      // It may have gone away while the page was loading.
      if (to != null && picked.isNotEmpty) {
        _move(from, to, live, move: move);
      }
    }
    _reset();
    notifyListeners();
  }

  void _move(
    PageSlot from,
    PageSlot to,
    PlacedTransform live, {
    required bool move,
  }) {
    final elements = picked;
    var transform = live;
    if (move) {
      final shift = live.shift + from.rect.topLeft - to.rect.topLeft;
      final box = _boundsOf(elements)!.shift(shift);
      transform = PlacedTransform(shift: shift + _backOn(box, to.rect.size));
    }
    final changed = [for (final e in elements) e.transformed(transform)];
    for (final e in elements) {
      _heights[e.id] = _height(e) * transform.scale;
    }
    if (from.pageId == to.pageId) {
      notebook.updateElements(from.pageId, changed);
      return;
    }
    // Before the change: the old page has them no more.
    _selection = null;
    notebook.moveElements(from.pageId, to.pageId, changed);
    _selection = (pageId: to.pageId, ids: {for (final e in changed) e.id});
  }

  /// What to add for [box] to have a part on a page of [size] to grab.
  static Offset _backOn(Rect box, Size size) {
    const part = 12.0;
    double back(double start, double end, double size) =>
        end < part ? part - end : min(0, size - part - start);
    return Offset(
      back(box.left, box.right, size.width),
      back(box.top, box.bottom, size.height),
    );
  }

  // ---- Commands ----

  bool get _canChange => canChangePicked && _mode == null && _live == null;

  void delete() {
    final selection = _selection;
    if (selection == null || !_canChange) return;
    _selection = null;
    notebook.removeElements(selection.pageId, selection.ids);
    notifyListeners();
  }

  void duplicate() {
    if (!_canChange) return;
    final pageId = _selection!.pageId;
    _add(pageId, [
      for (final element in picked)
        _copyOf(
          element.transformed(const PlacedTransform(shift: Offset(14, 14))),
        ),
    ]);
  }

  /// Highlighters stay transparent. What has no color is left as it is.
  void recolor(Color color) {
    if (!_canChange) return;
    final changed = <PinElement>[
      for (final element in picked)
        if (element case final ColoredElement colored)
          colored.withColor(color.toARGB32()),
    ];
    if (changed.isNotEmpty) {
      notebook.updateElements(_selection!.pageId, changed);
    }
  }

  /// What was copied, and where the files of its images are.
  static ({String notebookId, List<Json> elements, Map<String, String> files})?
  _copied;

  /// Whether there is something to paste, copied here or in another notebook.
  static bool get canPaste => _copied != null;

  void copy() {
    final elements = picked;
    if (elements.isEmpty) return;
    _copied = (
      notebookId: notebook.outline.id,
      elements: [for (final element in elements) element.toJson()],
      files: {
        for (final element in elements)
          if (element is ImageElement) element.asset: assetPath(element.asset),
      },
    );
    ImageClipboard.instance.markObjects();
  }

  void cut() {
    if (!_canChange) return;
    copy();
    delete();
  }

  /// Pastes with the middle at [center] of page [pageId], and picks it.
  Future<void> paste(String pageId, Offset center) async {
    final copied = _copied;
    if (copied == null || !_canAddTo(pageId)) return;
    var elements = [
      for (final json in copied.elements)
        if (standardElements.decode(json) case final PlacedElement element)
          element,
    ];
    if (copied.notebookId != notebook.outline.id) {
      // The image files are in the other notebook.
      final missing = <String>{};
      for (final MapEntry(key: asset, value: path) in copied.files.entries) {
        try {
          final dot = asset.lastIndexOf('.');
          await putAsset(
            await File(path).readAsBytes(),
            asset.substring(dot + 1),
          );
        } on Object {
          missing.add(asset);
        }
      }
      if (_disposed || !_canAddTo(pageId)) return;
      if (missing.isNotEmpty) {
        elements = [
          for (final element in elements)
            if (element is! ImageElement || !missing.contains(element.asset))
              element,
        ];
        onMessage?.call('An image is not there any more: not pasted.');
      }
    }
    final box = _boundsOf(elements);
    if (box == null) return;
    final size = notebook.pageSize(pageId);
    final shift = center - box.center;
    final transform = PlacedTransform(
      shift: shift + _backOn(box.shift(shift), Size(size.width, size.height)),
    );
    _add(pageId, [for (final e in elements) _copyOf(e.transformed(transform))]);
  }

  bool _canAddTo(String pageId) =>
      notebook.canChange(pageId) &&
      _mode == null &&
      _live == null &&
      notebook.loadedPage(pageId) != null;

  /// Adds new [elements] to a page, as one undo step, and picks them.
  void insert(String pageId, List<PinElement> elements) {
    if (elements.isEmpty || !_canAddTo(pageId)) return;
    _add(pageId, elements);
  }

  void _add(String pageId, List<PinElement> elements) {
    notebook.addElements(pageId, elements);
    select(pageId, [for (final element in elements) element.id]);
  }

  static PinElement _copyOf(PinElement element) =>
      standardElements.decode({...element.toJson(), 'id': PinId.element()});
}
