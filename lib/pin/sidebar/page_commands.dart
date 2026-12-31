import 'package:flutter/widgets.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/sidebar/outline_rows.dart';
import 'package:saber/pin/sidebar/sidebar_dialogs.dart';

/// A point of the notebook: a page and a height on it, in points.
typedef NotebookPlace = ({String pageId, double y});

/// Adds a blank page beside [pageId], with its size and paper (white beside
/// a PDF page). Returns its id, or null if [pageId] is gone.
Future<String?> addBlankPage(
  OpenNotebook notebook,
  String pageId, {
  bool before = false,
}) async {
  PageBackground? paper;
  try {
    paper = (await notebook.page(pageId)).background;
  } on Object {
    paper = null; // Unreadable page: white paper.
  }
  final at = notebook.outline.positionOfPage(pageId);
  if (at == null) return null;
  final page = PageData(
    id: PinId.page(),
    size: notebook.pageSize(pageId),
    background: paper is PatternBackground ? paper : const PatternBackground(),
  );
  notebook.insertPages([
    page,
  ], Position(at.chapterId, at.index! + (before ? 0 : 1)));
  return page.id;
}

/// Asks for a name and puts a bookmark at [place].
Future<void> addBookmarkAt(
  BuildContext context,
  OpenNotebook notebook,
  NotebookPlace place,
) async {
  final number = notebook.outline.pageIds.toList().indexOf(place.pageId) + 1;
  final title = await askName(
    context,
    title: 'Nuovo segnalibro',
    initial: 'Pagina $number',
  );
  // The page may have been deleted while the dialog was open.
  final outline = notebook.outline;
  if (title == null || !context.mounted) return;
  if (!outline.containsPage(place.pageId)) return;
  notebook.addBookmark(
    Bookmark(
      id: PinId.bookmark(),
      pageId: place.pageId,
      title: title,
      y: place.y,
      level: levelForNew(outline, place.pageId, place.y),
    ),
  );
}

/// What `OpenNotebook.movePages` needs after the page at index [from] was
/// dragged to index [to] (counted without it), taking all of [moved] along
/// in reading order. Null if nothing would change.
({List<String> pageIds, Position at})? pagesDraggedTo(
  NotebookOutline outline,
  Set<String> moved, {
  required int from,
  required int to,
}) {
  final ids = outline.pageIds.toList();
  final pageIds = ids.where(moved.contains).toList();
  final rest = ids.where((id) => !moved.contains(id)).toList();
  if (rest.isEmpty || pageIds.isEmpty) return null;
  // The first page after the drop that is not moving itself.
  final next = ([
    ...ids,
  ]..removeAt(from)).skip(to).where((id) => !moved.contains(id)).firstOrNull;
  final index = next == null ? rest.length : rest.indexOf(next);
  final after = [...rest]..insertAll(index, pageIds);
  if (ids.indexed.every((page) => after[page.$1] == page.$2)) return null;

  // Positions count without the moved pages.
  final without = outline.removeItems(
    (item) => item is PageRef && moved.contains(item.pageId),
  );
  if (next != null)
    return (pageIds: pageIds, at: without.positionOfPage(next)!);
  final last = without.positionOfPage(rest.last)!;
  return (pageIds: pageIds, at: Position(last.chapterId, last.index! + 1));
}
