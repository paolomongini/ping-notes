import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/sidebar/outline_index.dart';
import 'package:saber/pin/sidebar/outline_rows.dart';
import 'package:saber/pin/sidebar/sidebar_dialogs.dart';

/// A point of the notebook: a page and a height on it, in points.
typedef NotebookPlace = ({String pageId, double y});

/// Bookmarks, the outlines inside the PDFs and Markdown headings in one tree
/// beside the pages, to move around the notebook. A view on [notebook], like the pages.
class NotebookSidebar extends StatefulWidget {
  const new({
    super.key,
    required this.notebook,
    required this.index,
    required this.place,
    required this.onOpen,
  });

  final OpenNotebook notebook;
  final OutlineIndex index;

  /// What is being looked at: the page and the height at the top of the
  /// view. A new bookmark goes there.
  final ValueListenable<NotebookPlace?> place;

  final void Function(NotebookPlace place) onOpen;

  @override
  State<NotebookSidebar> createState() => _NotebookSidebarState();
}

class _NotebookSidebarState extends State<NotebookSidebar> {
  final _collapsed = <String>{};
  var _settings = OutlineSettings.parse(
    order: stows.pinOutlineOrder.value,
    hidden: stows.pinOutlineHidden.value,
  );

  /// The outline the rows were made from: the notebook also notifies on
  /// every stroke, which must not rebuild the list.
  late NotebookOutline _outline;
  late Map<String, int> _pageNumbers;
  late List<({OutlineRow row, bool parent})> _rows;

  /// The row of the place being looked at (-1 = before them all).
  var _current = -1;

  OpenNotebook get _notebook => widget.notebook;

  @override
  void initState() {
    super.initState();
    _refresh();
    _listen(widget);
  }

  @override
  void didUpdateWidget(NotebookSidebar old) {
    super.didUpdateWidget(old);
    if (old.notebook == _notebook &&
        old.index == widget.index &&
        old.place == widget.place) {
      return;
    }
    _unlisten(old);
    _listen(widget);
    _refresh();
  }

  @override
  void dispose() {
    _unlisten(widget);
    super.dispose();
  }

  void _listen(NotebookSidebar widget) {
    widget.notebook.addListener(_onNotebookChanged);
    widget.index.addListener(_onIndexChanged);
    widget.place.addListener(_onMoved);
  }

  void _unlisten(NotebookSidebar widget) {
    widget.notebook.removeListener(_onNotebookChanged);
    widget.index.removeListener(_onIndexChanged);
    widget.place.removeListener(_onMoved);
  }

  void _onNotebookChanged() {
    if (!identical(_outline, _notebook.outline)) setState(_refresh);
  }

  void _onIndexChanged() => setState(_refresh);

  /// Scrolling rebuilds the list only when it reaches another row.
  void _onMoved() {
    final current = _findCurrent();
    if (current != _current) setState(() => _current = current);
  }

  void _refresh() {
    _outline = _notebook.outline;
    _pageNumbers = {
      for (final (index, id) in _outline.pageIds.indexed) id: index + 1,
    };
    _rows = visibleRows(
      outlineRows(
        _outline,
        shown: _settings.shown,
        headingsOf: widget.index.headingsOf,
        pdfEntriesOf: widget.index.pdfEntriesOf,
      ),
      _collapsed,
    );
    _current = _findCurrent();
  }

  /// The last row at or above the place: rows are in reading order.
  int _findCurrent() {
    final place = widget.place.value;
    final page = _pageNumbers[place?.pageId];
    if (place == null || page == null) return -1;
    // Rounding must not leave out the row that was just opened.
    final y = place.y + 1;
    var low = 0, high = _rows.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      final row = _rows[mid].row;
      if (row.page < page || (row.page == page && row.y <= y)) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low - 1;
  }

  // ---- Commands ----

  void _set({List<OutlineSource>? order, Set<OutlineSource>? hidden}) {
    setState(() {
      _settings = OutlineSettings(
        order: order ?? _settings.order,
        hidden: hidden ?? _settings.hidden,
      );
      _refresh();
    });
    stows.pinOutlineOrder.value = OutlineSettings.format(_settings.order);
    stows.pinOutlineHidden.value = OutlineSettings.format(_settings.hidden);
  }

  void _toggle(OutlineSource source) {
    final hidden = {..._settings.hidden};
    if (!hidden.remove(source)) hidden.add(source);
    _set(hidden: hidden);
  }

  void _reorder(int from, int to) {
    final order = [..._settings.order];
    order.insert(to, order.removeAt(from));
    _set(order: order);
  }

  Future<void> _addBookmark() async {
    final place = widget.place.value;
    if (place == null) return;
    final title = await askName(
      context,
      title: 'Nuovo segnalibro',
      initial: 'Pagina ${_pageNumbers[place.pageId] ?? ''}'.trim(),
    );
    // The page may have been deleted while the dialog was open.
    if (title == null || !mounted || !_outline.containsPage(place.pageId)) {
      return;
    }
    _notebook.addBookmark(
      Bookmark(
        id: PinId.bookmark(),
        pageId: place.pageId,
        title: title,
        y: place.y,
        level: levelForNew(_outline, place.pageId, place.y),
      ),
    );
  }

