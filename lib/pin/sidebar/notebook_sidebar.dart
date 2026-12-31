import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/sidebar/outline_rows.dart';
import 'package:saber/pin/sidebar/sidebar_dialogs.dart';

/// A point of the notebook: a page and a height on it, in points.
typedef NotebookPlace = ({String pageId, double y});

enum _AddAction { page, chapterHere, chapterAtEnd, bookmark }

enum _RowAction { rename, up, down, into, out, delete }

/// The outline beside the pages: chapters and bookmarks, to move around the
/// notebook and to organise it. A view on [notebook], like the pages.
class NotebookSidebar extends StatefulWidget {
  const new({
    super.key,
    required this.notebook,
    required this.currentPage,
    required this.placeOnScreen,
    required this.onOpen,
    required this.onMessage,
    required this.beforeRemoving,
  });

  final OpenNotebook notebook;

  /// The page being looked at.
  final ValueListenable<String?> currentPage;

  /// The top of the view, where a new bookmark goes.
  final NotebookPlace? Function() placeOnScreen;

  final void Function(NotebookPlace place) onOpen;
  final void Function(String message) onMessage;

  /// Called before pages are deleted: whoever is editing them must stop.
  final VoidCallback beforeRemoving;

  @override
  State<NotebookSidebar> createState() => _NotebookSidebarState();
}

class _NotebookSidebarState extends State<NotebookSidebar> {
  final _collapsed = <String>{};
  var _onlyBookmarks = false;

  /// The outline the rows were made from: the notebook also notifies on
  /// every stroke, which must not rebuild the list.
  late NotebookOutline _outline;
  late List<OutlineRow> _rows;

  OpenNotebook get _notebook => widget.notebook;

  @override
  void initState() {
    super.initState();
    _refresh();
    _notebook.addListener(_onNotebookChanged);
  }

  @override
  void didUpdateWidget(NotebookSidebar old) {
    super.didUpdateWidget(old);
    if (old.notebook != _notebook) {
      old.notebook.removeListener(_onNotebookChanged);
      _notebook.addListener(_onNotebookChanged);
      _refresh();
    }
  }

  @override
  void dispose() {
    _notebook.removeListener(_onNotebookChanged);
    super.dispose();
  }

  void _onNotebookChanged() {
    if (identical(_outline, _notebook.outline)) return;
    setState(_refresh);
  }

  void _refresh() {
    _outline = _notebook.outline;
    _rows = outlineRows(
      _outline,
      collapsed: _collapsed,
      onlyBookmarks: _onlyBookmarks,
    );
  }

  // ---- Adding ----

  Future<void> _add(_AddAction action) async {
    final place = widget.placeOnScreen();
    switch (action) {
      case _AddAction.page:
        await _addPage(place);
      case _AddAction.chapterHere:
        await _splitChapter(place);
      case _AddAction.chapterAtEnd:
        final title = await _askName('Nuovo capitolo', 'Capitolo');
        if (title == null) return;
        final page = await _blankPageLike(_outline.pageIds.lastOrNull);
        if (!mounted) return;
        _notebook.addChapter(title, pages: [page]);
        widget.onOpen((pageId: page.id, y: 0));
      case _AddAction.bookmark:
        if (place == null) return;
        final number = _outline.pageIds.toList().indexOf(place.pageId) + 1;
        final title = await _askName('Nuovo segnalibro', 'Pagina $number');
        if (title == null || !_outline.containsPage(place.pageId)) return;
        _notebook.addBookmark(
          Bookmark(
            id: PinId.bookmark(),
            pageId: place.pageId,
            title: title,
            y: place.y,
          ),
        );
    }
  }

