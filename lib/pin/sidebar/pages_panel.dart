import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/elements/standard_elements.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/sidebar/page_commands.dart';
import 'package:saber/pin/sidebar/sidebar_button.dart';
import 'package:saber/pin/viewport/page_layout.dart';
import 'package:saber/pin/viewport/pdf/tile_cache.dart';
import 'package:saber/pin/viewport/pin_page_view.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

enum _PageAction { addBefore, addAfter, duplicate, bookmark, select, delete }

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
  });

  final OpenNotebook notebook;
  final TileCache tiles;
  final String Function(String asset) assetPath;
  final ValueListenable<NotebookPlace?> place;
  final void Function(NotebookPlace place) onOpen;
  final void Function(String message) onMessage;
  final Future<void> Function(Future<void> Function() change) keepingPlace;

  @override
  State<PagesPanel> createState() => _PagesPanelState();
}

class _PagesPanelState extends State<PagesPanel> {
  static const _maxWidth = 220.0;
  static const _sideSpace = 28.0;

  /// Below a thumbnail: its number, and the space to the next.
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
  double _width = 0;

  /// The top of each thumbnail, and the end of the last.
  List<double> _tops = const [];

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

  void _layOut(double width) {
    final thumbnail = min(_maxWidth, width - 2 * _sideSpace);
    if (thumbnail == _width && _tops.length == _ids.length + 1) return;
    _width = max(40, thumbnail);
    var y = 0.0;
    _tops = [0, for (final id in _ids) y += _heightOf(id) + _caption];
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
      if (mounted) widget.onMessage('Non duplicate: una pagina non si legge.');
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
      widget.onMessage('Un quaderno deve avere almeno una pagina.');
      return;
    }
    try {
      await widget.keepingPlace(() => _notebook.deletePages(targets.toSet()));
    } on Object {
      // Undo needs the pages in memory: one that cannot be read blocks it.
      if (mounted) widget.onMessage('Non eliminate: una pagina non si legge.');
      return;
    }
    widget.onMessage(
      targets.length == 1
          ? 'Pagina eliminata. Ctrl+Z la riporta.'
          : '${targets.length} pagine eliminate. Ctrl+Z le riporta.',
    );
  }

  void _onReorder(int from, int to) {
    final dragged = _ids[from];
    final move = pagesDraggedTo(
      _notebook.outline,
      _selected.contains(dragged) ? _selected : {dragged},
      from: from,
      to: to,
    );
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
          (_PageAction.addBefore, 'Aggiungi pagina prima'),
          (_PageAction.addAfter, 'Aggiungi pagina dopo'),
          (
            _PageAction.duplicate,
            many ? 'Duplica ${targets.length} pagine' : 'Duplica',
          ),
          if (!many) (_PageAction.bookmark, 'Aggiungi segnalibro'),
          if (!many)
            (
              _PageAction.select,
              _selected.contains(pageId) ? 'Deseleziona' : 'Seleziona',
            ),
          (
            _PageAction.delete,
            many ? 'Elimina ${targets.length} pagine' : 'Elimina',
          ),
        ])
          PopupMenuItem(value: action, child: Text(label)),
      ],
    );
    if (action != null && mounted) await _run(action, targets);
  }

  // ---- Build ----

  @override
  Widget build(BuildContext context) => Column(
    children: [
      _header(context),
      const Divider(height: 1),
      Expanded(
        child: LayoutBuilder(
          builder: (context, constraints) {
            _layOut(constraints.maxWidth);
            return ReorderableListView.builder(
              scrollController: _scroll,
              buildDefaultDragHandles: false,
              itemCount: _ids.length,
              itemExtentBuilder: (index, _) =>
                  index < _ids.length ? _tops[index + 1] - _tops[index] : null,
              onReorderItem: _onReorder,
              proxyDecorator: _proxy,
              itemBuilder: (context, index) => _item(context, index),
            );
          },
        ),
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
                    ? 'Pagina $number di ${_ids.length}'
                    : _selected.length == 1
                    ? '1 selezionata'
                    : '${_selected.length} selezionate',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_selected.isNotEmpty)
              SidebarButton(
                tooltip: 'Annulla selezione',
                icon: Icons.close,
                onPressed: () => setState(_selected.clear),
              ),
            if (!_notebook.readOnly) ...[
              SidebarButton(
                tooltip: 'Aggiungi pagina dopo',
                icon: Icons.note_add_outlined,
                onPressed: () => run(_PageAction.addAfter),
              ),
              SidebarButton(
                tooltip: 'Duplica',
                icon: Icons.copy_all_outlined,
                onPressed: () => run(_PageAction.duplicate),
              ),
              SidebarButton(
                tooltip: 'Elimina',
                icon: Icons.delete_outline,
                onPressed: () => run(_PageAction.delete),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The thumbnail under the pointer, with how many pages go with it.
  Widget _proxy(Widget child, int index, Animation<double> animation) {
    final count = _selected.contains(_ids[index]) ? _selected.length : 1;
    return Material(
      color: Colors.transparent,
      child: Opacity(
        opacity: 0.85,
        child: count == 1
            ? child
            : Badge.count(
                count: count,
                alignment: Alignment.topCenter,
                child: child,
              ),
      ),
    );
  }

  Widget _item(BuildContext context, int index) {
    final id = _ids[index];
    final colors = Theme.of(context).colorScheme;
    final selected = _selected.contains(id);
    final current = id == _current;
    final size = _notebook.pageSize(id);
    final height = _heightOf(id);
    // A very long page is shown whole, narrower than the others.
    final scale = min(_width / size.width, height / size.height);
    final thumbnail = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _onTap(id),
      onSecondaryTapUp: _notebook.readOnly
          ? null
          : (details) => unawaited(_openMenu(id, details.globalPosition)),
      child: Column(
        children: [
          SizedBox(
            height: height,
            child: Center(
              child: Container(
                width: size.width * scale,
                height: size.height * scale,
                foregroundDecoration: BoxDecoration(
                  color: selected
                      ? colors.primary.withValues(alpha: 0.18)
                      : null,
                  border: Border.all(
                    color: selected || current
                        ? colors.primary
                        : colors.outlineVariant,
                    width: selected || current ? 2.5 : 1,
                  ),
                ),
                child: IgnorePointer(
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
                ),
              ),
            ),
          ),
          SizedBox(
            height: _caption,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (_selected.isNotEmpty)
                  Checkbox(
                    value: selected,
                    visualDensity: VisualDensity.compact,
                    onChanged: (_) => _toggle(id),
                  ),
                Text(
                  '${index + 1}',
                  style: TextStyle(
                    color: current ? colors.primary : colors.onSurfaceVariant,
                    fontWeight: current ? FontWeight.w600 : null,
                  ),
                ),
                if (!_notebook.readOnly)
                  Builder(
                    builder: (context) => IconButton(
                      tooltip: 'Altro',
                      iconSize: 16,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 28,
                        height: 28,
                      ),
                      style: const ButtonStyle(
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(Icons.more_horiz),
                      onPressed: () {
                        final box = context.findRenderObject()! as RenderBox;
                        unawaited(
                          _openMenu(
                            id,
                            box.localToGlobal(box.size.center(Offset.zero)),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    // The mouse drags at once; a finger scrolls, and drags after a long
    // press.
    return ReorderableDelayedDragStartListener(
      key: ValueKey(id),
      index: index,
      enabled: !_notebook.readOnly,
      child: _MouseDragStartListener(
        index: index,
        enabled: !_notebook.readOnly,
        child: thumbnail,
      ),
    );
  }
}

class _MouseDragStartListener extends ReorderableDragStartListener {
  const new({
    required super.index,
    required super.child,
    required super.enabled,
  });

  @override
  MultiDragGestureRecognizer createRecognizer() =>
      ImmediateMultiDragGestureRecognizer(
        debugOwner: this,
        supportedDevices: const {PointerDeviceKind.mouse},
      );
}