  /// Adds a page after the one on screen, with its size and paper (white
  /// after a PDF page).
  Future<void> _addPage() async {
    final from = widget.place.value?.pageId;
    if (from == null) return;
    PageBackground? paper;
    try {
      paper = (await _notebook.page(from)).background;
    } on Object {
      paper = null; // Unreadable page: white paper.
    }
    final at = _notebook.outline.positionOfPage(from);
    if (!mounted || at == null) return;
    final page = PageData(
      id: PinId.page(),
      size: _notebook.pageSize(from),
      background: paper is PatternBackground
          ? paper
          : const PatternBackground(),
    );
    _notebook.insertPages([page], Position(at.chapterId, at.index! + 1));
    widget.onOpen((pageId: page.id, y: 0));
  }

  void _shift(Bookmark bookmark, int by) {
    final levels = shiftedLevels(_outline, bookmark.id, by);
    if (levels != null) _notebook.setBookmarkLevels(levels);
  }

  Future<void> _rename(Bookmark bookmark) async {
    final title = await askName(
      context,
      title: 'Rinomina segnalibro',
      initial: bookmark.title,
    );
    if (title == null || !mounted) return;
    if (_outline.bookmarks.any((b) => b.id == bookmark.id)) {
      _notebook.renameBookmark(bookmark.id, title);
    }
  }

  void _remove(Bookmark bookmark) => _notebook.removeBookmark(
    bookmark.id,
    levels: levelsWithout(_outline, bookmark.id),
  );

  // ---- Build ----

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    child: Column(
      children: [
        _header(),
        const Divider(height: 1),
        Expanded(
          child: _rows.isEmpty
              ? _empty(context)
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemExtent: _RowTile.height,
                  itemCount: _rows.length,
                  itemBuilder: (context, index) => _row(index),
                ),
        ),
      ],
    ),
  );

  static const _buttonSize = 38.0;

  Widget _button(
    String tooltip,
    IconData icon,
    VoidCallback onPressed, {
    bool selected = false,
  }) => IconButton(
    tooltip: tooltip,
    iconSize: 20,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(
      width: _buttonSize,
      height: _buttonSize,
    ),
    style: IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      backgroundColor: selected
          ? Theme.of(context).colorScheme.secondaryContainer
          : null,
    ),
    isSelected: selected,
    icon: Icon(icon),
    onPressed: onPressed,
  );

  /// The sources, each shown or hidden by a click; dragging one changes
  /// which is stronger. Then the commands.
  Widget _header() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
    child: Row(
      children: [
        _button(
          'Mostra tutto',
          Icons.account_tree_outlined,
          () => _set(hidden: const {}),
          selected: _settings.hidden.isEmpty,
        ),
        const SizedBox(width: 4),
        SizedBox(
          width: _buttonSize * OutlineSource.values.length,
          height: _buttonSize,
          child: ReorderableListView.builder(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemExtent: _buttonSize,
            itemCount: _settings.order.length,
            onReorderItem: _reorder,
            itemBuilder: (context, index) {
              final source = _settings.order[index];
              return ReorderableDragStartListener(
                key: ValueKey(source),
                index: index,
                child: _button(
                  '${source.label}\nClic: mostra o nascondi. '
                  'Trascina: quello più a sinistra comanda.',
                  source.icon,
                  () => _toggle(source),
                  selected: !_settings.hidden.contains(source),
                ),
              );
            },
          ),
        ),
        const Spacer(),
        if (!_notebook.readOnly) ...[
          _button(
            'Aggiungi segnalibro qui',
            Icons.bookmark_add_outlined,
            () => unawaited(_addBookmark()),
          ),
          _button(
            'Aggiungi pagina dopo questa',
            Icons.note_add_outlined,
            () => unawaited(_addPage()),
          ),
        ],
      ],
    ),
  );

  Widget _empty(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        _settings.shown.isEmpty
            ? 'Accendi un simbolo qui sopra per vedere le sue voci'
            : 'Niente da mostrare',
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ),
  );

  Widget _row(int index) {
    final (:row, :parent) = _rows[index];
    final collapsed = _collapsed.contains(row.key);
    final bookmark = row is BookmarkRow && !_notebook.readOnly
        ? row.bookmark
        : null;
    return _RowTile(
      key: ValueKey(row.key),
      row: row,
      selected: index == _current,
      collapsed: parent ? collapsed : null,
      onToggle: () => setState(() {
        collapsed ? _collapsed.remove(row.key) : _collapsed.add(row.key);
        _refresh();
      }),
      onTap: () => widget.onOpen((pageId: row.pageId, y: row.y)),
      actions: bookmark == null
          ? null
          : () => (
              out: shiftedLevels(_outline, bookmark.id, -1) == null
                  ? null
                  : () => _shift(bookmark, -1),
              into: () => _shift(bookmark, 1),
              parent: parentWhenNested(_outline, bookmark.id)?.title,
              rename: () => unawaited(_rename(bookmark)),
              remove: () => _remove(bookmark),
            ),
    );
  }
}

