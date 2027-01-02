import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/pin_id.dart';

/// Title of the chapter that collects pages no chapter referenced.
const recoveredChapterTitle = 'Recovered pages';

/// Makes a manifest consistent without losing any page:
///
/// - chapter items pointing to pages without an entry are dropped (there is
///   no content to lose);
/// - a page listed twice keeps its first position;
/// - a page is fastened to one mother only, the first one found, and a sheet
///   of a sheet is on the same side as that sheet;
/// - page entries nothing references (their mother is gone, or they are
///   fastened in circles) are appended to a
///   "Recovered pages" chapter, so saving never drops them and cleanup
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

  final attachments = <String, List<Attachment>>{};
  void cleanAttached(String mother, SheetSide? side) {
    final kept = <Attachment>[];
    for (final child in manifest.attachments[mother] ?? const <Attachment>[]) {
      if (!_keep(child.pageId, manifest, seen, repairs)) continue;
      if (child.isSheet && side != null && child.side != side) {
        repairs.add('Sheet ${child.pageId} moved to the side of $mother');
        kept.add(child.copyWith(side: side));
      } else {
        kept.add(child);
      }
    }
    if (kept.isNotEmpty) attachments[mother] = kept;
    for (final child in kept) {
      cleanAttached(child.pageId, child.isSheet ? child.side : null);
    }
  }

  seen.toList().forEach((id) => cleanAttached(id, null));

  // First the ones fastened to nothing that exists, so that what is fastened
  // to them stays so; then the ones in circles.
  final orphans = <String>[];
  void recover(String pageId) {
    if (!seen.add(pageId)) return;
    orphans.add(pageId);
    cleanAttached(pageId, null);
  }

  final attached = {
    for (final MapEntry(key: mother, value: children)
        in manifest.attachments.entries)
      if (manifest.pages.containsKey(mother))
        for (final child in children) child.pageId,
  };
  manifest.pages.keys.where((id) => !attached.contains(id)).forEach(recover);
  manifest.pages.keys.forEach(recover);
  if (orphans.isNotEmpty) {
    repairs.add(
      'Recovered ${orphans.length} pages that were nowhere: $orphans',
    );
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

  // Nothing else to say about it: what was fastened to it is recovered.
  if (repairs.isEmpty) repairs.add('Dropped attachments to unknown pages');

  return (
    manifest.copyWith(
      chapters: chapters,
      bookmarks: bookmarks,
      attachments: attachments,
    ),
    repairs,
  );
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
