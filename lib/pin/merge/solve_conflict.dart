import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/merge/conflict_choice.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';

/// What the user can do with a page in doubt. Each is one undo step, and
/// what there was is kept in the history first, versions included.
extension SolveConflict on NotebookSession {
  /// Leaves the page as it is now.
  Future<void> keepMerged(String pageId) async {
    await saver.checkpoint();
    notebook.resolveConflict(pageId);
    await saver.flush();
  }

  /// Puts what was in doubt as in [version]. Does nothing if that version is
  /// no longer one of the page's.
  Future<void> useVersion(String pageId, PageVersion version) async {
    await saver.checkpoint();
    final conflict = notebook.outline.conflicts[pageId];
    final chosen = conflict?.versions.indexOf(version) ?? -1;
    if (conflict == null || chosen < 0) return;
    final versions = [
      for (final each in conflict.versions) await _read(pageId, each.file),
    ];
    PageData? base;
    if (conflict.base case final file?) {
      try {
        base = await _read(pageId, file);
      } on Object {
        // Then the whole element is taken from the version.
      }
    }
    await notebook.page(pageId);
    // What was written meanwhile, in another pane, stays.
    notebook.resolveConflict(
      pageId,
      page: chooseVersion(
        now: notebook.loadedPage(pageId)!,
        conflict: conflict,
        versions: versions,
        base: base,
        chosen: chosen,
      ),
    );
    await saver.flush();
  }

  /// Adds [version] as a page of its own, after [pageId] or after the page
  /// that one is fastened to. The page stays in doubt. Returns its id.
  Future<String> addVersion(String pageId, PageVersion version) async {
    final page = (await _read(
      pageId,
      version.file,
    )).duplicate(standardElements);
    var mother = pageId;
    for (
      var place = notebook.outline.attachmentOf(mother);
      place != null;
      place = notebook.outline.attachmentOf(mother)
    ) {
      mother = place.mother;
    }
    final at = notebook.outline.positionOfPage(mother);
    if (at == null) throw StateError('Page $mother is gone');
    notebook.insertPages([page], .new(at.chapterId, at.index! + 1));
    await saver.flush();
    return page.id;
  }

  Future<PageData> _read(String pageId, String file) =>
      directory.readPage(pageId, PageEntry(file: file), standardElements);
}
