import 'package:flutter/foundation.dart';
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/model/edit_history.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';

typedef PageLoader = Future<PageData> Function(String pageId);

/// The in-memory state of one open notebook, shared by every pane that
/// shows it.
///
/// All changes go through the command methods below. Each command updates
/// the model, records an undoable [NotebookEdit], marks what needs saving,
/// and notifies listeners: [OpenNotebook] itself for outline changes,
/// [watchPage] for a single page.
///
/// Pages are loaded on demand with [page]. Commands that change a page's
/// content need that page loaded first.
class OpenNotebook extends ChangeNotifier {
  new({
    required this._outline,
    required this._loadPage,
    this.readOnly = false,
    int historyLimit = 500,
    Map<String, PageSize> knownPageSizes = const {},
  }) : _knownPageSizes = Map.of(knownPageSizes),
       history = EditHistory(limit: historyLimit);

  final PageLoader _loadPage;

  /// Set for notebooks written by a newer Pin: every command throws.
  final bool readOnly;

  final EditHistory history;

  NotebookOutline _outline;
  NotebookOutline get outline => _outline;

  final _pages = <String, PageData>{};
  final _loading = <String, Future<PageData>>{};
  final _pageNotifiers = <String, ValueNotifier<PageData?>>{};

  final _dirtyPages = <String>{};
  var _outlineDirty = false;

  /// Pages whose content changed since they were last saved.
  Set<String> get dirtyPages => Set.unmodifiable(_dirtyPages);

  /// Whether the structure (chapters, order, bookmarks, …) changed since the
  /// last save.
  bool get outlineDirty => _outlineDirty;

  bool get hasUnsavedChanges => _outlineDirty || _dirtyPages.isNotEmpty;

  /// Called by the saver once [pageIds] and, if [outline], the outline are
  /// on disk.
  ///
  /// [savedPages] holds the page values that were written: a page changed
  /// again while saving stays dirty.
  void markSaved({
    required Map<String, PageData> savedPages,
    required NotebookOutline? savedOutline,
  }) {
    for (final MapEntry(key: id, value: saved) in savedPages.entries) {
      if (identical(_pages[id], saved)) _dirtyPages.remove(id);
    }
    if (savedOutline != null && identical(savedOutline, _outline)) {
      _outlineDirty = false;
    }
  }

  final Map<String, PageSize> _knownPageSizes;

  var _layoutVersion = 0;

  /// Changes whenever something that moves pages around changes: the
  /// outline (order, chapters) or a page's size. Views relayout only then,
  /// not on every stroke.
  int get layoutVersion => _layoutVersion;

  /// The size of [pageId] without loading it: the loaded page's size, else
  /// the size recorded in the manifest, else A4 portrait.
  PageSize pageSize(String pageId) =>
      _pages[pageId]?.size ?? _knownPageSizes[pageId] ?? PageSize.a4Portrait;

  /// The page if it is loaded, otherwise null.
  PageData? loadedPage(String pageId) => _pages[pageId];

  /// Loads [pageId] if needed. Concurrent calls share one load.
  Future<PageData> page(String pageId) async {
    final loaded = _pages[pageId];
    if (loaded != null) return loaded;
    if (!_outline.containsPage(pageId)) {
      throw ArgumentError.value(pageId, 'pageId', 'not in this notebook');
    }
    final future = _loading[pageId] ??= _loadPage(pageId);
    try {
      final page = await future;
      // A command may have replaced or deleted the page while it loaded.
      if (!_outline.containsPage(pageId)) {
        throw StateError('Page $pageId was deleted while loading');
      }
      return _pages.putIfAbsent(pageId, () {
        _notifier(pageId).value = page;
        // The manifest may not have known this page's size (older notebooks)
        // or may have had it wrong: the layout must follow the real size.
        if (_knownPageSizes[pageId] != page.size) {
          _knownPageSizes[pageId] = page.size;
          _layoutVersion++;
          notifyListeners();
        }
        return page;
      });
    } finally {
      _loading.remove(pageId);
    }
  }

  /// Notifies when [pageId] is loaded, changed or deleted (value null).
  ValueListenable<PageData?> watchPage(String pageId) => _notifier(pageId);

  ValueNotifier<PageData?> _notifier(String pageId) =>
      _pageNotifiers.putIfAbsent(pageId, () => ValueNotifier(_pages[pageId]));

  // ---- Page content ----

  /// [mergeKey]: see [EditHistory.record] (e.g. creating a text and typing
  /// it is one undo step).
  void addElements(
    String pageId,
    List<PinElement> elements, {
    Object? mergeKey,
  }) {
    final page = _requireLoaded(pageId);
    final existing = {for (final e in page.elements) e.id};
    for (final element in elements) {
      if (existing.contains(element.id)) {
        throw ArgumentError('Element ${element.id} is already on the page');
      }
    }
    _changePage(
      'Aggiungi',
      page.copyWith(elements: [...page.elements, ...elements]),
      mergeKey: mergeKey,
    );
  }