  Future<void> _addPage(NotebookPlace? place) async {
    final page = await _blankPageLike(place?.pageId);
    if (!mounted) return;
    final at = place == null ? null : _outline.positionOfPage(place.pageId);
    final chapter = _outline.chapters.lastOrNull;
    if (at != null) {
      _notebook.insertPages([page], Position(at.chapterId, at.index! + 1));
    } else if (chapter != null) {
      _notebook.insertPages([page], Position(chapter.id));
    } else {
      _notebook.addChapter(_outline.title, pages: [page]);
    }
    widget.onOpen((pageId: page.id, y: 0));
  }

  Future<void> _splitChapter(NotebookPlace? place) async {
    if (place == null) return;
    final at = _outline.positionOfPage(place.pageId);
    if (at == null) return;
    if (at.index == 0) {
      final title = _outline.findChapter(at.chapterId)!.title;
      widget.onMessage('Questa pagina è già l\'inizio di "$title".');
      return;
    }
    final title = await _askName('Nuovo capitolo da questa pagina', 'Capitolo');
    // The pages may have changed while the dialog was open.
    if (title == null) return;
    if ((_outline.positionOfPage(place.pageId)?.index ?? 0) == 0) return;
    _notebook.splitChapter(place.pageId, title);
  }

  /// A blank page with the size and paper of [pageId]; white if that page
  /// shows a PDF or cannot be read.
  Future<PageData> _blankPageLike(String? pageId) async {
    PageData? model;
    if (pageId != null) {
      try {
        model = await _notebook.page(pageId);
      } on Object {
        model = null;
      }
    }
    return PageData(
      id: PinId.page(),
      size: pageId == null ? PageSize.a4Portrait : _notebook.pageSize(pageId),
      background: switch (model?.background) {
        final PatternBackground pattern => pattern,
        _ => const PatternBackground(),
      },
    );
  }

  Future<String?> _askName(String title, String initial) async {
    final name = await askName(context, title: title, initial: initial);
    return mounted ? name : null;
  }

  // ---- Chapters and bookmarks ----

  Future<void> _onChapter(Chapter chapter, _RowAction action) async {
    switch (action) {
      case _RowAction.rename:
        final title = await _askName('Rinomina capitolo', chapter.title);
        if (title == null || _outline.findChapter(chapter.id) == null) return;
        _notebook.renameChapter(chapter.id, title);
      case _RowAction.up:
        _move(chapter, ChapterMove.up);
      case _RowAction.down:
        _move(chapter, ChapterMove.down);
      case _RowAction.into:
        _move(chapter, ChapterMove.into);
      case _RowAction.out:
        _move(chapter, ChapterMove.out);
      case _RowAction.delete:
        await _deleteChapter(chapter);
    }
  }

  void _move(Chapter chapter, ChapterMove move) {
    final target = chapterMoveTarget(_outline, chapter.id, move);
    if (target != null) _notebook.moveChapter(chapter.id, target);
  }

  Future<void> _deleteChapter(Chapter chapter) async {
    final pages = chapter.pageIds.length;
    final onlyTopLevel =
        _outline.chapters.length == 1 &&
        _outline.chapters.single.id == chapter.id;
    if (onlyTopLevel) {
      widget.onMessage('Non si può eliminare l\'unico capitolo del quaderno.');
      return;
    }
    var how = ChapterDeletion.keepPages;
    if (pages > 0) {
      final answer = await askChapterDeletion(
        context,
        title: chapter.title,
        pages: pages,
        canKeep: true,
        canDeletePages: pages < _outline.pageIds.length,
      );
      if (answer == null || !mounted) return;
      how = answer;
    }
    if (_outline.findChapter(chapter.id) == null) return;
    if (how == ChapterDeletion.keepPages) {
      _notebook.dissolveChapter(chapter.id);
      return;
    }
    widget.beforeRemoving();
    try {
      await _notebook.deleteChapter(chapter.id);
    } on Object {
      // Undo needs every page in memory: one that cannot be read blocks it.
      if (mounted) {
        widget.onMessage('Capitolo non eliminato: una pagina non si legge.');
      }
      return;
    }
    if (mounted) widget.onMessage('Capitolo eliminato. Ctrl+Z lo riporta.');
  }

