import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';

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

/// One of the versions of a page in doubt, as a device saved it.
final class PageVersion {
  const new({
    required this.file,
    required this.device,
    required this.time,
    this.attached = const {},
    this.attachments = const {},
  });

  /// File name inside `pages/`, or compressed in the history.
  final String file;

  /// The name of the device, shown to the user.
  final String device;
  final DateTime time;

  /// What was fastened to the page then: the files of those pages, by id, and
  /// how each is fastened, by mother.
  final Map<String, String> attached;
  final Map<String, List<Attachment>> attachments;

  Json toJson() => {
    'file': file,
    'device': device,
    'time': time.toUtc().toIso8601String(),
    if (attached.isNotEmpty) ...{
      'attached': attached,
      'attachments': Attachment.allToJson(attachments),
    },
  };

  static PageVersion? tryParse(Object? json) {
    if (json is! Json) return null;
    final file = json['file'], time = json['time'], device = json['device'];
    if (file is! String) return null;
    return PageVersion(
      file: file,
      device: device is String ? device : '?',
      time:
          (time is String ? DateTime.tryParse(time) : null)?.toUtc() ??
          DateTime.utc(1970),
      attached: {
        if (json['attached'] case final Json attached)
          for (final MapEntry(:key, :value) in attached.entries)
            if (value is String) key: value,
      },
      attachments: Attachment.parseAll(json['attachments']),
    );
  }

  @override
  bool operator ==(Object other) => other is PageVersion && other.file == file;

  @override
  int get hashCode => file.hashCode;
}

/// Two devices changed the same things of a page: what is in doubt, and the
/// versions to choose from.
final class PageConflict {
  new({
    this.base,
    List<PageVersion> versions = const [],
    Set<String> doubts = const {},
  }) : versions = List.unmodifiable(versions),
       doubts = Set.unmodifiable(doubts);

  /// In [doubts], stands for the page itself: its paper, its size.
  static const pageItself = 'page';

  /// The file of the last version both had, if there are two [versions] and
  /// it is known.
  final String? base;
  final List<PageVersion> versions;

  /// The elements of the merged page that are in doubt.
  final Set<String> doubts;

  Iterable<String> get files => [
    ?base,
    for (final version in versions) ...[
      version.file,
      ...version.attached.values,
    ],
  ];

  Json toJson() => {
    'base': ?base,
    'versions': [for (final version in versions) version.toJson()],
    'doubts': doubts.toList()..sort(),
  };

  @override
  bool operator ==(Object other) =>
      other is PageConflict &&
      other.base == base &&
      listEquals(other.versions, versions) &&
      setEquals(other.doubts, doubts);

  @override
  int get hashCode => Object.hash(
    base,
    Object.hashAll(versions),
    Object.hashAllUnordered(doubts),
  );
}

/// Where the current version of a page is stored.
final class PageEntry {
  const new({
    required this.file,
    this.conflict,
    this.size,
    this.extra = const {},
  });

  /// File name inside `pages/`.
  final String file;

  /// The page's size, copied here so a view can lay out every page without
  /// reading its file. Null in manifests written before it was added.
  final PageSize? size;

  /// Set when two devices changed the same things of the page, until the
  /// user decides.
  final PageConflict? conflict;

  /// Unknown fields, written back unchanged.
  final Json extra;

  static const _keys = {..._keysWithoutSize, 'size'};

  /// Every file the page needs, the versions in doubt included.
  Iterable<String> get files => [file, ...?conflict?.files];

  Json toJson() => {
    ...extra,
    'file': file,
    'conflict': conflict != null,
    ...?conflict?.toJson(),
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
      conflict: json['conflict'] == true
          ? PageConflict(
              base: switch (json['base']) {
                final String file => file,
                _ => null,
              },
              versions: [
                if (json['versions'] case final List<Object?> versions)
                  for (final version in versions)
                    ?PageVersion.tryParse(version),
              ],
              doubts: {
                if (json['doubts'] case final List<Object?> doubts)
                  ...doubts.whereType<String>(),
              },
            )
          : null,
      size: size,
      extra: extraFields(json, size == null ? _keysWithoutSize : _keys),
    );
  }

  static const _keysWithoutSize = {
    'file',
    'conflict',
    'base',
    'versions',
    'doubts',
  };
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

