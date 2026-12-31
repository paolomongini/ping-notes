import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';

/// Where to insert pages or chapters: inside chapter [chapterId], before the
/// item at [index] (`null` = at the end).
final class Position {
  const new(this.chapterId, [this.index]);

  final String chapterId;
  final int? index;
}

/// Where a chapter sits: inside chapter `parentId` (null = top level), at
/// `index` among its items.
typedef ChapterPlace = ({String? parentId, int index});

/// The structure of a notebook, without where its pages are stored:
/// title, nested chapters, bookmarks, conflict flags, settings.
///
/// This is what edits and undo work on. Page file names are a storage
/// detail added back when committing (see [toManifest]).
final class NotebookOutline {
  new({
    required this.id,
    required this.title,
    List<Chapter> chapters = const [],
    List<Bookmark> bookmarks = const [],
    Set<String> conflicts = const {},
    Map<String, Json> pageEntryExtras = const {},
    this.settings = const {},
    this.extra = const {},
  }) : chapters = List.unmodifiable(chapters),
       bookmarks = List.unmodifiable(bookmarks),
       conflicts = Set.unmodifiable(conflicts),
       pageEntryExtras = Map.unmodifiable(pageEntryExtras);

  final String id;
  final String title;
  final List<Chapter> chapters;
  final List<Bookmark> bookmarks;

  /// Pages created by a sync conflict, shown with a yellow background.
  final Set<String> conflicts;

  /// Unknown fields of manifest page entries (from a newer Pin), so they
  /// survive the manifest being rebuilt on save.
  final Map<String, Json> pageEntryExtras;

  final Json settings;
  final Json extra;

  factory fromManifest(Manifest manifest) => NotebookOutline(
    id: manifest.id,
    title: manifest.title,
    chapters: manifest.chapters,
    bookmarks: manifest.bookmarks,
    conflicts: {
      for (final MapEntry(:key, :value) in manifest.pages.entries)
        if (value.conflict) key,
    },
    pageEntryExtras: {
      for (final MapEntry(:key, :value) in manifest.pages.entries)
        if (value.extra.isNotEmpty) key: value.extra,
    },
    settings: manifest.settings,
    extra: manifest.extra,
  );

  /// [files] maps every page id in the outline to its file in `pages/`.
  ///
  /// [sizes] gives each page's size for the manifest entry, where known.
  Manifest toManifest({
    required Map<String, String> files,
    Map<String, PageSize> sizes = const {},
    required int revision,
    String? parentRevisionHash,
  }) {
    final missing = pageIds.where((id) => !files.containsKey(id)).toList();
    if (missing.isNotEmpty) {
      throw StateError('No file for pages $missing');
    }
    return Manifest(
      id: id,
      title: title,
      revision: revision,
      parentRevisionHash: parentRevisionHash,
      chapters: chapters,
      pages: {
        for (final pageId in pageIds)
          pageId: PageEntry(
            file: files[pageId]!,
            conflict: conflicts.contains(pageId),
            size: sizes[pageId],
            extra: pageEntryExtras[pageId] ?? const {},
          ),
      },
      bookmarks: bookmarks,
      settings: settings,
      extra: extra,
    );
  }

  /// Page ids in reading order.
  Iterable<String> get pageIds sync* {
    for (final chapter in chapters) {
      yield* chapter.pageIds;
    }
  }

  bool containsPage(String pageId) => pageIds.contains(pageId);

  Chapter? findChapter(String chapterId) {
    Chapter? search(Iterable<Chapter> chapters) {
      for (final chapter in chapters) {
        if (chapter.id == chapterId) return chapter;
        final found = search(chapter.items.whereType<Chapter>());
        if (found != null) return found;
      }
      return null;
    }

    return search(chapters);
  }

  /// The position of [pageId], so it can be put back exactly there.
  Position? positionOfPage(String pageId) {
    Position? search(Chapter chapter) {
      for (final (index, item) in chapter.items.indexed) {
        switch (item) {
          case PageRef(pageId: final id) when id == pageId:
            return Position(chapter.id, index);
          case final Chapter child:
            final found = search(child);
            if (found != null) return found;
          case PageRef():
            break;
        }
      }
      return null;
    }

    for (final chapter in chapters) {
      final found = search(chapter);
      if (found != null) return found;
    }
    return null;
  }