  Future<void> _onBookmark(Bookmark bookmark, _RowAction action) async {
    bool exists() => _outline.bookmarks.any((b) => b.id == bookmark.id);
    if (action == _RowAction.delete) {
      if (exists()) _notebook.removeBookmark(bookmark.id);
      return;
    }
    final title = await _askName('Rinomina segnalibro', bookmark.title);
    if (title != null && exists()) {
      _notebook.renameBookmark(bookmark.id, title);
    }
  }

  // ---- Build ----

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    child: Column(
      children: [
        _header(context),
        const Divider(height: 1),
        Expanded(
          child: _rows.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _onlyBookmarks ? 'Nessun segnalibro' : 'Nessun capitolo',
                    ),
                  ),
                )
              : ValueListenableBuilder(
                  valueListenable: widget.currentPage,
                  builder: (context, pageId, _) {
                    final current = _currentChapter(pageId);
                    return ListView.builder(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: _rows.length,
                      itemBuilder: (context, index) => switch (_rows[index]) {
                        final ChapterRow row => _chapter(
                          context,
                          row,
                          current: row.chapter.id == current,
                        ),
                        final BookmarkRow row => _bookmark(context, row),
                      },
                    );
                  },
                ),
        ),
      ],
    ),
  );

  /// The chapter to highlight: the one holding [pageId] or, if it is inside
  /// a collapsed one, that one.
  String? _currentChapter(String? pageId) {
    if (pageId == null) return null;
    var id = _outline.positionOfPage(pageId)?.chapterId;
    var shown = id;
    while (id != null) {
      if (_collapsed.contains(id)) shown = id;
      id = _outline.placeOfChapter(id)?.parentId;
    }
    return shown;
  }

  Widget _header(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 16, right: 4),
    child: Row(
      children: [
        Expanded(
          child: Text('Indice', style: Theme.of(context).textTheme.titleMedium),
        ),
        IconButton(
          tooltip: 'Solo segnalibri',
          isSelected: _onlyBookmarks,
          icon: const Icon(Icons.bookmarks_outlined),
          selectedIcon: const Icon(Icons.bookmarks),
          onPressed: () => setState(() {
            _onlyBookmarks = !_onlyBookmarks;
            _refresh();
          }),
        ),
        if (!_notebook.readOnly)
          PopupMenuButton<_AddAction>(
            tooltip: 'Aggiungi',
            icon: const Icon(Icons.add),
            onSelected: (action) => unawaited(_add(action)),
            itemBuilder: (context) => [
              for (final (action, icon, label) in const [
                (
                  _AddAction.page,
                  Icons.note_add_outlined,
                  'Pagina dopo questa',
                ),
                (
                  _AddAction.bookmark,
                  Icons.bookmark_add_outlined,
                  'Segnalibro qui',
                ),
                (
                  _AddAction.chapterHere,
                  Icons.call_split,
                  'Capitolo da questa pagina',
                ),
                (
                  _AddAction.chapterAtEnd,
                  Icons.playlist_add,
                  'Capitolo in fondo',
                ),
              ])
                PopupMenuItem(
                  value: action,
                  child: Row(
                    children: [
                      Icon(icon, size: 20),
                      const SizedBox(width: 12),
                      Flexible(child: Text(label)),
                    ],
                  ),
                ),
            ],
          ),
      ],
    ),
  );

  Widget _chapter(
    BuildContext context,
    ChapterRow row, {
    required bool current,
  }) {
    final chapter = row.chapter;
    final collapsed = _collapsed.contains(chapter.id);
    return _RowTile(
      key: ValueKey(chapter.id),
      depth: row.depth,
      selected: current,
      bold: row.depth == 0,
      leading: row.collapsible
          ? IconButton(
              tooltip: collapsed ? 'Espandi' : 'Riduci',
              iconSize: 18,
              padding: EdgeInsets.zero,
              icon: Icon(collapsed ? Icons.chevron_right : Icons.expand_more),
              onPressed: () => setState(() {
                collapsed
                    ? _collapsed.remove(chapter.id)
                    : _collapsed.add(chapter.id);
                _refresh();
              }),
            )
          : null,
      title: chapter.title,
      page: row.firstPage,
      onTap: () {
        final pageId = chapter.pageIds.firstOrNull;
        if (pageId == null) {
          widget.onMessage('Questo capitolo non ha pagine.');
        } else {
          widget.onOpen((pageId: pageId, y: 0));
        }
      },
      menu: _notebook.readOnly
          ? null
          : () => [
              (_RowAction.rename, 'Rinomina', true),
              for (final (action, move) in const [
                (_RowAction.up, ChapterMove.up),
                (_RowAction.down, ChapterMove.down),
                (_RowAction.into, ChapterMove.into),
                (_RowAction.out, ChapterMove.out),
              ])
                (
                  action,
                  move.label,
                  chapterMoveTarget(_outline, chapter.id, move) != null,
                ),
              (_RowAction.delete, 'Elimina', true),
            ],
      onMenu: (action) => unawaited(_onChapter(chapter, action)),
    );
  }

  Widget _bookmark(BuildContext context, BookmarkRow row) {
    final bookmark = row.bookmark;
    return _RowTile(
      key: ValueKey(bookmark.id),
      depth: row.depth,
      leading: const Icon(Icons.bookmark, size: 16),
      title: bookmark.title,
      page: row.page,
      onTap: () => widget.onOpen((pageId: bookmark.pageId, y: bookmark.y)),
      menu: _notebook.readOnly
          ? null
          : () => const [
              (_RowAction.rename, 'Rinomina', true),
              (_RowAction.delete, 'Elimina', true),
            ],
      onMenu: (action) => unawaited(_onBookmark(bookmark, action)),
    );
  }
}

