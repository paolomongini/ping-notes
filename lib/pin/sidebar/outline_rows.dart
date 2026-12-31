import 'dart:math';

import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/sidebar/heading_index.dart';

/// What the sidebar lists.
enum OutlineFilter { all, headings, bookmarks }

/// One line of the sidebar.
sealed class OutlineRow {
  const new({
    required this.key,
    required this.depth,
    required this.title,
    required this.pageId,
    required this.page,
    required this.y,
  });

  /// Stable while the entry exists.
  final String key;

  /// How far it is indented (0 = not at all).
  final int depth;
  final String title;
  final String pageId;

  /// Page number, from 1.
  final int page;

  /// Height on the page, in points.
  final double y;
}

final class HeadingRow extends OutlineRow {
  const new({
    required super.key,
    required super.depth,
    required super.title,
    required super.pageId,
    required super.page,
    required super.y,
  });
}

final class BookmarkRow extends OutlineRow {
  new(this.bookmark, {required super.depth, required super.page})
    : super(
        key: bookmark.id,
        title: bookmark.title,
        pageId: bookmark.pageId,
        y: bookmark.y,
      );

  final Bookmark bookmark;
}

/// The bookmarks in reading order, with the depth they are shown at: their
/// level, but at most one more than the bookmark before (so removing or
/// moving pages never leaves a gap).
List<BookmarkRow> bookmarkTree(NotebookOutline outline) {
  if (outline.bookmarks.isEmpty) return const [];
  final numbers = {
    for (final (index, id) in outline.pageIds.indexed) id: index + 1,
  };
  // The order in the file breaks ties: List.sort is not stable.
  final sorted =
      [
        for (final (index, b) in outline.bookmarks.indexed)
          if (numbers[b.pageId] case final page?) (b, page, index),
      ]..sort((a, b) {
        if (a.$2 != b.$2) return a.$2.compareTo(b.$2);
        final byHeight = a.$1.y.compareTo(b.$1.y);
        return byHeight != 0 ? byHeight : a.$3.compareTo(b.$3);
      });
  final rows = <BookmarkRow>[];
  for (final (bookmark, page, _) in sorted) {
    final deepest = rows.isEmpty ? 0 : rows.last.depth + 1;
    rows.add(
      BookmarkRow(bookmark, depth: min(bookmark.level, deepest), page: page),
    );
  }
  return rows;
}

/// A heading this little above a bookmark still goes under it: a bookmark
/// put at a heading comes first.
const _sameHeight = 8.0;

/// Bookmarks and headings in reading order.
///
/// Bookmarks decide the structure. A heading goes under the bookmark before
/// it (at the margin if there is none); below that, `##` goes under `#`.
List<OutlineRow> outlineRows(
  NotebookOutline outline,
  List<PageHeading> Function(String pageId) headingsOf, {
  OutlineFilter filter = OutlineFilter.all,
}) {
  final bookmarks = filter == OutlineFilter.headings
      ? const <BookmarkRow>[]
      : bookmarkTree(outline);
  if (filter == OutlineFilter.bookmarks) return bookmarks;

  final rows = <OutlineRow>[];
  var next = 0;
  var base = 0;
  // Levels of the headings the current one is inside.
  final open = <int>[];
  void takeBookmarks(bool Function(BookmarkRow row) test) {
    while (next < bookmarks.length && test(bookmarks[next])) {
      final row = bookmarks[next++];
      rows.add(row);
      base = row.depth + 1;
      open.clear();
    }
  }

  for (final (index, pageId) in outline.pageIds.indexed) {
    final page = index + 1;
    for (final heading in headingsOf(pageId)) {
      takeBookmarks(
        (row) =>
            row.page < page ||
            (row.page == page && row.y <= heading.y + _sameHeight),
      );
      while (open.isNotEmpty && open.last >= heading.level) {
        open.removeLast();
      }
      rows.add(
        HeadingRow(
          key: heading.key,
          depth: base + open.length,
          title: heading.title,
          pageId: pageId,
          page: page,
          y: heading.y,
        ),
      );
      open.add(heading.level);
    }
  }
  takeBookmarks((_) => true);
  return rows;
}

/// [rows] without what is inside the [collapsed] ones, each with whether
/// there is something inside it.
List<({OutlineRow row, bool parent})> visibleRows(
  List<OutlineRow> rows,
  Set<String> collapsed,
) {
  final result = <({OutlineRow row, bool parent})>[];
  int? hiddenBelow;
  for (final (index, row) in rows.indexed) {
    if (hiddenBelow != null && row.depth > hiddenBelow) continue;
    final parent = index + 1 < rows.length && rows[index + 1].depth > row.depth;
    hiddenBelow = parent && collapsed.contains(row.key) ? row.depth : null;
    result.add((row: row, parent: parent));
  }
  return result;
}

/// The new levels when bookmark [id] and what is inside it move by [by]
/// (1 = child of the one before, -1 = out). Null if it cannot move there.
Map<String, int>? shiftedLevels(NotebookOutline outline, String id, int by) {
  final tree = bookmarkTree(outline);
  final index = tree.indexWhere((row) => row.key == id);
  if (index < 0) return null;
  final depth = tree[index].depth + by;
  if (depth < 0 || depth > (index == 0 ? 0 : tree[index - 1].depth + 1)) {
    return null;
  }
  return {id: depth, ..._inside(tree, index, by)};
}

/// The levels of what is inside bookmark [id] once it is removed: one less.
Map<String, int> levelsWithout(NotebookOutline outline, String id) {
  final tree = bookmarkTree(outline);
  final index = tree.indexWhere((row) => row.key == id);
  return index < 0 ? const {} : _inside(tree, index, -1);
}

Map<String, int> _inside(List<BookmarkRow> tree, int index, int by) => {
  for (final row
      in tree.skip(index + 1).takeWhile((r) => r.depth > tree[index].depth))
    row.key: row.depth + by,
};

/// The level for a new bookmark on [pageId] at height [y]: beside the one
/// before it, or beside the one after if that is deeper, so that no other
/// bookmark changes parent.
int levelForNew(NotebookOutline outline, String pageId, double y) {
  final page = outline.pageIds.toList().indexOf(pageId) + 1;
  final tree = bookmarkTree(outline);
  final after = tree.indexWhere(
    (row) => row.page > page || (row.page == page && row.y > y),
  );
  final before = after < 0 ? tree.length - 1 : after - 1;
  return max(
    before < 0 ? 0 : tree[before].depth,
    after < 0 ? 0 : tree[after].depth,
  );
}
