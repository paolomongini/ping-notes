import 'dart:math';

import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/sidebar/outline_index.dart';

/// Where the sidebar's lines come from, in the default order of importance.
enum OutlineSource {
  /// Put by the user.
  bookmarks,

  /// The outline inside the PDFs.
  pdf,

  /// Markdown `#`.
  headings,
}

/// Which sources are shown, and which decide the structure: the first of
/// [order] is the strongest. Chosen by the user, for all notebooks.
final class OutlineSettings {
  const new({required this.order, required this.hidden});

  final List<OutlineSource> order;
  final Set<OutlineSource> hidden;

  List<OutlineSource> get shown => [
    for (final source in order)
      if (!hidden.contains(source)) source,
  ];

  /// From names separated by commas; anything unknown is ignored and
  /// missing sources go last.
  factory parse({required String order, required String hidden}) {
    Set<OutlineSource> sources(String names) => {
      for (final name in names.split(','))
        ?OutlineSource.values.asNameMap()[name],
    };
    return OutlineSettings(
      order: [
        ...{...sources(order), ...OutlineSource.values},
      ],
      hidden: sources(hidden),
    );
  }

  static String format(Iterable<OutlineSource> sources) =>
      sources.map((source) => source.name).join(',');
}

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

  /// The same line at another depth.
  OutlineRow at(int depth);
}

/// A line found in the pages: a heading or an entry of a PDF's outline.
final class FoundRow extends OutlineRow {
  const new({
    required this.source,
    required super.key,
    required super.depth,
    required super.title,
    required super.pageId,
    required super.page,
    required super.y,
  });

  final OutlineSource source;

  @override
  FoundRow at(int depth) => FoundRow(
    source: source,
    key: key,
    depth: depth,
    title: title,
    pageId: pageId,
    page: page,
    y: y,
  );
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

  @override
  BookmarkRow at(int depth) => BookmarkRow(bookmark, depth: depth, page: page);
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

/// Lines of a stronger source this little below another still come first: a
/// bookmark put at a heading goes above it.
const _sameHeight = 8.0;

/// The lines of the [shown] sources in one tree, in reading order. The order
/// of [shown] decides the structure: a line goes inside the last line of
/// each stronger source before it; lines of the same source nest by their
/// own level.
///
/// With bookmarks first and headings last:
///
/// ```text
/// Cap 1          bookmark
///   Cap 1.1      bookmark, child of the one before
///     # Title    heading
/// ```
List<OutlineRow> outlineRows(
  NotebookOutline outline, {
  required List<OutlineSource> shown,
  required List<OutlineEntry> Function(String pageId) headingsOf,
  required List<OutlineEntry> Function(String pageId) pdfEntriesOf,
}) {
  final pageIds = outline.pageIds.toList();
  // One list per source, strongest first, each in reading order.
  final lists = <List<({int level, OutlineRow row})>>[
    for (final source in shown)
      if (source == OutlineSource.bookmarks)
        [for (final row in bookmarkTree(outline)) (level: row.depth, row: row)]
      else
        [
          for (final (index, pageId) in pageIds.indexed)
            for (final entry
                in source == OutlineSource.pdf
                    ? pdfEntriesOf(pageId)
                    : headingsOf(pageId))
              (
                level: entry.level,
                row: FoundRow(
                  source: source,
                  key: entry.key,
                  depth: 0,
                  title: entry.title,
                  pageId: pageId,
                  page: index + 1,
                  y: entry.y,
                ),
              ),
        ],
  ];

  final next = List.filled(lists.length, 0);
  // The lines the next one could go inside, outermost first.
  final open = <({int rank, int level})>[];
  final rows = <OutlineRow>[];
  while (true) {
    // The first line in reading order, then the strongest one beside it.
    OutlineRow? first;
    for (final (rank, list) in lists.indexed) {
      if (next[rank] == list.length) continue;
      final row = list[next[rank]].row;
      if (first == null ||
          row.page < first.page ||
          (row.page == first.page && row.y < first.y)) {
        first = row;
      }
    }
    if (first == null) return rows;
    final start = first;
    final rank = lists.indexed
        .firstWhere(
          (list) =>
              next[list.$1] < list.$2.length &&
              list.$2[next[list.$1]].row.page == start.page &&
              list.$2[next[list.$1]].row.y <= start.y + _sameHeight,
        )
        .$1;
    final (:level, :row) = lists[rank][next[rank]++];
    while (open.isNotEmpty &&
        (open.last.rank > rank ||
            (open.last.rank == rank && open.last.level >= level))) {
      open.removeLast();
    }
    rows.add(row.at(open.length));
    open.add((rank: rank, level: level));
  }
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

/// The bookmark that [id] goes inside when it moves in by one level; null if
/// it cannot.
Bookmark? parentWhenNested(NotebookOutline outline, String id) {
  final tree = bookmarkTree(outline);
  final index = tree.indexWhere((row) => row.key == id);
  if (index < 0) return null;
  final depth = tree[index].depth;
  for (final row in tree.take(index).toList().reversed) {
    if (row.depth == depth) return row.bookmark;
    if (row.depth < depth) return null; // Already the first one inside it.
  }
  return null;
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
///
/// `others` are levels to store with it: a bookmark shown less deep than its
/// own level, because what it was inside is gone, stays where it is shown.
({int level, Map<String, int> others}) levelForNew(
  NotebookOutline outline,
  String pageId,
  double y,
) {
  final page = outline.pageIds.toList().indexOf(pageId) + 1;
  final tree = bookmarkTree(outline);
  final after = tree.indexWhere(
    (row) => row.page > page || (row.page == page && row.y > y),
  );
  final before = after < 0 ? tree.length - 1 : after - 1;
  return (
    level: max(
      before < 0 ? 0 : tree[before].depth,
      after < 0 ? 0 : tree[after].depth,
    ),
    others: {
      for (final row in tree.skip(before + 1))
        if (row.bookmark.level != row.depth) row.key: row.depth,
    },
  );
}