/// A line of the outline. Its menu opens with its button or a right click.
class _RowTile extends StatelessWidget {
  const new({
    super.key,
    required this.depth,
    required this.title,
    required this.page,
    required this.onTap,
    required this.menu,
    required this.onMenu,
    this.leading,
    this.selected = false,
    this.bold = false,
  });

  final int depth;
  final Widget? leading;
  final String title;
  final int? page;
  final bool selected;
  final bool bold;
  final VoidCallback onTap;

  /// The menu's entries (action, label, enabled), made when it opens.
  final List<(_RowAction, String, bool)> Function()? menu;
  final void Function(_RowAction action) onMenu;

  /// Deep chapters stop moving right, or their titles would have no room.
  static const _maxIndent = 6;

  List<PopupMenuEntry<_RowAction>> _entries() => [
    for (final (action, label, enabled) in menu!())
      PopupMenuItem(value: action, enabled: enabled, child: Text(label)),
  ];

  Future<void> _openMenu(BuildContext context, Offset global) async {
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
    if (action != null) onMenu(action);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: selected
          ? theme.colorScheme.secondaryContainer
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onSecondaryTapUp: menu == null
            ? null
            : (details) =>
                  unawaited(_openMenu(context, details.globalPosition)),
        child: Padding(
          padding: EdgeInsets.only(left: 4 + 14.0 * depth.clamp(0, _maxIndent)),
          child: SizedBox(
            height: 40,
            child: Row(
              children: [
                SizedBox(width: 32, child: Center(child: leading)),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: bold
                        ? const TextStyle(fontWeight: FontWeight.w600)
                        : null,
                  ),
                ),
                if (page != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text('$page', style: theme.textTheme.bodySmall),
                  ),
                if (menu != null)
                  PopupMenuButton<_RowAction>(
                    tooltip: 'Altro',
                    iconSize: 18,
                    padding: EdgeInsets.zero,
                    itemBuilder: (context) => _entries(),
                    onSelected: onMenu,
                  )
                else
                  const SizedBox(width: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
