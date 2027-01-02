import 'package:flutter/foundation.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/merge/notebook_merge.dart';
import 'package:ping_notes/pin/merge/page_merge.dart';
import 'package:ping_notes/pin/merge/three_way.dart';
import 'package:ping_notes/pin/model/edit_history.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';

typedef PageLoader = Future<PageData> Function(String pageId);

/// Pages shown with a notebook that are not in it, only to read: the versions
/// of its pages in doubt.
abstract interface class GuestPages {
  bool contains(String pageId);

  /// Before it is read, if it can be guessed.
  PageSize? sizeOf(String pageId);

  /// Its sticky side, if it is a post-it.
  StickSide? stickOf(String pageId);

  Future<PageData> read(String pageId);
}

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

  /// Guests are read like the other pages, but never changed nor saved.
  GuestPages? guests;
  final _guestPages = <String, PageData>{};

  bool isGuest(String pageId) => guests?.contains(pageId) ?? false;

  /// Whether what is on [pageId] can be changed.
  bool canChange(String pageId) => !readOnly && !isGuest(pageId);

  /// The sticky side of a post-it; null for the other pages.
  StickSide? stickOf(String pageId) =>
      guests?.stickOf(pageId) ?? _outline.stickOf(pageId);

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
      _pages[pageId]?.size ??
      _knownPageSizes[pageId] ??
      guests?.sizeOf(pageId) ??
      PageSize.a4Portrait;

  /// The page if it is loaded, otherwise null.
  PageData? loadedPage(String pageId) => _pages[pageId] ?? _guestPages[pageId];

  /// Loads [pageId] if needed. Concurrent calls share one load.
  Future<PageData> page(String pageId) async {
    final loaded = loadedPage(pageId);
    if (loaded != null) return loaded;
    if (isGuest(pageId)) return _guest(pageId);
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

  Future<PageData> _guest(String pageId) async {
    final future = _loading[pageId] ??= guests!.read(pageId);
    try {
      final page = await future;
      if (_disposed) throw StateError('The notebook was closed');
      return _guestPages.putIfAbsent(pageId, () {
        final resized = pageSize(pageId) != page.size;
        _knownPageSizes[pageId] = page.size;
        _notifier(pageId).value = page;
        if (resized) {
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

  ValueNotifier<PageData?> _notifier(String pageId) => _pageNotifiers
      .putIfAbsent(pageId, () => ValueNotifier(loadedPage(pageId)));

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
      'Add',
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
      'Delete',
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
      'Edit',
      page.copyWith(elements: [for (final e in page.elements) byId[e.id] ?? e]),
      mergeKey: mergeKey,
    );
  }

  /// Puts [moved], elements of page [from] as they are to be, in front on
  /// page [to] instead (loaded too): one undo step.
  void moveElements(String from, String to, List<PinElement> moved) {
    if (from == to) throw ArgumentError.value(to, 'to', 'the same page');
    final source = _requireLoaded(from), target = _requireLoaded(to);
    final ids = {for (final element in moved) element.id};
    _requireElements(source, ids);
    if (target.elements.any((e) => ids.contains(e.id))) {
      throw ArgumentError('An element is already on page $to');
    }
    _apply(
      NotebookEdit(
        label: 'Move',
        pagesBefore: {from: source, to: target},
        pagesAfter: {
          from: source.copyWith(
            elements: [
              for (final e in source.elements)
                if (!ids.contains(e.id)) e,
            ],
          ),
          to: target.copyWith(elements: [...target.elements, ...moved]),
        },
      ),
    );
  }

  /// General page change (size, background, …). [update] must keep the id.
  void updatePage(
    String pageId,
    PageData Function(PageData page) update, {
    String label = 'Edit page',
  }) {
    final page = _requireLoaded(pageId);
    final next = update(page);
    if (next.id != pageId) throw ArgumentError('updatePage changed the id');
    _changePage(label, next);
  }

  /// Replaces whole [pages], all loaded, and the notebook's [settings] if
  /// given, in one undo step.
  void updatePages(
    List<PageData> pages, {
    Json? settings,
    String label = 'Edit pages',
  }) {
    _requireWritable();
    final before = {for (final page in pages) page.id: _requireLoaded(page.id)};
    if (pages.isEmpty && settings == null) return;
    _apply(
      NotebookEdit(
        label: label,
        outlineBefore: settings == null ? null : _outline,
        outlineAfter: settings == null
            ? null
            : _outline.copyWith(settings: settings),
        pagesBefore: before,
        pagesAfter: {for (final page in pages) page.id: page},
      ),
    );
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
        label: 'Insert pages',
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

  /// Fastens the new [page] beside [mother], below the sheets already there.
  /// The sheets of a sheet are all on its own side.
  void addSheet(String mother, SheetSide side, PageData page) {
    final own = _outline.attachmentOf(mother)?.attachment;
    _attach(
      'Attach sheet',
      mother,
      Attachment(pageId: page.id, side: own?.side ?? side),
      page,
    );
  }

  /// Puts the new [page] on [mother] as a post-it, in front of the others.
  void addPostIt(
    String mother,
    PageData page, {
    required double x,
    required double y,
    StickSide stick = StickSide.top,
    double opacity = 1,
    Object? mergeKey,
  }) => _attach(
    'New post-it',
    mother,
    Attachment(
      pageId: page.id,
      kind: Attachment.postIt,
      x: x,
      y: y,
      stick: stick,
      opacity: opacity,
    ),
    page,
    mergeKey: mergeKey,
  );

  void _attach(
    String label,
    String mother,
    Attachment attachment,
    PageData page, {
    Object? mergeKey,
  }) {
    _requireWritable();
    if (!_outline.containsPage(mother)) {
      throw ArgumentError.value(mother, 'mother', 'not in this notebook');
    }
    if (_outline.containsPage(page.id) || _pages.containsKey(page.id)) {
      throw ArgumentError('Page ${page.id} already exists');
    }
    _apply(
      NotebookEdit(
        label: label,
        outlineBefore: _outline,
        outlineAfter: _outline.copyWith(
          attachments: {
            ..._outline.attachments,
            mother: [...?_outline.attachments[mother], attachment],
          },
        ),
        pagesBefore: {page.id: null},
        pagesAfter: {page.id: page},
      ),
      mergeKey: mergeKey,
    );
  }

  /// Changes how [pageId] is fastened (moved, turned, more transparent…);
  /// [toFront] also puts it in front of the others on the same page. With
  /// [to] it is fastened to that page instead, in front of the others there.
  void updateAttachment(
    String pageId,
    Attachment Function(Attachment attachment) update, {
    String label = 'Edit post-it',
    bool toFront = false,
    String? to,
  }) {
    _requireWritable();
    final place = _outline.attachmentOf(pageId);
    if (place == null) {
      throw ArgumentError.value(pageId, 'pageId', 'not fastened to a page');
    }
    final next = update(place.attachment);
    if (next.pageId != pageId) throw ArgumentError('update changed the page');
    if (to != null && to != place.mother) {
      if (!_outline.containsPage(to)) {
        throw ArgumentError.value(to, 'to', 'not in this notebook');
      }
      if (Attachment.withAttached(_outline.attachments, pageId).contains(to)) {
        throw ArgumentError.value(to, 'to', 'fastened to $pageId itself');
      }
      final attachments = {..._outline.attachments};
      final left = [
        for (final child in attachments[place.mother]!)
          if (child.pageId != pageId) child,
      ];
      if (left.isEmpty) {
        attachments.remove(place.mother);
      } else {
        attachments[place.mother] = left;
      }
      attachments[to] = [...?attachments[to], next];
      _setOutline(label, _outline.copyWith(attachments: attachments));
      return;
    }
    final siblings = _outline.attachments[place.mother]!;
    _setOutline(
      label,
      _outline.copyWith(
        attachments: {
          ..._outline.attachments,
          place.mother: [
            for (final child in siblings)
              if (child.pageId != pageId) child else if (!toFront) next,
            if (toFront) next,
          ],
        },
      ),
    );
  }

  /// Deletes pages, with their bookmarks, conflict flags and the pages
  /// fastened to them. Undo puts them back where they were.
  Future<void> deletePages(Set<String> pageIds) async {
    _requireWritable();
    final pages = await _loadWithAttached(() => pageIds);
    final ids = pages.keys.toSet();
    _apply(
      NotebookEdit(
        label: 'Delete pages',
        outlineBefore: _outline,
        outlineAfter: _withoutPages(
          _outline.removeItems(
            (item) => item is PageRef && ids.contains(item.pageId),
          ),
          ids,
        ),
        pagesBefore: pages,
        pagesAfter: {for (final id in ids) id: null},
      ),
    );
  }

  /// Moves pages to [at]. [at] refers to the outline after the pages have
  /// been taken out. Pages keep the order given in [pageIds].
  void movePages(List<String> pageIds, Position at) {
    _requireWritable();
    for (final id in pageIds) {
      if (_outline.positionOfPage(id) == null) {
        throw ArgumentError.value(id, 'pageIds', 'not a page in a chapter');
      }
    }
    final ids = pageIds.toSet();
    _setOutline(
      'Move pages',
      _outline
          .removeItems((item) => item is PageRef && ids.contains(item.pageId))
          .insertItems(at, [for (final id in pageIds) PageRef(id)]),
    );
  }

  /// Copies pages, with new ids, right after the last of them in reading
  /// order, with copies of the pages fastened to them. Returns the ids of
  /// the copies, in reading order.
  Future<List<String>> duplicatePages(
    Set<String> pageIds,
    ElementRegistry registry,
  ) async {
    _requireWritable();
    if (pageIds.isEmpty) return const [];
    // Read after loading: the structure may have changed meanwhile.
    final pages = await _loadWithAttached(() => pageIds);
    final ordered = _outline.pageIds.where(pageIds.contains).toList();
    if (ordered.isEmpty) return const [];
    final last = _outline.positionOfPage(ordered.last)!;
    final copies = {
      for (final id in _outline.withAttached(ordered))
        id: pages[id]!.duplicate(registry),
    };
    final newIds = [for (final id in ordered) copies[id]!.id];
    _apply(
      NotebookEdit(
        label: 'Duplicate pages',
        outlineBefore: _outline,
        outlineAfter: _outline
            .copyWith(
              attachments: {
                ..._outline.attachments,
                for (final MapEntry(key: id, value: copy) in copies.entries)
                  if (_outline.attachments[id] case final children?)
                    copy.id: [
                      for (final child in children)
                        child.copyWith(pageId: copies[child.pageId]!.id),
                    ],
              },
            )
            .insertItems(Position(last.chapterId, last.index! + 1), [
              for (final id in newIds) PageRef(id),
            ]),
        pagesBefore: {for (final copy in copies.values) copy.id: null},
        pagesAfter: {for (final copy in copies.values) copy.id: copy},
      ),
    );
    return newIds;
  }

  /// The page is as the user wants it: nothing is in doubt any more. With
  /// [page], its content becomes that one, in the same undo step.
  void resolveConflict(String pageId, {PageData? page}) {
    _requireWritable();
    if (!_outline.conflicts.containsKey(pageId)) return;
    _apply(
      NotebookEdit(
        label: 'Conflict resolved',
        outlineBefore: _outline,
        outlineAfter: _outline.copyWith(
          conflicts: {..._outline.conflicts}..remove(pageId),
        ),
        pagesBefore: {if (page != null) pageId: _requireLoaded(pageId)},
        pagesAfter: {pageId: ?page},
      ),
    );
  }

  // ---- Chapters ----

  /// Adds an empty chapter and returns its id. [at] null = top level, at the
  /// end; otherwise inside the given chapter.
  String addChapter(String title, {Position? at}) {
    _requireWritable();
    final chapter = Chapter(id: PinId.chapter(), title: title);
    _setOutline(
      'New chapter',
      at == null
          ? _outline.copyWith(chapters: [..._outline.chapters, chapter])
          : _outline.insertItems(at, [chapter]),
    );
    return chapter.id;
  }

  void renameChapter(String chapterId, String title) {
    _requireWritable();
    _requireChapter(chapterId);
    _setOutline(
      'Rename chapter',
      _outline.updateChapter(chapterId, (c) => c.withTitle(title)),
    );
  }

  /// Deletes a chapter with all its pages and sub-chapters.
  Future<void> deleteChapter(String chapterId) async {
    _requireWritable();
    final pages = await _loadWithAttached(
      () => _requireChapter(chapterId).pageIds,
    );
    final pageIds = pages.keys.toSet();
    _apply(
      NotebookEdit(
        label: 'Delete chapter',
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
    _setOutline('Rename notebook', _outline.copyWith(title: title));
  }

  /// Adds a bookmark; [levels] are new levels for others, in the same undo
  /// step.
  void addBookmark(Bookmark bookmark, {Map<String, int> levels = const {}}) {
    _requireWritable();
    if (!_outline.containsPage(bookmark.pageId)) {
      throw ArgumentError.value(bookmark.pageId, 'pageId', 'no such page');
    }
    _setOutline(
      'Add bookmark',
      _outline.copyWith(
        bookmarks: [
          for (final b in _outline.bookmarks) b.copyWith(level: levels[b.id]),
          bookmark,
        ],
      ),
    );
  }

  void renameBookmark(String bookmarkId, String title) {
    _requireBookmarks({bookmarkId});
    _changeBookmarks(
      'Rename bookmark',
      (b) => b.id == bookmarkId ? b.copyWith(title: title) : b,
    );
  }

  /// Sets how deep bookmarks are nested, as one undo step.
  void setBookmarkLevels(Map<String, int> levels) {
    _requireBookmarks(levels.keys);
    _changeBookmarks('Move bookmark', (b) => b.copyWith(level: levels[b.id]));
  }

  /// Removes a bookmark; [levels] are the new levels of the ones that were
  /// inside it.
  void removeBookmark(String bookmarkId, {Map<String, int> levels = const {}}) {
    _changeBookmarks(
      'Remove bookmark',
      (b) => b.id == bookmarkId ? null : b.copyWith(level: levels[b.id]),
    );
  }

  void _requireBookmarks(Iterable<String> ids) {
    final missing = ids.toSet().difference({
      for (final b in _outline.bookmarks) b.id,
    });
    if (missing.isNotEmpty) throw ArgumentError('No bookmarks $missing');
  }

  void _changeBookmarks(String label, Bookmark? Function(Bookmark b) change) {
    _requireWritable();
    _setOutline(
      label,
      _outline.copyWith(
        bookmarks: [for (final b in _outline.bookmarks) ?change(b)],
      ),
    );
  }

  // ---- History ----

  /// Replaces the structure, and the [pages] given (null: the page goes), in
  /// one undo step. Used to bring back a past state.
  ///
  /// [unreadable] are pages being replaced whose present content cannot be
  /// read; any other must be loaded. Undo does not bring back the ones that
  /// go: with no content they could not be saved.
  void replaceWith(
    String label, {
    required NotebookOutline outline,
    required Map<String, PageData?> pages,
    Set<String> unreadable = const {},
  }) {
    _requireWritable();
    final lost = {
      for (final MapEntry(key: id, value: page) in pages.entries)
        if (page == null && unreadable.contains(id)) id,
    };
    _apply(
      NotebookEdit(
        label: label,
        outlineBefore: lost.isEmpty
            ? _outline
            : _withoutPages(
                _outline.removeItems(
                  (item) => item is PageRef && lost.contains(item.pageId),
                ),
                lost,
              ),
        outlineAfter: outline,
        pagesBefore: {
          for (final id in pages.keys)
            id: _outline.containsPage(id) && !unreadable.contains(id)
                ? _requireLoaded(id)
                : null,
        },
        pagesAfter: pages,
      ),
    );
  }

  // ---- Undo / redo ----

  /// Returns false if there was nothing to undo.
  bool undo() {
    _requireWritable();
    final edit = history.takeUndo();
    if (edit == null) return false;
    _apply(_overOutside(edit.inverse), record: false);
    return true;
  }

  /// Returns false if there was nothing to redo.
  bool redo() {
    _requireWritable();
    final edit = history.takeRedo();
    if (edit == null) return false;
    _apply(_overOutside(edit), record: false);
    return true;
  }

  // ---- Changes from outside ----

  /// Takes in what another device changed: the merged [outline] and the
  /// [pages] that are different now (null: deleted). Not an undo step, and
  /// undoing what was done here leaves it there.
  void applyOutside({
    required NotebookOutline outline,
    required Map<String, PageData?> pages,
  }) {
    _requireWritable();
    history.seal();
    _apply(
      NotebookEdit(
        label: 'Other device',
        outlineBefore: _outline,
        outlineAfter: outline,
        pagesBefore: {for (final id in pages.keys) id: _pages[id]},
        pagesAfter: pages,
      ),
      record: false,
    );
  }

  /// An undo or redo [edit] puts back whole pages and the whole structure. If
  /// they are no longer as the edit left them, because something came from
  /// outside, only what the edit itself changed is put back.
  NotebookEdit _overOutside(NotebookEdit edit) {
    final wasOutline = edit.outlineBefore, toOutline = edit.outlineAfter;
    final touched = {
      for (final MapEntry(key: id, value: page) in edit.pagesBefore.entries)
        if (!identical(page, _pages[id])) id,
    };
    if (touched.isEmpty &&
        (wasOutline == null || identical(wasOutline, _outline))) {
      return edit;
    }
    final outline = wasOutline == null || toOutline == null
        ? _outline
        : mergeOutlines(
            wasOutline,
            _outline,
            toOutline,
            changed: (side, id) => side == Side.ours
                ? touched.contains(id)
                : !identical(edit.pagesBefore[id], edit.pagesAfter[id]),
          );
    final pages = <String, PageData?>{};
    for (final MapEntry(key: id, value: to) in edit.pagesAfter.entries) {
      final was = edit.pagesBefore[id], now = _pages[id];
      if (!outline.containsPage(id)) {
        if (now != null) pages[id] = null;
      } else if (now == null || to == null || !touched.contains(id)) {
        // Deleted by one and changed by the other stays, as changed.
        if (to ?? now case final page?) pages[id] = page;
      } else {
        pages[id] = mergePages(was, now, to, prefer: Side.ours).page;
      }
    }
    return NotebookEdit(
      label: edit.label,
      outlineBefore: _outline,
      outlineAfter: outline,
      pagesBefore: {for (final id in pages.keys) id: _pages[id]},
      pagesAfter: pages,
    );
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

  /// Removes bookmarks, conflict flags and attachments of deleted pages.
  NotebookOutline _withoutPages(NotebookOutline outline, Set<String> ids) =>
      outline.copyWith(
        bookmarks: [
          for (final b in outline.bookmarks)
            if (!ids.contains(b.pageId)) b,
        ],
        conflicts: {...outline.conflicts}
          ..removeWhere((id, _) => ids.contains(id)),
        attachments: {
          for (final MapEntry(key: mother, value: children)
              in outline.attachments.entries)
            if (!ids.contains(mother) &&
                !children.every((child) => ids.contains(child.pageId)))
              mother: [
                for (final child in children)
                  if (!ids.contains(child.pageId)) child,
              ],
        },
      );

  /// The pages of [roots] and the ones fastened to them, all in memory. The
  /// result is what they are now: nothing changed since the last load.
  Future<Map<String, PageData>> _loadWithAttached(
    Iterable<String> Function() roots,
  ) async {
    while (true) {
      final ids = _outline.withAttached(roots());
      final missing = ids.where((id) => !_pages.containsKey(id)).toList();
      if (missing.isEmpty) return {for (final id in ids) id: _pages[id]!};
      for (final id in missing) {
        await page(id);
      }
    }
  }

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

  var _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    for (final notifier in _pageNotifiers.values) {
      notifier.dispose();
    }
    super.dispose();
  }
}