  void removeElements(
    String pageId,
    Set<String> elementIds, {
    Object? mergeKey,
  }) {
    final page = _requireLoaded(pageId);
    _requireElements(page, elementIds);
    _changePage(
      'Elimina',
      page.copyWith(
        elements: [
          for (final e in page.elements)
            if (!elementIds.contains(e.id)) e,
        ],
      ),
      mergeKey: mergeKey,
    );
  }

  /// Replaces elements by id, keeping their order (move, resize, recolor…).
  void updateElements(
    String pageId,
    List<PinElement> updated, {
    Object? mergeKey,
  }) {
    final page = _requireLoaded(pageId);
    final byId = {for (final e in updated) e.id: e};
    _requireElements(page, byId.keys.toSet());
    _changePage(
      'Modifica',
      page.copyWith(elements: [for (final e in page.elements) byId[e.id] ?? e]),
      mergeKey: mergeKey,
    );
  }

  /// General page change (size, background, …). [update] must keep the id.
  void updatePage(
    String pageId,
    PageData Function(PageData page) update, {
    String label = 'Modifica pagina',
  }) {
    final page = _requireLoaded(pageId);
    final next = update(page);
    if (next.id != pageId) throw ArgumentError('updatePage changed the id');
    _changePage(label, next);
  }

  // ---- Pages ----

  /// Inserts new [pages] at [at]. Their ids must be new to this notebook.
  /// [mergeKey]: see [EditHistory.record].
  void insertPages(List<PageData> pages, Position at, {Object? mergeKey}) {
    _requireWritable();
    for (final page in pages) {
      if (_outline.containsPage(page.id) || _pages.containsKey(page.id)) {
        throw ArgumentError('Page ${page.id} already exists');
      }
    }
    _apply(
      NotebookEdit(
        label: 'Inserisci pagine',
        outlineBefore: _outline,
        outlineAfter: _outline.insertItems(at, [
          for (final page in pages) PageRef(page.id),
        ]),
        pagesBefore: {for (final page in pages) page.id: null},
        pagesAfter: {for (final page in pages) page.id: page},
      ),
      mergeKey: mergeKey,
    );
  }

  /// Deletes pages, with their bookmarks and conflict flags.
  /// Undo puts them back where they were.
  Future<void> deletePages(Set<String> pageIds) async {
    _requireWritable();
    final pages = await _loadAll(pageIds);
    _apply(
      NotebookEdit(
        label: 'Elimina pagine',
        outlineBefore: _outline,
        outlineAfter: _withoutPages(
          _outline.removeItems(
            (item) => item is PageRef && pageIds.contains(item.pageId),
          ),
          pageIds,
        ),
        pagesBefore: pages,
        pagesAfter: {for (final id in pageIds) id: null},
      ),
    );
  }

  /// Moves pages to [at]. [at] refers to the outline after the pages have
  /// been taken out. Pages keep the order given in [pageIds].
  void movePages(List<String> pageIds, Position at) {
    _requireWritable();
    for (final id in pageIds) {
      if (!_outline.containsPage(id)) {
        throw ArgumentError.value(id, 'pageIds', 'not in this notebook');
      }
    }
    final ids = pageIds.toSet();
    _setOutline(
      'Sposta pagine',
      _outline
          .removeItems((item) => item is PageRef && ids.contains(item.pageId))
          .insertItems(at, [for (final id in pageIds) PageRef(id)]),
    );
  }

  /// Copies pages, with new ids, right after the last of them in reading
  /// order. Returns the ids of the copies, in reading order.
  Future<List<String>> duplicatePages(
    Set<String> pageIds,
    ElementRegistry registry,
  ) async {
    _requireWritable();
    if (pageIds.isEmpty) return const [];
    final pages = await _loadAll(pageIds);
    // Read after loading: the structure may have changed meanwhile.
    final ordered = _outline.pageIds.where(pageIds.contains).toList();
    if (ordered.isEmpty) return const [];
    final last = _outline.positionOfPage(ordered.last)!;
    final copies = [
      for (final id in ordered) (_pages[id] ?? pages[id]!).duplicate(registry),
    ];
    insertPages(copies, Position(last.chapterId, last.index! + 1));
    return [for (final copy in copies) copy.id];
  }

  /// Marks or clears the yellow "conflict" flag of a page.
  void setConflict(String pageId, {required bool conflict}) {
    _requireWritable();
    final conflicts = {..._outline.conflicts};
    conflict ? conflicts.add(pageId) : conflicts.remove(pageId);
    _setOutline(
      conflict ? 'Segna conflitto' : 'Conflitto risolto',
      _outline.copyWith(conflicts: conflicts),
    );
  }

