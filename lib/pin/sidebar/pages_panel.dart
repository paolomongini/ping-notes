import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/merge/conflict_bar.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/paper/paper_dialog.dart';
import 'package:ping_notes/pin/sheets/post_it.dart';
import 'package:ping_notes/pin/sidebar/page_commands.dart';
import 'package:ping_notes/pin/sidebar/sidebar_button.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_cache.dart';
import 'package:ping_notes/pin/viewport/pin_page_view.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

enum _PageAction {
  addBefore,
  addAfter,
  attachRight,
  attachLeft,
  paper,
  duplicate,
  bookmark,
  select,
  delete,
}

/// The pages as thumbnails: go to one, reorder by dragging, add, duplicate,
/// delete. A thumbnail is the page itself drawn small, so it is always up to
/// date.
class PagesPanel extends StatefulWidget {
  const new({
    super.key,
    required this.notebook,
    required this.tiles,
    required this.assetPath,
    required this.place,
    required this.onOpen,
    required this.onMessage,
    required this.keepingPlace,
    required this.onAttach,
  });

  final OpenNotebook notebook;
  final TileCache tiles;
  final String Function(String asset) assetPath;
  final ValueListenable<NotebookPlace?> place;
  final void Function(NotebookPlace place) onOpen;
  final void Function(String message) onMessage;
  final Future<void> Function(Future<void> Function() change) keepingPlace;
  final void Function(String pageId, SheetSide side) onAttach;

  @override
  State<PagesPanel> createState() => _PagesPanelState();
}

class _PagesPanelState extends State<PagesPanel> {
  /// Thumbnail widths to choose from.
  static const _sizes = [64.0, 90.0, 120.0, 170.0, 230.0, 320.0, 440.0];

  /// Around each thumbnail.
  static const _gap = 8.0;

  /// Below a thumbnail: its number, and the space to the next one.
  static const _caption = 34.0;

  final _scroll = ScrollController();

  /// Layout (order and sizes) the lists below were made from: the notebook
  /// also notifies on every stroke, which must not rebuild them.
  late int _layoutVersion;
  late List<String> _ids;

  final _selected = <String>{};

  /// Where a Shift+click starts from.
  String? _anchor;
  String? _current;

  // ---- Layout: one column of thumbnails, each [_width] wide at most ----

  /// The chosen size; what fits may be less.
  var _size = _nearestSize(stows.pinPageThumbnailSize.value);
  double _panelWidth = 0;
  double _width = 0;

  /// The top of each thumbnail, and the end of the last.
  List<double> _tops = const [];

  static double _nearestSize(double wanted) =>
      _sizes.reduce((a, b) => (a - wanted).abs() <= (b - wanted).abs() ? a : b);

  // ---- Dragging ----

  /// Where the dragged pages would go: before page [gap], shown at the side
  /// of the page at [index].
  ({int gap, int index})? _drop;

  /// The pointer while dragging, in the list's own coordinates.
  Offset? _dragAt;
  Timer? _autoScroll;

  OpenNotebook get _notebook => widget.notebook;

  /// What the commands act on, in reading order.
  List<String> get _targets =>
      _selected.isEmpty ? [?_current] : _ids.where(_selected.contains).toList();

  @override
  void initState() {
    super.initState();
    _refresh();
    _current = widget.place.value?.pageId;
    _notebook.addListener(_onNotebookChanged);
    widget.place.addListener(_onMoved);
    WidgetsBinding.instance.addPostFrameCallback((_) => _showCurrent());
  }

  @override
  void didUpdateWidget(PagesPanel old) {
    super.didUpdateWidget(old);
    if (old.notebook != _notebook) {
      old.notebook.removeListener(_onNotebookChanged);
      _notebook.addListener(_onNotebookChanged);
      _refresh();
    }
    if (old.place != widget.place) {
      old.place.removeListener(_onMoved);
      widget.place.addListener(_onMoved);
    }
  }

