import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/history/notebook_history.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/manifest_repair.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';

/// Brings a past state back into the open notebook.
///
/// Each is an ordinary change: one undo step, saved like any other. The
/// present is kept in the history first.
extension RestoreFromHistory on NotebookSession {
  /// Puts the whole notebook back as it was at [point]. Only its name stays,
  /// because it is also the name of its folder.
  ///
  /// Throws, changing nothing, if a page of that time cannot be read.
  Future<void> restoreNotebook(HistoryPoint point) async {
    final past = await _manifestAt(point);
    await saver.checkpoint();
    final read = <String, PageData>{};
    final unreadable = <String>{};
    while (true) {
      final present = notebook.outline.allPageIds;
      final changed = {
        for (final MapEntry(key: id, value: entry) in past.pages.entries)
          if (!present.contains(id) ||
              notebook.dirtyPages.contains(id) ||
              saver.committed.pages[id]?.file != entry.file)
            id,
      };
      final removed = present.difference(past.pages.keys.toSet());
      final replaced = removed.union(changed.intersection(present));
      // Reading takes time, and another pane may change the notebook.
      if (await _load(past, changed, read) |
          await _loadPresent(replaced, unreadable)) {
        continue;
      }
      notebook.replaceWith(
        'Restore notebook',
        outline: NotebookOutline.fromManifest(past)
            .copyWith(title: notebook.outline.title),
        pages: {
          for (final id in changed) id: read[id],
          for (final id in removed) id: null,
        },
        unreadable: unreadable,
      );
      break;
    }
    await saver.flush();
  }

  /// Puts page [pageId], with its sheets and post-its, back as it was at
  /// [point]. If it is gone, it returns where it was.
  Future<void> restorePage(HistoryPoint point, String pageId) async {
    await _bring(point, pageId, asNew: false);
  }

  /// Adds page [pageId] as it was at [point], with its sheets and post-its,
  /// after the page as it is now. Returns the id of the new page.
  Future<String> addPageFrom(HistoryPoint point, String pageId) =>
      _bring(point, pageId, asNew: true);

  Future<Manifest> _manifestAt(HistoryPoint point) async =>
      repairManifest(await directory.history.read(point)).$1;

  Future<String> _bring(
    HistoryPoint point,
    String pageId, {
    required bool asNew,
  }) async {
    final past = await _manifestAt(point);
    final pastOutline = NotebookOutline.fromManifest(past);
    if (!pastOutline.pageIds.contains(pageId)) {
      throw ArgumentError.value(pageId, 'pageId', 'not a page of that time');
    }
    await saver.checkpoint();
    final tree = pastOutline.withAttached([pageId]);
    final read = <String, PageData>{};
    await _load(past, tree, read);

    final unreadable = <String>{};
    final copies = <String, PageData>{};
    while (true) {
      final outline = notebook.outline;
      final there = outline.positionOfPage(pageId);
      final replaced = asNew || there == null
          ? const <String>{}
          : outline.withAttached([pageId]);
      // A sheet that is now on another page stays there: here comes a copy.
      PageData pageOf(String id) =>
          asNew || (outline.containsPage(id) && !replaced.contains(id))
          ? copies[id] ??= read[id]!.duplicate(standardElements)
          : read[id]!;
      if (await _loadPresent(replaced, unreadable)) continue;

      final brought = {for (final id in tree) id: pageOf(id)};
      final newIds = {for (final page in brought.values) page.id};
      final removed = replaced.difference(newIds);
      var next = outline.copyWith(
        attachments: {
          for (final MapEntry(key: mother, value: children)
              in outline.attachments.entries)
            if (!replaced.contains(mother)) mother: children,
          for (final id in tree)
            if (pastOutline.attachments[id] case final children?)
              brought[id]!.id: [
                for (final child in children)
                  if (brought[child.pageId] case final page?)
                    child.copyWith(pageId: page.id),
              ],
        },
        bookmarks: [
          for (final bookmark in outline.bookmarks)
            if (!removed.contains(bookmark.pageId)) bookmark,
          // A page that comes back has its bookmarks.
          if (!asNew && there == null)
            for (final bookmark in pastOutline.bookmarks)
              if (newIds.contains(bookmark.pageId) &&
                  outline.bookmarks.every((b) => b.id != bookmark.id))
                bookmark,
        ],
        conflicts: {
          for (final MapEntry(:key, :value) in outline.conflicts.entries)
            if (!removed.contains(key) && (asNew || key != pageId)) key: value,
        },
      );
      final id = brought[pageId]!.id;
      if (asNew || there == null) {
        if (next.chapters.isEmpty) {
          next = next.copyWith(
            chapters: [Chapter(id: PinId.chapter(), title: next.title)],
          );
        }
        next = next.insertItems(_placeFor(pageId, pastOutline, next), [
          PageRef(id),
        ]);
      }
      notebook.replaceWith(
        asNew ? 'Add past page' : 'Restore page',
        outline: next,
        pages: {
          for (final page in brought.values) page.id: page,
          for (final id in removed) id: null,
        },
        unreadable: unreadable,
      );
      await saver.flush();
      return id;
    }
  }

  /// After [pageId], or if it is gone after the closest page that came before
  /// it and is still there.
  static Position _placeFor(
    String pageId,
    NotebookOutline past,
    NotebookOutline now,
  ) {
    final order = past.pageIds.toList();
    for (var i = order.indexOf(pageId); i >= 0; i--) {
      if (now.positionOfPage(order[i]) case final at?) {
        return Position(at.chapterId, at.index! + 1);
      }
    }
    return Position(now.chapters.first.id, 0);
  }

  /// Reads the pages [ids] of [past] not yet in [into]. Returns whether it
  /// had to read anything.
  Future<bool> _load(
    Manifest past,
    Iterable<String> ids,
    Map<String, PageData> into,
  ) async {
    final missing = [
      for (final id in ids)
        if (!into.containsKey(id)) id,
    ];
    for (final id in missing) {
      into[id] = await directory.readPage(
        id,
        past.pages[id]!,
        standardElements,
      );
    }
    return missing.isNotEmpty;
  }

  /// Loads the pages about to be replaced, so that undo has them. One that
  /// cannot be read does not stop the restore, which may be meant to fix it.
  Future<bool> _loadPresent(Set<String> ids, Set<String> unreadable) async {
    final missing = [
      for (final id in ids)
        if (notebook.loadedPage(id) == null && !unreadable.contains(id)) id,
    ];
    for (final id in missing) {
      try {
        await notebook.page(id);
      } on Object {
        unreadable.add(id);
      }
    }
    return missing.isNotEmpty;
  }
}