  // ---- Chapters ----

  /// Adds a chapter holding [pages] (new to this notebook; none = an empty
  /// chapter) and returns its id. [at] null = top level, at the end;
  /// otherwise inside the given chapter.
  String addChapter(
    String title, {
    Position? at,
    List<PageData> pages = const [],
  }) {
    _requireWritable();
    for (final page in pages) {
      if (_outline.containsPage(page.id) || _pages.containsKey(page.id)) {
        throw ArgumentError('Page ${page.id} already exists');
      }
    }
    final chapter = Chapter(
      id: PinId.chapter(),
      title: title,
      items: [for (final page in pages) PageRef(page.id)],
    );
    _apply(
      NotebookEdit(
        label: 'Nuovo capitolo',
        outlineBefore: _outline,
        outlineAfter: at == null
            ? _outline.copyWith(chapters: [..._outline.chapters, chapter])
            : _outline.insertItems(at, [chapter]),
        pagesBefore: {for (final page in pages) page.id: null},
        pagesAfter: {for (final page in pages) page.id: page},
      ),
    );
    return chapter.id;
  }

  /// Starts a new chapter at [pageId]: that page and everything after it in
  /// its chapter move to a new chapter right after it, so the reading order
  /// does not change. Returns the new chapter's id.
  ///
  /// Throws [ArgumentError] if the page is already the start of its chapter.
  String splitChapter(String pageId, String title) {
    _requireWritable();
    final at = _outline.positionOfPage(pageId);
    if (at == null) {
      throw ArgumentError.value(pageId, 'pageId', 'not in this notebook');
    }
    final index = at.index!;
    if (index == 0) {
      throw ArgumentError.value(pageId, 'pageId', 'already starts a chapter');
    }
    final items = _outline.findChapter(at.chapterId)!.items;
    final place = _outline.placeOfChapter(at.chapterId)!;
    final chapter = Chapter(
      id: PinId.chapter(),
      title: title,
      items: items.sublist(index),
    );
    _setOutline(
      'Nuovo capitolo',
      _outline
          .updateChapter(
            at.chapterId,
            (c) => c.withItems(items.sublist(0, index)),
          )
          .insertChapter((
            parentId: place.parentId,
            index: place.index + 1,
          ), chapter),
    );
    return chapter.id;
  }

  /// Moves a chapter, with everything in it, to [to]. The index refers to
  /// the outline after the chapter has been taken out.
  ///
  /// Throws [ArgumentError] if [to] is the chapter itself or inside it.
  void moveChapter(String chapterId, ChapterPlace to) {
    _requireWritable();
    final chapter = _requireChapter(chapterId);
    final without = _outline.removeItems(
      (item) => item is Chapter && item.id == chapterId,
    );
    final parentId = to.parentId;
    if (parentId != null && without.findChapter(parentId) == null) {
      throw ArgumentError.value(
        parentId,
        'to',
        'no such chapter, or inside the moved one',
      );
    }
    _setOutline('Sposta capitolo', without.insertChapter(to, chapter));
  }

  /// Removes a chapter but keeps its pages and sub-chapters: inside another
  /// chapter they take its place; at the top level they join the end of the
  /// previous chapter (or the start of the next, for the first one).
  ///
  /// Throws [StateError] for the only top-level chapter: its pages would
  /// have nowhere to go.
  void dissolveChapter(String chapterId) {
    _requireWritable();
    final chapter = _requireChapter(chapterId);
    final place = _outline.placeOfChapter(chapterId)!;
    final Position to;
    if (place.parentId case final parentId?) {
      to = Position(parentId, place.index);
    } else if (place.index > 0) {
      to = Position(_outline.chapters[place.index - 1].id);
    } else if (_outline.chapters.length > 1) {
      to = Position(_outline.chapters[1].id, 0);
    } else {
      throw StateError('Cannot remove the only chapter');
    }
    _setOutline(
      'Elimina capitolo',
      _outline
          .removeItems((item) => item is Chapter && item.id == chapterId)
          .insertItems(to, chapter.items),
    );
  }

  void renameChapter(String chapterId, String title) {
    _requireWritable();
    _requireChapter(chapterId);
    _setOutline(
      'Rinomina capitolo',
      _outline.updateChapter(chapterId, (c) => c.withTitle(title)),
    );
  }

  /// Deletes a chapter with all its pages and sub-chapters.
  Future<void> deleteChapter(String chapterId) async {
    _requireWritable();
    final chapter = _requireChapter(chapterId);
    final pageIds = chapter.pageIds.toSet();
    final pages = await _loadAll(pageIds);
    _apply(
      NotebookEdit(
        label: 'Elimina capitolo',
        outlineBefore: _outline,
        outlineAfter: _withoutPages(
          _outline.removeItems(
            (item) => item is Chapter && item.id == chapterId,
          ),
          pageIds,
        ),
        pagesBefore: pages,
        pagesAfter: {for (final id in pageIds) id: null},
      ),
    );
  }