/// Which side of a page a sheet hangs from.
enum SheetSide { left, right }

/// The side of a post-it that sticks to the page. Its text stays upright.
enum StickSide {
  top,
  right,
  bottom,
  left;

  /// The next one, clockwise.
  StickSide get next => values[(index + 1) % values.length];
}

/// A page fastened to another page (its mother) instead of being listed in a
/// chapter. The mother's list order is the order of its sheets from top to
/// bottom, and of its post-its from the lowest to the one in front.
final class Attachment {
  const new({
    required this.pageId,
    this.kind = sheet,
    this.side = SheetSide.right,
    this.x = 0,
    this.y = 0,
    this.stick = StickSide.top,
    this.opacity = 1,
    this.extra = const {},
  });

  /// A sheet beside its mother.
  static const sheet = 'sheet';

  /// A small page on top of its mother.
  static const postIt = 'postit';

  final String pageId;

  /// [sheet], [postIt], or a kind from a newer Pin: kept as is, and not shown.
  final String kind;

  /// Only for a [sheet].
  final SheetSide side;

  /// Only for a [postIt]: its top left corner on the mother, in points, the
  /// side that sticks, and how opaque its paper is (not what is on it).
  final double x;
  final double y;
  final StickSide stick;
  final double opacity;

  /// Unknown fields, written back unchanged.
  final Json extra;

  bool get isSheet => kind == sheet;
  bool get isPostIt => kind == postIt;

  Attachment copyWith({
    String? pageId,
    SheetSide? side,
    double? x,
    double? y,
    StickSide? stick,
    double? opacity,
  }) => Attachment(
    pageId: pageId ?? this.pageId,
    kind: kind,
    side: side ?? this.side,
    x: x ?? this.x,
    y: y ?? this.y,
    stick: stick ?? this.stick,
    opacity: opacity ?? this.opacity,
    extra: extra,
  );

  Json toJson() => {
    ...extra,
    'page': pageId,
    'kind': kind,
    if (isSheet) 'side': side.name,
    if (isPostIt) ...{'x': x, 'y': y, 'stick': stick.name, 'opacity': opacity},
  };

  /// Null if it does not say which page: that page, if any, is recovered as
  /// one in no chapter.
  static Attachment? tryParse(Object? json) {
    if (json is! Json) return null;
    final pageId = json['page'], kind = json['kind'];
    if (pageId is! String || kind is! String) return null;
    // How it looks: a bad value must not lose the page.
    double number(String key, double fallback) => switch (json[key]) {
      final num n when n.isFinite => n.toDouble(),
      _ => fallback,
    };
    final isPostIt = kind == postIt;
    return Attachment(
      pageId: pageId,
      kind: kind,
      x: isPostIt ? number('x', 0) : 0,
      y: isPostIt ? number('y', 0) : 0,
      stick: isPostIt
          ? StickSide.values.asNameMap()[json['stick']] ?? StickSide.top
          : StickSide.top,
      opacity: isPostIt ? number('opacity', 1).clamp(0.1, 1).toDouble() : 1,
      side: json['side'] == 'left' ? SheetSide.left : SheetSide.right,
      extra: extraFields(json, {
        'page',
        'kind',
        if (kind == sheet) 'side',
        if (isPostIt) ...{'x', 'y', 'stick', 'opacity'},
      }),
    );
  }

  /// By mother. What cannot be read is left out rather than making the
  /// notebook unreadable.
  static Map<String, List<Attachment>> parseAll(Object? json) => {
    if (json is Json)
      for (final MapEntry(:key, :value) in json.entries)
        if (value is List && value.isNotEmpty)
          key: [for (final item in value) ?tryParse(item)],
  };

  static Json allToJson(Map<String, List<Attachment>> attachments) => {
    for (final MapEntry(:key, :value) in attachments.entries)
      key: [for (final attachment in value) attachment.toJson()],
  };

