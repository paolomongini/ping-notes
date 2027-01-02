import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/merge/page_merge.dart';
import 'package:ping_notes/pin/merge/three_way.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/manifest_repair.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';

/// Merges the structure of two versions of a notebook: chapters, order of
/// the pages, post-its and sheets, bookmarks, settings. Where both changed
/// the same one, theirs stays.
///
/// [changed] says whether a side has another content for a page than [base].
/// A page deleted by one side stays if the other changed it, and so do the
/// chapter or the page it is in.
NotebookOutline mergeOutlines(
  NotebookOutline? base,
  NotebookOutline ours,
  NotebookOutline theirs, {
  required bool Function(Side side, String pageId) changed,
}) {
  final b = base == null ? null : _Tree.of(base);
  final o = _Tree.of(ours), t = _Tree.of(theirs);

  // What stays.
  final alive = <String>{};
  for (final id in {...t.nodes.keys, ...o.nodes.keys}) {
    final inOurs = o.nodes[id], inTheirs = t.nodes[id], was = b?.nodes[id];
    if ((inOurs != null && inTheirs != null) || was == null) {
      alive.add(id);
      continue;
    }
    final side = inOurs != null ? Side.ours : Side.theirs;
    final left = (inOurs ?? inTheirs)!;
    final touched = left.isPage
        ? changed(side, id.substring(1))
        : !sameJson(left.fields, was.fields);
    if (touched) alive.add(id);
  }

  // Where it goes. One side's moves can close a circle with the other's:
  // then theirs count, as in a tree that has none.
  String parentOf(String id, {required bool theirsOnly}) {
    final inOurs = o.nodes[id]?.parent, inTheirs = t.nodes[id]?.parent;
    if (inOurs == null || inTheirs == null) return (inTheirs ?? inOurs)!;
    if (theirsOnly) return inTheirs;
    return threeWay(
      b?.nodes[id]?.parent ?? inOurs,
      inOurs,
      inTheirs,
      onBoth: () => inTheirs,
    );
  }

  Map<String, String> parents({required bool theirsOnly}) {
    final result = <String, String>{};
    final pending = [...alive];
    while (pending.isNotEmpty) {
      final id = pending.removeLast();
      if (id == _Tree.root || result.containsKey(id)) continue;
      final parent = parentOf(id, theirsOnly: theirsOnly);
      result[id] = parent;
      // What holds something that stays must stay too.
      if (parent != _Tree.root && alive.add(parent)) pending.add(parent);
    }
    return result;
  }

  var parent = parents(theirsOnly: false);
  bool circular(String id) {
    final seen = <String>{};
    for (String? at = id; at != null && at != _Tree.root; at = parent[at]) {
      if (!seen.add(at)) return true;
    }
    return false;
  }

  if (alive.any(circular)) parent = parents(theirsOnly: true);

  final childrenOf = <String, Set<String>>{};
  parent.forEach((id, mother) => (childrenOf[mother] ??= {}).add(id));
  List<String> ordered(String container) => mergeOrder(
    b?.children[container] ?? const [],
    o.children[container] ?? const [],
    t.children[container] ?? const [],
    childrenOf[container] ?? const {},
  );

  Json fieldsOf(String id) {
    final our = o.nodes[id]?.fields, their = t.nodes[id]?.fields;
    if (our == null || their == null) return (their ?? our)!;
    return mergeFields(
      b?.nodes[id]?.fields,
      our,
      their,
      onBoth: (key) => their[key],
    );
  }

  Chapter chapter(String id) =>
      Chapter.fromJson({
        ...fieldsOf(id),
        'id': id.substring(1),
        'items': const <Object?>[],
      }).withItems([
        for (final child in ordered(id))
          if (child.startsWith(_Tree.page))
            PageRef(child.substring(1))
          else
            chapter(child),
      ]);

  final attachments = <String, List<Attachment>>{
    for (final mother in childrenOf.keys)
      if (mother.startsWith(_Tree.page))
        mother.substring(1): [
          for (final child in ordered(mother))
            ?Attachment.tryParse(_Tree.ungrouped(fieldsOf(child), child)),
        ],
  };
  final pages = {
    for (final id in alive)
      if (id.startsWith(_Tree.page)) id.substring(1),
  };

  final header = mergeFields(
    base == null ? null : _header(base),
    _header(ours),
    _header(theirs),
    onBoth: (key) => _header(theirs)[key],
  );
  Json part(String prefix) => {
    for (final MapEntry(:key, :value) in header.entries)
      if (key.startsWith(prefix)) key.substring(prefix.length): value,
  };

  return NotebookOutline(
    id: theirs.id,
    title: header['title']! as String,
    chapters: [
      for (final id in ordered(_Tree.root))
        if (id.startsWith(_Tree.chapter)) chapter(id),
    ],
    attachments: attachments,
    bookmarks: [
      for (final bookmark in _mergeBookmarks(base, ours, theirs))
        if (pages.contains(bookmark.pageId)) bookmark,
    ],
    conflicts: {
      for (final id in pages)
        id: ?_mergeConflict(
          base?.conflicts[id],
          ours.conflicts[id],
          theirs.conflicts[id],
        ),
    },
    pageEntryExtras: {
      for (final id in {
        ...ours.pageEntryExtras.keys,
        ...theirs.pageEntryExtras.keys,
      })
        if (pages.contains(id))
          id:
              threeWay(
                base?.pageEntryExtras[id],
                ours.pageEntryExtras[id],
                theirs.pageEntryExtras[id],
                onBoth: () =>
                    theirs.pageEntryExtras[id] ?? ours.pageEntryExtras[id],
              ) ??
              const {},
    },
    settings: part('s:'),
    extra: part('x:'),
  );
}