  @override
  void dispose() {
    _notebook.removeListener(_onNotebookChanged);
    widget.place.removeListener(_onMoved);
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onNotebookChanged() {
    if (_notebook.layoutVersion != _layoutVersion) setState(_refresh);
  }

  void _refresh() {
    _layoutVersion = _notebook.layoutVersion;
    _ids = _notebook.outline.pageIds.toList();
    _selected.retainAll(_ids);
    if (!_ids.contains(_anchor)) _anchor = null;
    _tops = const [];
  }

  void _onMoved() {
    final page = widget.place.value?.pageId;
    if (page == _current) return;
    setState(() => _current = page);
    _showCurrent();
  }

  /// Scrolls the thumbnails, if needed, to the page being looked at.
  void _showCurrent() {
    if (!mounted || !_scroll.hasClients) return;
    final index = _ids.indexOf(_current ?? '');
    if (index < 0 || index + 1 >= _tops.length) return;
    final position = _scroll.position;
    final top = _tops[index], bottom = _tops[index + 1];
    final view = position.viewportDimension;
    if (top >= position.pixels && bottom <= position.pixels + view) return;
    final target = top < position.pixels || bottom - top > view
        ? top
        : bottom - view;
    _scroll.jumpTo(target.clamp(0, position.maxScrollExtent).toDouble());
  }

  double _heightOf(String pageId) {
    final size = _notebook.pageSize(pageId);
    // A very long page must not fill the list.
    final ratio = size.width <= 0 ? 1.0 : size.height / size.width;
    return _width * ratio.clamp(0.2, 2.0);
  }

  void _layOut(double panelWidth) {
    if (panelWidth == _panelWidth && _tops.isNotEmpty) return;
    _panelWidth = panelWidth;
    _width = max(40, min(_size, panelWidth - 2 * _gap));
    var y = 0.0;
    _tops = [0, for (final id in _ids) y += _heightOf(id) + _caption];
  }

  bool get _canGrow => _size < _sizes.last && _size + 2 * _gap < _panelWidth;

  /// Makes the thumbnails bigger ([by] = 1) or smaller (-1).
  void _resize(int by) {
    final index = _sizes.indexOf(_size) + by;
    if (index < 0 || index >= _sizes.length) return;
    setState(() {
      _size = _sizes[index];
      _tops = const [];
    });
    stows.pinPageThumbnailSize.value = _size;
    WidgetsBinding.instance.addPostFrameCallback((_) => _showCurrent());
  }

  // ---- Commands ----

  void _onTap(String pageId) {
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed) {
      final from = _ids.indexOf(_anchor ?? _current ?? pageId);
      final to = _ids.indexOf(pageId);
      if (from < 0 || to < 0) return;
      setState(
        () => _selected.addAll(_ids.sublist(min(from, to), max(from, to) + 1)),
      );
    } else if (keys.isControlPressed || keys.isMetaPressed) {
      _toggle(pageId);
    } else {
      setState(_selected.clear);
      _anchor = pageId;
      widget.onOpen((pageId: pageId, y: 0));
    }
  }

  void _toggle(String pageId) => setState(() {
    if (!_selected.remove(pageId)) _selected.add(pageId);
    _anchor = pageId;
  });

  Future<void> _run(_PageAction action, List<String> targets) async {
    if (targets.isEmpty) return;
    switch (action) {
      case _PageAction.addBefore || _PageAction.addAfter:
        final before = action == _PageAction.addBefore;
        final id = await addBlankPage(
          _notebook,
          before ? targets.first : targets.last,
          before: before,
        );
        if (id != null && mounted) widget.onOpen((pageId: id, y: 0));
      case _PageAction.attachRight:
        widget.onAttach(targets.first, SheetSide.right);
      case _PageAction.attachLeft:
        widget.onAttach(targets.first, SheetSide.left);
      case _PageAction.paper:
        await choosePaper(
          context,
          _notebook,
          targets,
          onMessage: widget.onMessage,
        );
      case _PageAction.duplicate:
        await _duplicate(targets);
      case _PageAction.bookmark:
        await addBookmarkAt(context, _notebook, (pageId: targets.first, y: 0));
      case _PageAction.select:
        _toggle(targets.first);
      case _PageAction.delete:
        await _delete(targets);
    }
  }

  Future<void> _duplicate(List<String> targets) async {
    final List<String> copies;
    try {
      copies = await _notebook.duplicatePages(
        targets.toSet(),
        standardElements,
      );
    } on Object {
      if (mounted) widget.onMessage('Not duplicated: a page cannot be read.');
      return;
    }
    if (!mounted || copies.isEmpty) return;
    setState(() {
      _selected.clear();
      if (copies.length > 1) _selected.addAll(copies);
    });
    widget.onOpen((pageId: copies.first, y: 0));
  }

  Future<void> _delete(List<String> targets) async {
    if (targets.length >= _ids.length) {
      widget.onMessage('A notebook needs at least one page.');
      return;
    }
    try {
      await widget.keepingPlace(() => _notebook.deletePages(targets.toSet()));
    } on Object {
      // Undo needs the pages in memory: one that cannot be read blocks it.
      if (mounted) widget.onMessage('Not deleted: a page cannot be read.');
      return;
    }
    widget.onMessage(
      targets.length == 1
          ? 'Page deleted. Ctrl+Z brings it back.'
          : '${targets.length} pages deleted. Ctrl+Z brings them back.',
    );
  }