  /// [pageId] and every page fastened to it, however deep, mothers first.
  /// Ends even if a damaged file makes them go in circles.
  static Iterable<String> withAttached(
    Map<String, List<Attachment>> attachments,
    String pageId, [
    Set<String>? seen,
  ]) sync* {
    final visited = seen ?? {};
    if (!visited.add(pageId)) return;
    yield pageId;
    for (final child in attachments[pageId] ?? const <Attachment>[]) {
      yield* withAttached(attachments, child.pageId, visited);
    }
  }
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
    this.savedAt,
    List<Chapter> chapters = const [],
    Map<String, PageEntry> pages = const {},
    List<Bookmark> bookmarks = const [],
    this.attachments = const {},
    this.settings = const {},
    this.extra = const {},
  }) : chapters = List.unmodifiable(chapters),
       pages = Map.unmodifiable(pages),
       bookmarks = List.unmodifiable(bookmarks);

  /// The newest notebook format this Pin can write.
  ///
  /// 2 added [attachments]. A notebook of format 1 has none and is read as
  /// it is; the next save writes it as 2.
  /// 3 added [savedAt], the versions of pages in doubt and the `history` folder: an older Pin would delete
  /// the page files that only the history uses, so it opens it read-only.
  static const currentFormat = 3;

  final int format;
  final String id;
  final String title;

  /// Incremented on every commit.
  final int revision;

  /// Used by sync to find the common ancestor of two versions.
  final String? parentRevisionHash;

  /// When it was committed (UTC). Null in notebooks from before format 3.
  final DateTime? savedAt;

  final List<Chapter> chapters;
  final Map<String, PageEntry> pages;
  final List<Bookmark> bookmarks;

  /// The pages fastened to other pages, by mother.
  final Map<String, List<Attachment>> attachments;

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
    'savedAt',
    'chapters',
    'pages',
    'bookmarks',
    'attachments',
    'settings',
  };

  /// Every page file this state needs.
  Set<String> get pageFiles => {
    for (final entry in pages.values) ...entry.files,
  };

  /// Page ids in reading order across all chapters. The pages fastened to
  /// them are only in [attachments].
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
    void visitAttached(String mother, SheetSide? side) {
      for (final child in attachments[mother] ?? const <Attachment>[]) {
        if (!pages.containsKey(child.pageId)) {
          problems.add('Missing page ${child.pageId} is attached to $mother');
        }
        if (child.isSheet && side != null && child.side != side) {
          problems.add('Sheet ${child.pageId} is not on the side of $mother');
        }
        if (seen.add(child.pageId)) {
          visitAttached(
            child.pageId,
            child.isSheet ? side ?? child.side : null,
          );
        } else {
          problems.add('Page ${child.pageId} is listed twice');
        }
      }
    }

    for (final pageId in pageIds) {
      if (!pages.containsKey(pageId)) {
        problems.add('Chapter references missing page $pageId');
      }
      if (!seen.add(pageId)) problems.add('Page $pageId is listed twice');
    }
    pageIds.toSet().forEach((id) => visitAttached(id, null));
    for (final mother in attachments.keys) {
      if (!seen.contains(mother)) problems.add('Attached to unknown $mother');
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
    'savedAt': ?savedAt?.toUtc().toIso8601String(),
    'chapters': [for (final chapter in chapters) chapter.toChapterJson()],
    'pages': {
      for (final MapEntry(:key, :value) in pages.entries) key: value.toJson(),
    },
    'bookmarks': [for (final bookmark in bookmarks) bookmark.toJson()],
    'attachments': Attachment.allToJson(attachments),
    'settings': settings,
  };

  factory fromJson(Json json) => Manifest(
    format: json['format']! as int,
    id: json['id']! as String,
    title: json['title']! as String,
    revision: json['revision'] as int? ?? 0,
    parentRevisionHash: json['parentRevisionHash'] as String?,
    savedAt: switch (json['savedAt']) {
      final String time => DateTime.tryParse(time)?.toUtc(),
      _ => null,
    },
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
    attachments: Attachment.parseAll(json['attachments']),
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
    String? id,
    String? title,
    int? revision,
    List<Chapter>? chapters,
    Map<String, PageEntry>? pages,
    List<Bookmark>? bookmarks,
    Map<String, List<Attachment>>? attachments,
  }) => Manifest(
    format: format,
    id: id ?? this.id,
    title: title ?? this.title,
    revision: revision ?? this.revision,
    parentRevisionHash: parentRevisionHash,
    savedAt: savedAt,
    chapters: chapters ?? this.chapters,
    pages: pages ?? this.pages,
    bookmarks: bookmarks ?? this.bookmarks,
    attachments: attachments ?? this.attachments,
    settings: settings,
    extra: extra,
  );
}