  /// Where chapter [chapterId] sits: its parent (null = top level) and its
  /// index among the parent's items. Null if there is no such chapter.
  ChapterPlace? placeOfChapter(String chapterId) {
    ChapterPlace? search(List<ChapterItem> items, String? parentId) {
      for (final (index, item) in items.indexed) {
        if (item is! Chapter) continue;
        if (item.id == chapterId) return (parentId: parentId, index: index);
        final found = search(item.items, item.id);
        if (found != null) return found;
      }
      return null;
    }

    return search(chapters, null);
  }

  /// The items beside each other in chapter [parentId] (null = top level).
  List<ChapterItem> itemsOf(String? parentId) => parentId == null
      ? chapters
      : findChapter(parentId)?.items ?? const <ChapterItem>[];

  /// Like [insertItems], but a chapter can also go to the top level
  /// (`parentId` null).
  NotebookOutline insertChapter(ChapterPlace at, Chapter chapter) {
    final parentId = at.parentId;
    if (parentId != null) {
      return insertItems(Position(parentId, at.index), [chapter]);
    }
    return copyWith(
      chapters: [...chapters]
        ..insert(at.index.clamp(0, chapters.length), chapter),
    );
  }

  NotebookOutline copyWith({
    String? title,
    List<Chapter>? chapters,
    List<Bookmark>? bookmarks,
    Set<String>? conflicts,
    Json? settings,
  }) => NotebookOutline(
    id: id,
    title: title ?? this.title,
    chapters: chapters ?? this.chapters,
    bookmarks: bookmarks ?? this.bookmarks,
    conflicts: conflicts ?? this.conflicts,
    pageEntryExtras: pageEntryExtras,
    settings: settings ?? this.settings,
    extra: extra,
  );

  /// Returns the outline with [items] inserted at [at].
  /// Throws [ArgumentError] if the chapter does not exist.
  NotebookOutline insertItems(Position at, List<ChapterItem> items) {
    var found = false;
    Chapter visit(Chapter chapter) {
      if (chapter.id == at.chapterId) {
        found = true;
        final list = [...chapter.items];
        final index = (at.index ?? list.length).clamp(0, list.length);
        list.insertAll(index, items);
        return chapter.withItems(list);
      }
      return chapter.withItems([
        for (final item in chapter.items)
          if (item is Chapter) visit(item) else item,
      ]);
    }

    final updated = [for (final chapter in chapters) visit(chapter)];
    if (!found) {
      throw ArgumentError.value(at.chapterId, 'at', 'no such chapter');
    }
    return copyWith(chapters: updated);
  }

  /// Returns the outline with every item matching [test] removed, at any
  /// depth. Top-level chapters are removed too if they match.
  NotebookOutline removeItems(bool Function(ChapterItem item) test) {
    Chapter visit(Chapter chapter) => chapter.withItems([
      for (final item in chapter.items)
        if (!test(item))
          if (item is Chapter) visit(item) else item,
    ]);

    return copyWith(
      chapters: [
        for (final chapter in chapters)
          if (!test(chapter)) visit(chapter),
      ],
    );
  }

  /// Returns the outline with chapter [chapterId] replaced by [update].
  NotebookOutline updateChapter(
    String chapterId,
    Chapter Function(Chapter chapter) update,
  ) {
    Chapter visit(Chapter chapter) {
      if (chapter.id == chapterId) return update(chapter);
      return chapter.withItems([
        for (final item in chapter.items)
          if (item is Chapter) visit(item) else item,
      ]);
    }

    return copyWith(chapters: [for (final chapter in chapters) visit(chapter)]);
  }

  /// Comparable snapshot, for tests and change detection.
  Json toJson() => {
    'id': id,
    'title': title,
    'chapters': [for (final chapter in chapters) chapter.toChapterJson()],
    'bookmarks': [for (final bookmark in bookmarks) bookmark.toJson()],
    'conflicts': conflicts.toList()..sort(),
    'pageEntryExtras': pageEntryExtras,
    'settings': settings,
    'extra': extra,
  };
}

extension ChapterCopy on Chapter {
  Chapter withItems(List<ChapterItem> items) =>
      Chapter(id: id, title: title, items: items, extra: extra);

  Chapter withTitle(String title) =>
      Chapter(id: id, title: title, items: items, extra: extra);
}
