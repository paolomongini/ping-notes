import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/merge/page_marks.dart';
import 'package:ping_notes/pin/merge/three_way.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// A version shown beside its page: of which page in doubt, and which one.
typedef ShownVersion = ({
  String pageId,
  PageConflict conflict,
  int index,

  /// The page it is a version of: [pageId], or a post-it on it.
  String original,
  String file,
  Attachment? fastened,
});

/// The versions of the pages in doubt as guests of the notebook: read-only
/// pages at the right of the merged one, with their post-its, and what to
/// mark on all of them. They are read when first shown.
class VersionsBeside extends ChangeNotifier implements GuestPages, MarkSource {
  new(this.notebook, this._directory) {
    notebook.guests = this;
  }

  final OpenNotebook notebook;
  final NotebookDirectory _directory;

  NotebookOutline? _outline;
  final _guests = <String, ShownVersion>{};
  final _beside = <String, List<String>>{};
  final _notes = <String, List<Attachment>>{};

  /// Follows the notebook: what is in doubt may change at any time.
  void _update() {
    final outline = notebook.outline;
    if (identical(outline, _outline)) return;
    _outline = outline;
    _guests.clear();
    _beside.clear();
    _notes.clear();
    for (final MapEntry(key: pageId, value: conflict)
        in outline.conflicts.entries) {
      var page = pageId;
      var place = outline.attachmentOf(page);
      while (place != null) {
        page = place.mother;
        place = outline.attachmentOf(page);
      }
      for (final (index, version) in conflict.versions.indexed) {
        void add(String original, String file, Attachment? fastened) {
          final id = _idOf(index, original, file, pageId);
          if (_guests.containsKey(id)) return;
          _guests[id] = (
            pageId: pageId,
            conflict: conflict,
            index: index,
            original: original,
            file: file,
            fastened: fastened,
          );
          for (final child
              in version.attachments[original] ?? const <Attachment>[]) {
            // Sheets have no room between the versions.
            final childFile = version.attached[child.pageId];
            if (!child.isPostIt || childFile == null) continue;
            final childId = _idOf(index, child.pageId, childFile, pageId);
            // A damaged file may fasten a post-it to itself.
            if (_guests.containsKey(childId)) continue;
            (_notes[id] ??= []).add(child.copyWith(pageId: childId));
            add(child.pageId, childFile, child);
          }
        }

        add(pageId, version.file, null);
        (_beside[page] ??= []).add(_idOf(index, pageId, version.file, pageId));
      }
    }
  }

  /// The file name has the hash of the page: the same id, the same content.
  static String _idOf(int index, String page, String file, String of) =>
      '$of~$index~$page~$file';

  /// The versions to show beside numbered page [pageId]: its own, then those
  /// of what is fastened to it.
  List<String> beside(String pageId) {
    _update();
    return _beside[pageId] ?? const [];
  }

  /// The post-its on a version.
  List<Attachment> notesOn(String id) {
    _update();
    return _notes[id] ?? const [];
  }

  ShownVersion? versionOf(String id) {
    _update();
    return _guests[id];
  }

  /// The page that shows version [index] of [pageId].
  String? idOf(String pageId, int index) {
    final version = notebook.outline.conflicts[pageId]?.versions;
    return version == null || index < 0 || index >= version.length
        ? null
        : _idOf(index, pageId, version[index].file, pageId);
  }

  @override
  bool contains(String pageId) {
    _update();
    return _guests.containsKey(pageId);
  }

  @override
  PageSize? sizeOf(String pageId) {
    final original = versionOf(pageId)?.original;
    return original == null ? null : notebook.pageSize(original);
  }

  @override
  StickSide? stickOf(String pageId) => versionOf(pageId)?.fastened?.stick;

  @override
  Future<PageData> read(String pageId) async {
    final shown = versionOf(pageId);
    if (shown == null) throw StateError('This version is gone');
    final page = await _read(shown.original, shown.file);
    return PageData.fromJson({
      ...page.toJson(),
      'id': pageId,
      'elements': [
        // The views keep things by element: here each has its own id.
        for (final element in page.elements)
          {...element.toJson(), 'id': _element(element.id, shown)},
      ],
    }, standardElements);
  }

  /// A post-it in doubt is there twice: on its page, and on its own.
  static String _element(String id, ShownVersion shown) =>
      '$id~${shown.index}~${shown.pageId}';

  Future<PageData> _read(String pageId, String file) =>
      _directory.readPage(pageId, PageEntry(file: file), standardElements);

  // ---- Marks ----

  final _versions = <(String, String, String), PageVersions?>{};
  final _marks = <String, (PageData, PageVersions, PageMarks)>{};

  @override
  PageMarks? of(String pageId) {
    final page = notebook.loadedPage(pageId);
    final shown = versionOf(pageId);
    final conflict = notebook.outline.conflicts[shown?.original ?? pageId];
    if (page == null || (shown == null && conflict == null)) return null;

    final versions = shown == null || conflict != null
        ? _compared(shown?.original ?? pageId, conflict!)
        : _comparedNotes(shown);
    if (versions == null) {
      // At least what is in doubt, without which lines.
      final doubts = PageMarks(
        elements: {
          for (final id in conflict?.doubts ?? const <String>{})
            if (id != PageConflict.pageItself) id: .doubt,
        },
        page: conflict?.doubts.contains(PageConflict.pageItself) ?? false,
      );
      return shown == null
          ? doubts
          : doubts.renamed((id) => _element(id, shown));
    }
    if (_marks[pageId] case (final was, final by, final marks)
        when identical(was, page) && identical(by, versions)) {
      return marks;
    }
    final marks = shown == null
        // There one writes: only the doubts.
        ? versions.ofMerged(page).doubts
        : versions
              .ofVersion(Side.values[shown.index])
              .renamed((id) => _element(id, shown));
    _marks[pageId] = (page, versions, marks);
    return marks;
  }

  PageVersions? _compared(String pageId, PageConflict conflict) =>
      conflict.versions.length != 2
      ? null
      : _comparison(
          pageId,
          conflict.versions.first.file,
          conflict.versions.last.file,
          base: conflict.base,
          doubts: conflict.doubts,
        );

  /// A post-it both versions have, not in doubt itself.
  PageVersions? _comparedNotes(ShownVersion shown) {
    final versions = shown.conflict.versions;
    if (versions.length != 2) return null;
    final first = versions.first.attached[shown.original];
    final second = versions.last.attached[shown.original];
    return first == null || second == null
        ? null
        : _comparison(shown.original, first, second);
  }

  PageVersions? _comparison(
    String pageId,
    String first,
    String second, {
    String? base,
    Set<String> doubts = const {},
  }) {
    final key = (pageId, first, second);
    if (!_versions.containsKey(key)) {
      _versions[key] = null;
      unawaited(_compare(key, base, doubts));
    }
    return _versions[key];
  }

  Future<void> _compare(
    (String, String, String) key,
    String? base,
    Set<String> doubts,
  ) async {
    final (pageId, first, second) = key;
    PageData? was;
    try {
      if (base != null) was = await _read(pageId, base);
    } on Object {
      // Then all that differs is marked.
    }
    try {
      _versions[key] = PageVersions(
        base: was,
        first: await _read(pageId, first),
        second: await _read(pageId, second),
        doubts: doubts,
      );
      notifyListeners();
    } on Object {
      // The elements are marked as a whole.
    }
  }
}
