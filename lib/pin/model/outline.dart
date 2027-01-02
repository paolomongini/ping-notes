import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';

/// Where to insert pages or chapters: inside chapter [chapterId], before the
/// item at [index] (`null` = at the end).
final class Position {
  const new(this.chapterId, [this.index]);

  final String chapterId;
  final int? index;
}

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
    this.attachments = const {},
    Map<String, PageConflict> conflicts = const {},
    Map<String, Json> pageEntryExtras = const {},
    this.settings = const {},
    this.extra = const {},
  }) : chapters = List.unmodifiable(chapters),
       bookmarks = List.unmodifiable(bookmarks),
       conflicts = Map.unmodifiable(conflicts),
       pageEntryExtras = Map.unmodifiable(pageEntryExtras);

  final String id;
  final String title;
  final List<Chapter> chapters;
  final List<Bookmark> bookmarks;

  /// The pages fastened to other pages, by mother.
  final Map<String, List<Attachment>> attachments;

  /// The pages where two devices changed the same things, by page.
  final Map<String, PageConflict> conflicts;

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
    attachments: manifest.attachments,
    conflicts: {
      for (final MapEntry(:key, :value) in manifest.pages.entries)
        key: ?value.conflict,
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
    DateTime? savedAt,
  }) {
    final missing = allPageIds.where((id) => !files.containsKey(id)).toList();
    if (missing.isNotEmpty) {
      throw StateError('No file for pages $missing');
    }
    return Manifest(
      id: id,
      title: title,
      revision: revision,
      parentRevisionHash: parentRevisionHash,
      savedAt: savedAt,
      chapters: chapters,
      pages: {
        for (final pageId in allPageIds)
          pageId: PageEntry(
            file: files[pageId]!,
            conflict: conflicts[pageId],
            size: sizes[pageId],
            extra: pageEntryExtras[pageId] ?? const {},
          ),
      },
      bookmarks: bookmarks,
      attachments: attachments,
      settings: settings,
      extra: extra,
    );
  }

  /// Page ids in reading order: the numbered pages, without what is
  /// fastened to them. See [allPageIds].
  Iterable<String> get pageIds sync* {
    for (final chapter in chapters) {
      yield* chapter.pageIds;
    }
  }

  /// Every page of the notebook, the ones fastened to others included: what
  /// is loaded and saved.
  late final Set<String> allPageIds = Set.unmodifiable(withAttached(pageIds));

  /// [pageIds] and every page fastened to them, however deep.
  Set<String> withAttached(Iterable<String> pageIds) {
    final seen = <String>{};
    for (final id in pageIds) {
      Attachment.withAttached(attachments, id, seen).forEach((_) {});
    }
    return seen;
  }

  /// Every page that can be shown, in reading order: each numbered page, then
  /// the sheets at its sides, however deep. [number] is the one of the
  /// numbered page.
  Iterable<({String pageId, int number})> get readingOrder sync* {
    final seen = <String>{};
    // A page, what is stuck on it, then the sheets beside it.
    Iterable<String> attached(String mother) sync* {
      for (final child in attachments[mother] ?? const <Attachment>[]) {
        if (!child.isPostIt || !seen.add(child.pageId)) continue;
        yield child.pageId;
        yield* attached(child.pageId);
      }
      for (final child in attachments[mother] ?? const <Attachment>[]) {
        if (!child.isSheet || !seen.add(child.pageId)) continue;
        yield child.pageId;
        yield* attached(child.pageId);
      }
    }

    for (final (index, pageId) in pageIds.indexed) {
      yield (pageId: pageId, number: index + 1);
      for (final child in attached(pageId)) {
        yield (pageId: child, number: index + 1);
      }
    }
  }

  /// Whether [pageId] is in the notebook, listed or fastened to another.
  bool containsPage(String pageId) => allPageIds.contains(pageId);

  /// The page [pageId] is fastened to, and how; null for a numbered page.
  ({String mother, Attachment attachment})? attachmentOf(String pageId) {
    for (final MapEntry(key: mother, value: children) in attachments.entries) {
      for (final child in children) {
        if (child.pageId == pageId) return (mother: mother, attachment: child);
      }
    }
    return null;
  }

  /// The sticky side of [pageId] if it is a post-it, or null.
  StickSide? stickOf(String pageId) {
    final attachment = attachmentOf(pageId)?.attachment;
    return attachment != null && attachment.isPostIt ? attachment.stick : null;
  }

  /// The sheets at the [side] of [mother], from top to bottom.
  List<Attachment> sheetsOf(String mother, SheetSide side) => [
    for (final child in attachments[mother] ?? const <Attachment>[])
      if (child.isSheet && child.side == side) child,
  ];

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

  NotebookOutline copyWith({
    String? title,
    List<Chapter>? chapters,
    List<Bookmark>? bookmarks,
    Map<String, List<Attachment>>? attachments,
    Map<String, PageConflict>? conflicts,
    Json? settings,
  }) => NotebookOutline(
    id: id,
    title: title ?? this.title,
    chapters: chapters ?? this.chapters,
    bookmarks: bookmarks ?? this.bookmarks,
    attachments: attachments ?? this.attachments,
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
    'attachments': Attachment.allToJson(attachments),
    'conflicts': {
      for (final MapEntry(:key, :value) in conflicts.entries)
        key: value.toJson(),
    },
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
