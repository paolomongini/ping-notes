import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/outline.dart';

/// One line of the sidebar's outline.
sealed class OutlineRow {
  const new(this.depth);

  /// How far it is indented: 0 for top-level chapters.
  final int depth;
}

final class ChapterRow extends OutlineRow {
  const new(
    super.depth, {
    required this.chapter,
    required this.firstPage,
    required this.collapsible,
  });

  final Chapter chapter;

  /// Number (from 1) of its first page; null if it has no pages.
  final int? firstPage;

  /// Whether there is anything under it to hide.
  final bool collapsible;
}

final class BookmarkRow extends OutlineRow {
  const new(super.depth, {required this.bookmark, required this.page});

  final Bookmark bookmark;

  /// Number (from 1) of its page.
  final int page;
}

/// The outline as a flat list in reading order: chapters, sub-chapters and,
/// at their place among them, bookmarks.
///
/// What is inside the chapters in [collapsed] is left out. With
/// [onlyBookmarks] the list is just every bookmark.
List<OutlineRow> outlineRows(
  NotebookOutline outline, {
  Set<String> collapsed = const {},
  bool onlyBookmarks = false,
}) {
  final byPage = <String, List<Bookmark>>{};
  for (final bookmark in outline.bookmarks) {
    (byPage[bookmark.pageId] ??= []).add(bookmark);
  }
  for (final bookmarks in byPage.values) {
    bookmarks.sort((a, b) => a.y.compareTo(b.y));
  }

  final rows = <OutlineRow>[];
  var page = 0;

  void visit(Chapter chapter, int depth, {required bool hidden}) {
    final pages = chapter.pageIds;
    if (!hidden && !onlyBookmarks) {
      rows.add(
        ChapterRow(
          depth,
          chapter: chapter,
          firstPage: pages.isEmpty ? null : page + 1,
          collapsible:
              chapter.items.any((item) => item is Chapter) ||
              pages.any(byPage.containsKey),
        ),
      );
    }
    final hideInside =
        hidden || (!onlyBookmarks && collapsed.contains(chapter.id));
    for (final item in chapter.items) {
      switch (item) {
        case PageRef(:final pageId):
          page++;
          if (hideInside) continue;
          for (final bookmark in byPage[pageId] ?? const <Bookmark>[]) {
            rows.add(
              BookmarkRow(
                onlyBookmarks ? 0 : depth + 1,
                bookmark: bookmark,
                page: page,
              ),
            );
          }
        case final Chapter child:
          visit(child, depth + 1, hidden: hideInside);
      }
    }
  }

  for (final chapter in outline.chapters) {
    visit(chapter, 0, hidden: false);
  }
  return rows;
}

/// The one-step moves the chapter menu offers.
enum ChapterMove {
  up('Sposta su'),
  down('Sposta giù'),
  into('Metti dentro il precedente'),
  out('Porta fuori');

  new(this.label);

  final String label;
}

/// Where [move] takes chapter [chapterId], for `OpenNotebook.moveChapter`;
/// null if that move is not possible.
ChapterPlace? chapterMoveTarget(
  NotebookOutline outline,
  String chapterId,
  ChapterMove move,
) {
  final place = outline.placeOfChapter(chapterId);
  if (place == null) return null;
  final siblings = outline.itemsOf(place.parentId);
  switch (move) {
    case ChapterMove.up:
      final previous = siblings.lastIndexWhere(
        (item) => item is Chapter && item.id != chapterId,
        place.index,
      );
      return previous < 0 ? null : (parentId: place.parentId, index: previous);
    case ChapterMove.down:
      final next = siblings.indexWhere(
        (item) => item is Chapter,
        place.index + 1,
      );
      // Taking the chapter out shifts what follows back by one, so this is
      // just after the next chapter.
      return next < 0 ? null : (parentId: place.parentId, index: next);
    case ChapterMove.into:
      final previous = siblings.lastIndexWhere(
        (item) => item is Chapter && item.id != chapterId,
        place.index,
      );
      if (previous < 0) return null;
      final parent = siblings[previous] as Chapter;
      return (parentId: parent.id, index: parent.items.length);
    case ChapterMove.out:
      final parentId = place.parentId;
      if (parentId == null) return null;
      final parent = outline.placeOfChapter(parentId)!;
      return (parentId: parent.parentId, index: parent.index + 1);
  }
}
