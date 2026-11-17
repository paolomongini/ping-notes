import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/pin_id.dart';

/// Title of the chapter that collects pages no chapter referenced.
const recoveredChapterTitle = 'Pagine recuperate';

/// Makes a manifest consistent without losing any page:
///
/// - chapter items pointing to pages without an entry are dropped (there is
///   no content to lose);
/// - a page listed twice keeps its first position;
/// - page entries no chapter references are appended to a
///   "Pagine recuperate" chapter, so saving never drops them and cleanup
///   never deletes their files;
/// - bookmarks to pages that do not exist are dropped.
///
/// Returns the repaired manifest and a description of each repair (empty if
/// the manifest was already consistent, in which case it is returned as is).
(Manifest, List<String>) repairManifest(Manifest manifest) {
  if (manifest.problems().isEmpty &&
      manifest.bookmarks.every((b) => manifest.pages.containsKey(b.pageId))) {
    return (manifest, const []);
  }

  final repairs = <String>[];
  final seen = <String>{};

  Chapter clean(Chapter chapter) => chapter.withItems([
    for (final item in chapter.items)
      if (item is Chapter)
        clean(item)
      else if (item is PageRef && _keep(item.pageId, manifest, seen, repairs))
        item,
  ]);

  final chapters = [for (final chapter in manifest.chapters) clean(chapter)];

  final orphans = [
    for (final pageId in manifest.pages.keys)
      if (!seen.contains(pageId)) pageId,
  ];
  if (orphans.isNotEmpty) {
    repairs.add('Recovered ${orphans.length} pages in no chapter: $orphans');
    chapters.add(
      Chapter(
        id: PinId.chapter(),
        title: recoveredChapterTitle,
        items: [for (final pageId in orphans) PageRef(pageId)],
      ),
    );
  }

  final bookmarks = [
    for (final bookmark in manifest.bookmarks)
      if (manifest.pages.containsKey(bookmark.pageId)) bookmark,
  ];
  if (bookmarks.length != manifest.bookmarks.length) {
    repairs.add(
      'Dropped ${manifest.bookmarks.length - bookmarks.length} bookmarks '
      'to missing pages',
    );
  }

  return (manifest.copyWith(chapters: chapters, bookmarks: bookmarks), repairs);
}

bool _keep(
  String pageId,
  Manifest manifest,
  Set<String> seen,
  List<String> repairs,
) {
  if (!manifest.pages.containsKey(pageId)) {
    repairs.add('Dropped reference to missing page $pageId');
    return false;
  }
  if (!seen.add(pageId)) {
    repairs.add('Dropped second listing of page $pageId');
    return false;
  }
  return true;
}