  /// How near the edges a drag scrolls the list.
  static const _edge = 48.0;

  void _onDragMove(Offset global) {
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    _dragAt = box.globalToLocal(global);
    _updateDrop();
    final y = _dragAt!.dy;
    if (y < _edge || y > box.size.height - _edge) {
      _autoScroll ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _scrollAtEdge(box.size.height),
      );
    } else {
      _autoScroll?.cancel();
      _autoScroll = null;
    }
  }

  void _scrollAtEdge(double height) {
    final y = _dragAt?.dy;
    if (y == null || !_scroll.hasClients) return;
    // Faster the nearer to (or beyond) the edge.
    final into = y < _edge ? y - _edge : max(0, y - (height - _edge));
    final position = _scroll.position;
    final target = (position.pixels + into.clamp(-_edge, _edge) / 4).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return;
    _scroll.jumpTo(target);
    _updateDrop();
  }

  void _updateDrop() {
    final at = _dragAt;
    if (at == null || _ids.isEmpty || _tops.length < 2) return;
    final y = at.dy + _scroll.offset;
    final index = _tops
        .lastIndexWhere((top) => top <= y)
        .clamp(0, _tops.length - 2);
    final after = y > (_tops[index] + _tops[index + 1]) / 2;
    final drop = (gap: index + (after ? 1 : 0), index: index);
    if (drop != _drop) setState(() => _drop = drop);
  }

  void _endDrag() {
    _autoScroll?.cancel();
    _autoScroll = null;
    _dragAt = null;
    if (_drop != null) setState(() => _drop = null);
  }

  void _onDrop(Set<String> dragged) {
    final gap = _drop?.gap;
    _endDrag();
    if (gap == null) return;
    final move = pagesDroppedAt(_notebook.outline, dragged, gap);
    if (move == null) return;
    unawaited(
      widget.keepingPlace(
        () async => _notebook.movePages(move.pageIds, move.at),
      ),
    );
  }

  Future<void> _openMenu(String pageId, Offset global) async {
    final targets = _selected.contains(pageId) ? _targets : [pageId];
    final many = targets.length > 1;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu(
      context: context,
      position: RelativeRect.fromRect(
        overlay.globalToLocal(global) & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        for (final (action, label) in [
          (_PageAction.addBefore, 'Add page before'),
          (_PageAction.addAfter, 'Add page after'),
          if (!many) ...[
            (_PageAction.attachRight, 'Attach a sheet on the right'),
            (_PageAction.attachLeft, 'Attach a sheet on the left'),
          ],
          (_PageAction.paper, 'Paper…'),
          (
            _PageAction.duplicate,
            many ? 'Duplicate ${targets.length} pages' : 'Duplicate',
          ),
          if (!many) (_PageAction.bookmark, 'Add bookmark'),
          if (!many)
            (
              _PageAction.select,
              _selected.contains(pageId) ? 'Deselect' : 'Select',
            ),
          (
            _PageAction.delete,
            many ? 'Delete ${targets.length} pages' : 'Delete',
          ),
        ])
          PopupMenuItem(value: action, child: Text(label)),
      ],
    );
    if (action != null && mounted) await _run(action, targets);
  }

  // ---- Build ----

  final _listKey = GlobalKey();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _layOut(constraints.maxWidth);
      return Column(
        children: [
          _header(context),
          _zoomButtons(),
          const Divider(height: 1),
          Expanded(child: _list()),
        ],
      );
    },
  );

  Widget _list() => DragTarget<_DraggedPages>(
    key: _listKey,
    onMove: (details) => _onDragMove(details.offset),
    onLeave: (_) => _endDrag(),
    onAcceptWithDetails: (details) => _onDrop(details.data.ids),
    builder: (context, _, _) => ListView.builder(
      controller: _scroll,
      itemCount: _tops.length - 1,
      itemExtentBuilder: (index, _) =>
          index < _tops.length - 1 ? _tops[index + 1] - _tops[index] : null,
      itemBuilder: (context, index) => KeyedSubtree(
        key: ValueKey(_ids[index]),
        child: _item(context, index),
      ),
    ),
  );

  /// Above the list: at the bottom, messages would cover them.
  Widget _zoomButtons() => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      SidebarButton(
        tooltip: 'Smaller thumbnails',
        icon: Icons.zoom_out,
        onPressed: _size > _sizes.first ? () => _resize(-1) : null,
      ),
      const SizedBox(width: 8),
      SidebarButton(
        tooltip: 'Larger thumbnails',
        icon: Icons.zoom_in,
        onPressed: _canGrow ? () => _resize(1) : null,
      ),
    ],
  );

  Widget _header(BuildContext context) {
    void run(_PageAction action) => unawaited(_run(action, _targets));
    final number = _ids.indexOf(_current ?? '') + 1;
    return Padding(
      padding: const EdgeInsets.only(left: 12, right: 4, top: 3, bottom: 3),
      child: SizedBox(
        height: SidebarButton.size,
        child: Row(
          children: [
            Expanded(
              child: Text(
                _selected.isEmpty
                    ? 'Page $number of ${_ids.length}'
                    : _selected.length == 1
                    ? '1 selected'
                    : '${_selected.length} selected',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_selected.isNotEmpty)
              SidebarButton(
                tooltip: 'Clear selection',
                icon: Icons.close,
                onPressed: () => setState(_selected.clear),
              ),
            if (!_notebook.readOnly) ...[
              SidebarButton(
                tooltip: 'Add page after',
                icon: Icons.note_add_outlined,
                onPressed: () => run(_PageAction.addAfter),
              ),
              SidebarButton(
                tooltip: 'Duplicate',
                icon: Icons.copy_all_outlined,
                onPressed: () => run(_PageAction.duplicate),
              ),
              SidebarButton(
                tooltip: 'Delete',
                icon: Icons.delete_outline,
                onPressed: () => run(_PageAction.delete),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The page drawn small, [width] wide at most, with the strips of its
  /// sheets as they look closed.
  Widget _thumbnail(int index, double width) {
    final id = _ids[index];
    final size = _notebook.pageSize(id);
    // A very long page is shown whole, narrower than the others.
    final scale = min(
      width / size.width,
      _heightOf(id) * width / _width / size.height,
    );
    final page = IgnorePointer(
      child: RepaintBoundary(
        child: PinPageView(
          notebook: _notebook,
          info: PageViewInfo(
            slot: PageSlot(
              index: index,
              pageId: id,
              rect: Offset.zero & Size(size.width, size.height),
            ),
            scale: scale,
            // No sharp tiles: the low-resolution page is enough.
            visible: Rect.zero,
          ),
          tiles: widget.tiles,
          assetPath: widget.assetPath,
        ),
      ),
    );
    return SizedBox(
      width: size.width * scale,
      height: size.height * scale,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(child: page),
          ..._strips(id, size, scale),
        ],
      ),
    );
  }

  /// The closed sheets of page [id], in the space around its thumbnail, and
  /// its post-its.
  Iterable<Widget> _strips(String id, PageSize size, double scale) sync* {
    final attachments = _notebook.outline.attachments;
    if (!attachments.containsKey(id)) return;
    final layout = ContinuousLayout(
      [(id: id, size: size)],
      attachments: attachments,
      sizeOf: _notebook.pageSize,
    );
    final top = layout.slotOf(id)!.rect.top;
    // Still seen on the smallest thumbnails, and within [_gap].
    final width = (ContinuousLayout.stripWidth * scale).clamp(6.0, _gap - 1);
    for (final strip in layout.visibleNotes(layout.bounds)) {
      // The part on the page: the rest would cover the next thumbnails.
      final page = layout.slotOf(id)!.rect;
      if (!strip.note.overlaps(page)) continue;
      // For its color; one that cannot be read stays yellow.
      if (_notebook.loadedPage(strip.pageId) == null) {
        _notebook.page(strip.pageId).ignore();
      }
      final rect = strip.note.intersect(page).shift(-page.topLeft);
      yield Positioned(
        key: ValueKey(('postit', strip.pageId)),
        left: rect.left * scale,
        top: rect.top * scale,
        width: rect.width * scale,
        height: rect.height * scale,
        child: ValueListenableBuilder(
          valueListenable: _notebook.watchPage(strip.pageId),
          builder: (context, page, _) => DecoratedBox(
            decoration: BoxDecoration(
              color: postItColorOf(page)
                  .withValues(alpha: strip.attachment.opacity),
              border: Border.all(color: Colors.black26),
            ),
          ),
        ),
      );
    }
    for (final strip in layout.visibleStrips(layout.bounds)) {
      final onRight = strip.side == SheetSide.right;
      yield Positioned(
        key: ValueKey(('sheet', strip.pageId)),
        left: onRight ? size.width * scale + 1 : null,
        right: onRight ? null : size.width * scale + 1,
        top: (strip.rect.top - top) * scale,
        height: strip.rect.height * scale,
        width: width,
        child: DecoratedBox(
          decoration: BoxDecoration(
            // Stronger than the strip itself: here it is only a few pixels.
            color: const Color(0xffffd54f),
            border: Border.all(color: const Color(0xffb8902a)),
          ),
        ),
      );
    }
  }

  Widget _item(BuildContext context, int index) {
    final id = _ids[index];
    final colors = Theme.of(context).colorScheme;
    final selected = _selected.contains(id);
    final current = id == _current;
    final marked = selected || current;
    final page = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _onTap(id),
      onSecondaryTapUp: _notebook.readOnly
          ? null
          : (details) => unawaited(_openMenu(id, details.globalPosition)),
      child: Column(
        children: [
          SizedBox(
            height: _heightOf(id),
            width: double.infinity,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  foregroundDecoration: BoxDecoration(
                    color: selected
                        ? colors.primary.withValues(alpha: 0.18)
                        : null,
                    border: Border.all(
                      color: marked ? colors.primary : colors.outlineVariant,
                      width: marked ? 2.5 : 1,
                    ),
                  ),
                  child: _thumbnail(index, _width),
                ),
                if (_notebook.outline
                    .withAttached([id])
                    .any(_notebook.outline.conflicts.containsKey))
                  const Positioned(
                    right: _gap,
                    top: 2,
                    child: Tooltip(
                      message: 'In doubt: two devices changed the same things',
                      child: Icon(Icons.error, color: doubtColor),
                    ),
                  ),
                if (_selected.isNotEmpty)
                  Positioned(
                    left: _gap,
                    top: 0,
                    width: 28,
                    height: 28,
                    child: Checkbox(
                      value: selected,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onChanged: (_) => _toggle(id),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            height: _caption,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  '${index + 1}',
                  style: TextStyle(
                    color: current ? colors.primary : colors.onSurfaceVariant,
                    fontWeight: current ? FontWeight.w600 : null,
                  ),
                ),
                if (!_notebook.readOnly) _moreButton(id),
              ],
            ),
          ),
        ],
      ),
    );
    return Stack(
      children: [
        if (_notebook.readOnly) page else _draggable(index, page),
        if (_drop case final drop? when drop.index == index)
          _dropMarker(colors.primary, after: drop.gap > index),
      ],
    );
  }

  /// A line where the dragged pages would go.
  Widget _dropMarker(Color color, {required bool after}) {
    final line = IgnorePointer(child: ColoredBox(color: color));
    return Positioned(
      left: _gap,
      right: _gap,
      top: after ? null : 0,
      bottom: after ? 0 : null,
      height: 3,
      child: line,
    );
  }

  Widget _moreButton(String id) => Builder(
    builder: (context) => IconButton(
      tooltip: 'More',
      iconSize: 16,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 28, height: 28),
      style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      icon: const Icon(Icons.more_horiz),
      onPressed: () {
        final box = context.findRenderObject()! as RenderBox;
        unawaited(
          _openMenu(id, box.localToGlobal(box.size.center(Offset.zero))),
        );
      },
    ),
  );

  /// The mouse drags at once; a finger scrolls, and drags after a long
  /// press.
  Widget _draggable(int index, Widget child) {
    final id = _ids[index];
    final data = _DraggedPages(_selected.contains(id) ? {..._selected} : {id});
    final feedback = Transform.translate(
      offset: const Offset(12, 12),
      child: Opacity(
        opacity: 0.85,
        child: Badge.count(
          count: data.ids.length,
          isLabelVisible: data.ids.length > 1,
          child: _thumbnail(index, min(_width, 120)),
        ),
      ),
    );
    return LongPressDraggable<_DraggedPages>(
      data: data,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: feedback,
      onDragEnd: (_) => _endDrag(),
      child: _MouseDraggable(
        data: data,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: feedback,
        onDragEnd: (_) => _endDrag(),
        child: child,
      ),
    );
  }
}

/// Pages being dragged in the list.
final class _DraggedPages {
  const new(this.ids);
  final Set<String> ids;
}

class _MouseDraggable extends Draggable<_DraggedPages> {
  const new({
    required super.data,
    required super.feedback,
    required super.child,
    super.dragAnchorStrategy,
    super.onDragEnd,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => ImmediateMultiDragGestureRecognizer(
    supportedDevices: const {PointerDeviceKind.mouse},
    allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
  )..onStart = onStart;
}
