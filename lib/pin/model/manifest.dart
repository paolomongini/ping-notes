import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/model/geometry.dart';

/// An entry in a chapter: a page or a nested chapter.
sealed class ChapterItem {
  const new();

  Json toJson();

  factory fromJson(Json json) {
    if (json['page'] case final String pageId) return PageRef(pageId);
    if (json['chapter'] case final Json chapter) {
      return Chapter.fromJson(chapter);
    }
    throw FormatException('Invalid chapter item: $json');
  }
}

final class PageRef extends ChapterItem {
  const new(this.pageId);

  final String pageId;

  @override
  Json toJson() => {'page': pageId};
}

/// A chapter holds pages and sub-chapters in a single order, nested to any
/// depth.
final class Chapter extends ChapterItem {
  new({
    required this.id,
    required this.title,
    List<ChapterItem> items = const [],
    this.extra = const {},
  }) : items = List.unmodifiable(items);

  final String id;
  final String title;
  final List<ChapterItem> items;
  final Json extra;

  static const _keys = {'id', 'title', 'items'};

  Json toChapterJson() => {
    ...extra,
    'id': id,
    'title': title,
    'items': [for (final item in items) item.toJson()],
  };

  @override
  Json toJson() => {'chapter': toChapterJson()};

  factory fromJson(Json json) => Chapter(
    id: json['id']! as String,
    title: json['title']! as String,
    items: [
      for (final item in json['items']! as List)
        ChapterItem.fromJson(item as Json),
    ],
    extra: extraFields(json, _keys),
  );

  /// Page ids in reading order, descending into sub-chapters.
  Iterable<String> get pageIds sync* {
    for (final item in items) {
      switch (item) {
        case PageRef(:final pageId):
          yield pageId;
        case final Chapter chapter:
          yield* chapter.pageIds;
      }
    }
  }
}

/// Where the current version of a page is stored.
final class PageEntry {
  const new({
    required this.file,
    this.conflict = false,
    this.size,
    this.extra = const {},
  });

  /// File name inside `pages/`.
  final String file;

  /// The page's size, copied here so a view can lay out every page without
  /// reading its file. Null in manifests written before it was added.
  final PageSize? size;

  /// Set on the copy created when two devices changed the same page.
  /// Shown with a yellow background until the user resolves it.
  final bool conflict;

  /// Unknown fields, written back unchanged.
  final Json extra;

  static const _keys = {'file', 'conflict', 'size'};

  Json toJson() => {
    ...extra,
    'file': file,
    'conflict': conflict,
    if (size != null) 'size': size!.toJson(),
  };

  factory fromJson(Json json) {
    // The size is only a layout hint: a malformed one must not make the
    // notebook unreadable. It is ignored, and kept as is in [extra].
    PageSize? size;
    try {
      size = json['size'] == null ? null : PageSize.fromJson(json['size']);
    } on FormatException {
      size = null;
    }
    return PageEntry(
      file: json['file']! as String,
      conflict: json['conflict'] as bool? ?? false,
      size: size,
      extra: extraFields(json, size == null ? _keysWithoutSize : _keys),
    );
  }

  static const _keysWithoutSize = {'file', 'conflict'};
}

final class Bookmark {
  const new({
    required this.id,
    required this.pageId,
    required this.title,
    this.y = 0,
    this.level = 0,
    this.extra = const {},
  });

  final String id;
  final String pageId;
  final String title;

  /// Vertical position on the page, in points.
  final double y;

  /// How deep it is nested under the bookmarks before it (0 = outermost).
  /// What is shown may be less deep: see `bookmarkTree`.
  final int level;

  /// Unknown fields, written back unchanged.
  final Json extra;

  static const _keys = {'id', 'page', 'title', 'y', 'level'};

  Bookmark copyWith({String? title, int? level}) => Bookmark(
    id: id,
    pageId: pageId,
    title: title ?? this.title,
    y: y,
    level: level ?? this.level,
    extra: extra,
  );

  Json toJson() => {
    ...extra,
    'id': id,
    'page': pageId,
    'title': title,
    'y': y,
    if (level != 0) 'level': level,
  };

  factory fromJson(Json json) => Bookmark(
    id: json['id']! as String,
    pageId: json['page']! as String,
    title: json['title']! as String,
    y: (json['y'] as num? ?? 0).toDouble(),
    // Only how it is shown: a bad value must not make the notebook
    // unreadable.
    level: switch (json['level']) {
      final int level when level > 0 => level,
      _ => 0,
    },
    extra: extraFields(json, _keys),
  );
}