extension on OutlineSource {
  String get label => switch (this) {
    OutlineSource.bookmarks => 'Segnalibri',
    OutlineSource.pdf => 'Indice del PDF',
    OutlineSource.headings => 'Titoli #',
  };

  IconData get icon => switch (this) {
    OutlineSource.bookmarks => Icons.bookmark_outline,
    OutlineSource.pdf => Icons.picture_as_pdf_outlined,
    OutlineSource.headings => Icons.tag,
  };
}

/// What can be done with a bookmark; null = not possible for this one.
typedef _BookmarkActions = ({
  VoidCallback? out,
  VoidCallback into,

  /// The name of the bookmark that `into` puts it in; null = none can.
  String? parent,
  VoidCallback rename,
  VoidCallback remove,
});

/// A line of the list. A bookmark has a menu (button or right click) and,
/// under the mouse, the arrows to nest it.
class _RowTile extends StatefulWidget {
  const new({
    super.key,
    required this.row,
    required this.selected,
    required this.collapsed,
    required this.onToggle,
    required this.onTap,
    required this.actions,
  });

  final OutlineRow row;
  final bool selected;

  /// Null if there is nothing inside it.
  final bool? collapsed;
  final VoidCallback onToggle;
  final VoidCallback onTap;

  /// Worked out only when needed (under the mouse, or for the menu).
  final _BookmarkActions Function()? actions;

  static const height = 38.0;

  /// Deep rows stop moving right, or their titles would have no room.
  static const _maxIndent = 7;

  @override
  State<_RowTile> createState() => _RowTileState();
}

class _RowTileState extends State<_RowTile> {
  var _hovered = false;

  static String _intoLabel(String? parent) => parent == null
      ? 'Nessun segnalibro in cui metterlo'
      : 'Rendi figlio di "$parent"';

  List<PopupMenuEntry<VoidCallback>> _entries() {
    final actions = widget.actions!();
    return [
      for (final (label, action) in [
        (
          _intoLabel(actions.parent),
          actions.parent == null ? null : actions.into,
        ),
        ('Porta fuori di un livello', actions.out),
        ('Rinomina', actions.rename),
        ('Elimina', actions.remove),
      ])
        PopupMenuItem(
          value: action,
          enabled: action != null,
          child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
        ),
    ];
  }

  Future<void> _openMenu(Offset global) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu(
      context: context,
      position: RelativeRect.fromRect(
        overlay.globalToLocal(global) & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: _entries(),
    );
    action?.call();
  }

  Widget _small(String tooltip, IconData icon, VoidCallback? onPressed) =>
      IconButton(
        tooltip: tooltip,
        iconSize: 18,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 26, height: 32),
        style: const ButtonStyle(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: Icon(icon),
        onPressed: onPressed,
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final row = widget.row;
    final collapsed = widget.collapsed;
    final arrows = _hovered ? widget.actions?.call() : null;
    return Material(
      color: widget.selected
          ? theme.colorScheme.secondaryContainer
          : Colors.transparent,
      child: InkWell(
        onTap: widget.onTap,
        onHover: (hovered) => setState(() => _hovered = hovered),
        onSecondaryTapUp: widget.actions == null
            ? null
            : (details) => unawaited(_openMenu(details.globalPosition)),
        child: Padding(
          padding: EdgeInsets.only(
            left: 2 + 14.0 * row.depth.clamp(0, _RowTile._maxIndent),
          ),
          child: Row(
            children: [
              if (collapsed == null)
                const SizedBox(width: 26)
              else
                _small(
                  collapsed ? 'Espandi' : 'Riduci',
                  collapsed ? Icons.chevron_right : Icons.expand_more,
                  widget.onToggle,
                ),
              Icon(
                switch (row) {
                  BookmarkRow() => Icons.bookmark,
                  FoundRow(:final source) => source.icon,
                },
                size: 15,
                color: row is BookmarkRow
                    ? theme.colorScheme.primary
                    : theme.colorScheme.outline,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  row.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (arrows != null) ...[
                _small(
                  'Porta fuori di un livello',
                  Icons.arrow_back,
                  arrows.out,
                ),
                _small(
                  _intoLabel(arrows.parent),
                  Icons.arrow_forward,
                  arrows.parent == null ? null : arrows.into,
                ),
              ] else
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text('${row.page}', style: theme.textTheme.bodySmall),
                ),
              if (widget.actions != null)
                SizedBox(
                  width: 28,
                  child: PopupMenuButton<VoidCallback>(
                    tooltip: 'Altro',
                    iconSize: 18,
                    padding: EdgeInsets.zero,
                    itemBuilder: (context) => _entries(),
                    onSelected: (action) => action(),
                  ),
                )
              else
                const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }
}