Json _header(NotebookOutline outline) => {
  'title': outline.title,
  for (final MapEntry(:key, :value) in outline.settings.entries)
    's:$key': value,
  for (final MapEntry(:key, :value) in outline.extra.entries) 'x:$key': value,
};

List<Bookmark> _mergeBookmarks(
  NotebookOutline? base,
  NotebookOutline ours,
  NotebookOutline theirs,
) {
  Map<String, Json> byId(NotebookOutline? outline) => {
    for (final bookmark in outline?.bookmarks ?? const <Bookmark>[])
      bookmark.id: bookmark.toJson(),
  };
  final was = byId(base), our = byId(ours), their = byId(theirs);
  final merged = <String, Bookmark>{};
  for (final id in {...their.keys, ...our.keys}) {
    final b = was[id], o = our[id], t = their[id];
    if (o == null || t == null) {
      final left = (o ?? t)!;
      if (b == null || !sameJson(left, b)) {
        merged[id] = Bookmark.fromJson(left);
      }
    } else {
      merged[id] = Bookmark.fromJson(
        mergeFields(b, o, t, onBoth: (key) => t[key]),
      );
    }
  }
  return [
    for (final id in mergeOrder([...was.keys], [...our.keys], [
      ...their.keys,
    ], merged.keys.toSet()))
      merged[id]!,
  ];
}

/// Solved on one side is solved; new doubts of either side stay.
PageConflict? _mergeConflict(
  PageConflict? base,
  PageConflict? ours,
  PageConflict? theirs,
) {
  if (ours == theirs) return theirs;
  if (ours == base) return theirs;
  if (theirs == base) return ours;
  final doubts = mergeSets<String>(
    base?.doubts ?? const {},
    ours?.doubts ?? const {},
    theirs?.doubts ?? const {},
  );
  final versions = mergeSets<PageVersion>(
    {...?base?.versions},
    {...?ours?.versions},
    {...?theirs?.versions},
  );
  return doubts.isEmpty || versions.isEmpty
      ? null
      : PageConflict(versions: [...versions], doubts: doubts);
}

/// The nodes of a notebook: chapters and pages, and what each is in (the
/// notebook itself, a chapter, or the page a sheet or post-it is fastened to).
final class _Tree {
  new of(NotebookOutline outline) {
    void visit(Chapter chapter, String parent) {
      final id = '${_Tree.chapter}${chapter.id}';
      if (nodes.containsKey(id)) return;
      _add(
        id,
        parent,
        chapter.toChapterJson()
          ..remove('id')
          ..remove('items'),
      );
      for (final item in chapter.items) {
        switch (item) {
          case PageRef(:final pageId):
            _add('$page$pageId', id, const {});
          case final Chapter child:
            visit(child, id);
        }
      }
    }

    for (final chapter in outline.chapters) {
      visit(chapter, root);
    }
    outline.attachments.forEach((mother, attached) {
      for (final child in attached) {
        _add('$page${child.pageId}', '$page$mother', _grouped(child));
      }
    });
  }

  static const root = '';
  static const page = 'p', chapter = 'c';

  final nodes = <String, ({String parent, Json fields, bool isPage})>{};
  final children = <String, List<String>>{};