  // ---- Notebook ----

  void rename(String title) {
    _requireWritable();
    _setOutline('Rinomina quaderno', _outline.copyWith(title: title));
  }

  void addBookmark(Bookmark bookmark) {
    _requireWritable();
    if (!_outline.containsPage(bookmark.pageId)) {
      throw ArgumentError.value(bookmark.pageId, 'pageId', 'no such page');
    }
    _setOutline(
      'Aggiungi segnalibro',
      _outline.copyWith(bookmarks: [..._outline.bookmarks, bookmark]),
    );
  }

  void renameBookmark(String bookmarkId, String title) {
    _requireWritable();
    if (!_outline.bookmarks.any((b) => b.id == bookmarkId)) {
      throw ArgumentError.value(bookmarkId, 'bookmarkId', 'no such bookmark');
    }
    _setOutline(
      'Rinomina segnalibro',
      _outline.copyWith(
        bookmarks: [
          for (final b in _outline.bookmarks)
            if (b.id == bookmarkId) b.withTitle(title) else b,
        ],
      ),
    );
  }

  void removeBookmark(String bookmarkId) {
    _requireWritable();
    _setOutline(
      'Rimuovi segnalibro',
      _outline.copyWith(
        bookmarks: [
          for (final b in _outline.bookmarks)
            if (b.id != bookmarkId) b,
        ],
      ),
    );
  }

  // ---- Undo / redo ----

  /// Returns false if there was nothing to undo.
  bool undo() {
    _requireWritable();
    final edit = history.takeUndo();
    if (edit == null) return false;
    _apply(edit.inverse, record: false);
    return true;
  }

  /// Returns false if there was nothing to redo.
  bool redo() {
    _requireWritable();
    final edit = history.takeRedo();
    if (edit == null) return false;
    _apply(edit, record: false);
    return true;
  }

  // ---- Internals ----

  void _changePage(String label, PageData next, {Object? mergeKey}) {
    _requireWritable();
    final before = _pages[next.id]!;
    if (identical(before, next)) return;
    _apply(
      NotebookEdit(
        label: label,
        pagesBefore: {next.id: before},
        pagesAfter: {next.id: next},
      ),
      mergeKey: mergeKey,
    );
  }

  void _setOutline(String label, NotebookOutline next) => _apply(
    NotebookEdit(label: label, outlineBefore: _outline, outlineAfter: next),
  );

  void _apply(NotebookEdit edit, {bool record = true, Object? mergeKey}) {
    final outlineAfter = edit.outlineAfter;
    if (outlineAfter != null) {
      _outline = outlineAfter;
      _outlineDirty = true;
      _layoutVersion++;
    }
    for (final MapEntry(key: id, value: page) in edit.pagesAfter.entries) {
      if (page == null) {
        _pages.remove(id);
        _dirtyPages.remove(id);
      } else {
        _pages[id] = page;
        _dirtyPages.add(id);
        if (_knownPageSizes[id] != page.size) {
          _knownPageSizes[id] = page.size;
          _layoutVersion++;
        }
      }
      _pageNotifiers[id]?.value = page;
    }
    if (record) history.record(edit, mergeKey: mergeKey);
    notifyListeners();
  }

  /// Removes bookmarks and conflict flags of deleted pages.
  NotebookOutline _withoutPages(NotebookOutline outline, Set<String> ids) =>
      outline.copyWith(
        bookmarks: [
          for (final b in outline.bookmarks)
            if (!ids.contains(b.pageId)) b,
        ],
        conflicts: outline.conflicts.difference(ids),
      );

  Future<Map<String, PageData>> _loadAll(Set<String> pageIds) async => {
    for (final id in pageIds) id: await page(id),
  };

  PageData _requireLoaded(String pageId) {
    _requireWritable();
    final page = _pages[pageId];
    if (page == null) throw StateError('Page $pageId is not loaded');
    return page;
  }

  void _requireElements(PageData page, Set<String> elementIds) {
    final existing = {for (final e in page.elements) e.id};
    final missing = elementIds.difference(existing);
    if (missing.isNotEmpty) {
      throw ArgumentError('No elements $missing on page ${page.id}');
    }
  }

  Chapter _requireChapter(String chapterId) {
    final chapter = _outline.findChapter(chapterId);
    if (chapter == null) {
      throw ArgumentError.value(chapterId, 'chapterId', 'no such chapter');
    }
    return chapter;
  }

  void _requireWritable() {
    if (readOnly) throw StateError('Notebook is read-only');
  }

  @override
  void dispose() {
    for (final notifier in _pageNotifiers.values) {
      notifier.dispose();
    }
    super.dispose();
  }
}