/// `manifest.json`: the committed state of a notebook.
///
/// Writing a new manifest is the commit: it names exactly which page files
/// make up the notebook. Everything else in the folder is immutable.
final class Manifest {
  new({
    this.format = currentFormat,
    required this.id,
    required this.title,
    this.revision = 0,
    this.parentRevisionHash,
    List<Chapter> chapters = const [],
    Map<String, PageEntry> pages = const {},
    List<Bookmark> bookmarks = const [],
    this.settings = const {},
    this.extra = const {},
  }) : chapters = List.unmodifiable(chapters),
       pages = Map.unmodifiable(pages),
       bookmarks = List.unmodifiable(bookmarks);

  /// The newest notebook format this Pin can write.
  static const currentFormat = 1;

  final int format;
  final String id;
  final String title;

  /// Incremented on every commit.
  final int revision;

  /// Used by sync to find the common ancestor of two versions.
  final String? parentRevisionHash;

  final List<Chapter> chapters;
  final Map<String, PageEntry> pages;
  final List<Bookmark> bookmarks;

  /// Notebook settings (default page size, background, …). Kept as raw JSON
  /// until each setting has a typed home.
  final Json settings;

  /// Unknown fields (e.g. tags, until they are designed), written back as is.
  final Json extra;

  /// First 16 hex digits of the SHA-256 of [encode]. The next commit stores
  /// it as its [parentRevisionHash], chaining versions so sync can find the
  /// common ancestor of two copies.
  String get revisionHash =>
      sha256.convert(encode()).toString().substring(0, 16);

  /// Written by a newer Pin: open read-only, never write it back.
  bool get isNewerFormat => format > currentFormat;

  static const _keys = {
    'format',
    'id',
    'title',
    'revision',
    'parentRevisionHash',
    'chapters',
    'pages',
    'bookmarks',
    'settings',
  };

  /// Page ids in reading order across all chapters.
  Iterable<String> get pageIds sync* {
    for (final chapter in chapters) {
      yield* chapter.pageIds;
    }
  }

  /// Inconsistencies a reader should tolerate but report: references to
  /// pages without an entry, pages referenced twice, entries never referenced.
  List<String> problems() {
    final problems = <String>[];
    final seen = <String>{};
    for (final pageId in pageIds) {
      if (!pages.containsKey(pageId)) {
        problems.add('Chapter references missing page $pageId');
      }
      if (!seen.add(pageId)) problems.add('Page $pageId is listed twice');
    }
    for (final pageId in pages.keys) {
      if (!seen.contains(pageId)) problems.add('Page $pageId is in no chapter');
    }
    return problems;
  }

  Json toJson() => {
    ...extra,
    'format': format,
    'id': id,
    'title': title,
    'revision': revision,
    'parentRevisionHash': parentRevisionHash,
    'chapters': [for (final chapter in chapters) chapter.toChapterJson()],
    'pages': {
      for (final MapEntry(:key, :value) in pages.entries) key: value.toJson(),
    },
    'bookmarks': [for (final bookmark in bookmarks) bookmark.toJson()],
    'settings': settings,
  };

  factory fromJson(Json json) => Manifest(
    format: json['format']! as int,
    id: json['id']! as String,
    title: json['title']! as String,
    revision: json['revision'] as int? ?? 0,
    parentRevisionHash: json['parentRevisionHash'] as String?,
    chapters: [
      for (final chapter in json['chapters'] as List? ?? const [])
        Chapter.fromJson(chapter as Json),
    ],
    pages: {
      for (final MapEntry(:key, :value)
          in (json['pages'] as Json? ?? const {}).entries)
        key: PageEntry.fromJson(value! as Json),
    },
    bookmarks: [
      for (final bookmark in json['bookmarks'] as List? ?? const [])
        Bookmark.fromJson(bookmark as Json),
    ],
    settings: json['settings'] as Json? ?? const {},
    extra: extraFields(json, _keys),
  );

  /// Indented so the file is easy to read and diff.
  List<int> encode() =>
      utf8.encode(const JsonEncoder.withIndent('  ').convert(toJson()));

  factory decode(List<int> bytes) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Json) throw const FormatException('Manifest is not an object');
    return Manifest.fromJson(json);
  }

  Manifest copyWith({
    String? title,
    int? revision,
    List<Chapter>? chapters,
    Map<String, PageEntry>? pages,
    List<Bookmark>? bookmarks,
  }) => Manifest(
    format: format,
    id: id,
    title: title ?? this.title,
    revision: revision ?? this.revision,
    parentRevisionHash: parentRevisionHash,
    chapters: chapters ?? this.chapters,
    pages: pages ?? this.pages,
    bookmarks: bookmarks ?? this.bookmarks,
    settings: settings,
    extra: extra,
  );
}