  void _add(String id, String parent, Json fields) {
    if (nodes.containsKey(id)) return;
    nodes[id] = (parent: parent, fields: fields, isPage: id.startsWith(page));
    (children[parent] ??= []).add(id);
  }

  /// A place is one thing: not the x of one side with the y of the other.
  static Json _grouped(Attachment attachment) {
    final json = attachment.toJson()..remove('page');
    final x = json.remove('x'), y = json.remove('y');
    return {
      ...json,
      if (x != null) 'at': [x, y],
    };
  }

  static Json ungrouped(Json fields, String id) => {
    for (final MapEntry(:key, :value) in fields.entries)
      if (key != 'at') key: value,
    if (fields['at'] case [final Object? x, final Object? y]) ...{
      'x': x,
      'y': y,
    },
    'page': id.substring(1),
  };
}

/// Who saved a version and when, shown to the user.
typedef VersionOrigin = ({String device, DateTime time});

/// [pages] are the merged pages, whose files must be written before
/// [manifest] is committed.
typedef MergedNotebook = ({Manifest manifest, List<PageData> pages});

/// Merges two versions of a notebook that come from [base], the last one
/// both had; null if they never met.
///
/// A page both changed is merged element by element. What cannot be merged
/// is marked in doubt: the page shows the newest version, and both stay in
/// reach. [readPage] reads the pages both changed, of any of the three.
Future<MergedNotebook> mergeNotebooks({
  required Manifest? base,
  required Manifest ours,
  required Manifest theirs,
  required VersionOrigin oursFrom,
  required VersionOrigin theirsFrom,
  required DateTime now,
  required Future<PageData> Function(String pageId, String file) readPage,
}) async {
  final outline = mergeOutlines(
    base == null ? null : NotebookOutline.fromManifest(base),
    NotebookOutline.fromManifest(ours),
    NotebookOutline.fromManifest(theirs),
    changed: (side, id) =>
        side.of(ours, theirs).pages[id]?.file != base?.pages[id]?.file,
  );
  final newest = oursFrom.time.isAfter(theirsFrom.time)
      ? Side.ours
      : Side.theirs;

  final entries = <String, PageEntry>{};
  final conflicts = {...outline.conflicts};
  final merged = <PageData>[];
  for (final id in outline.allPageIds) {
    final was = base?.pages[id], our = ours.pages[id], their = theirs.pages[id];
    if (our == null || their == null || our.file == their.file) {
      // Kept because what is in it stays: then the base has it at least.
      entries[id] = (their ?? our ?? was)!;
      continue;
    }
    if (our.file == was?.file || their.file == was?.file) {
      entries[id] = our.file == was?.file ? their : our;
      continue;
    }
    PageData? common;
    if (was != null) {
      try {
        common = await readPage(id, was.file);
      } on Object {
        // Without it nothing is deleted, and more is in doubt.
      }
    }
    final (:page, :doubts) = mergePages(
      common,
      await readPage(id, our.file),
      await readPage(id, their.file),
      prefer: newest,
    );
    merged.add(page);
    entries[id] = PageEntry(file: page.fileName, size: page.size);
    if (doubts.isEmpty) continue;
    PageVersion version(Manifest side, VersionOrigin from) {
      final tree = Attachment.withAttached(side.attachments, id).toList();
      return PageVersion(
        file: side.pages[id]!.file,
        device: from.device,
        time: from.time,
        attached: {
          for (final child in tree.skip(1)) child: ?side.pages[child]?.file,
        },
        attachments: {
          for (final mother in tree) mother: ?side.attachments[mother],
        },
      );
    }

    final old = conflicts[id];
    conflicts[id] = PageConflict(
      base: old == null && common != null ? was!.file : null,
      versions: {
        ...?old?.versions,
        version(ours, oursFrom),
        version(theirs, theirsFrom),
      }.toList(),
      doubts: {...?old?.doubts, ...doubts},
    );
  }

  final (manifest, _) = repairManifest(
    outline
        .copyWith(conflicts: conflicts)
        .toManifest(
          files: {
            for (final MapEntry(:key, :value) in entries.entries)
              key: value.file,
          },
          sizes: {
            for (final MapEntry(:key, :value) in entries.entries)
              key: ?value.size,
          },
          revision:
              (ours.revision > theirs.revision
                  ? ours.revision
                  : theirs.revision) +
              1,
          parentRevisionHash: theirs.revisionHash,
          savedAt: now,
        ),
  );
  return (manifest: manifest, pages: merged);
}
