import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/merge/notebook_merge.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/manifest_repair.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';
import 'package:ping_notes/pin/sync/sync_head.dart';

/// The notebook has pages in doubt, which a copy of its pages would lose.
class PagesInDoubtException implements Exception {
  const new(this.name);
  final String name;
  @override
  String toString() =>
      '"$name" has pages where two versions differ: choose there first.';
}

/// Whether the two can be versions of the same notebook: a page made in one is
/// in the other only if it comes from there.
bool areVersions(Manifest a, Manifest b) =>
    a.pages.keys.any(b.pages.containsKey);

/// Makes a notebook called [title] in [parent] with the pages of [first] and
/// then those of [second], each with its chapters. Neither is changed.
///
/// Every page is a copy, with a new id. The settings are those of [first].
Future<NotebookDirectory> joinNotebooks({
  required NotebookDirectory first,
  required NotebookDirectory second,
  required Directory parent,
  required String title,
}) => createNotebookFrom(
  parent: parent,
  title: title,
  build: (staging) async {
    final chapters = <Chapter>[];
    final pages = <String, PageEntry>{};
    final attachments = <String, List<Attachment>>{};
    final bookmarks = <Bookmark>[];
    final manifests = [await _read(first), await _read(second)];
    for (final (index, notebook) in [first, second].indexed) {
      final manifest = manifests[index];
      if (manifest.pages.values.any((entry) => entry.conflict != null)) {
        throw PagesInDoubtException(_nameOf(notebook));
      }
      final newIds = <String, String>{};
      for (final MapEntry(key: id, value: entry) in manifest.pages.entries) {
        final page = (await notebook.readPage(
          id,
          entry,
          standardElements,
        )).duplicate(standardElements);
        await _copyAssets(page.encode(), [notebook], staging);
        newIds[id] = page.id;
        pages[page.id] = PageEntry(
          file: await staging.writePage(page),
          size: page.size,
          extra: entry.extra,
        );
      }

      Chapter copy(Chapter chapter) =>
          Chapter.fromJson({
            ...chapter.toChapterJson(),
            'id': PinId.chapter(),
            'items': const <Object?>[],
          }).withItems([
            for (final item in chapter.items)
              switch (item) {
                PageRef(:final pageId) => PageRef(newIds[pageId]!),
                final Chapter child => copy(child),
              },
          ]);
      chapters.addAll(manifest.chapters.map(copy));
      manifest.attachments.forEach((mother, children) {
        if (newIds[mother] case final newMother?) {
          attachments[newMother] = [
            for (final child in children)
              if (newIds[child.pageId] case final id?)
                child.copyWith(pageId: id),
          ];
        }
      });
      for (final bookmark in manifest.bookmarks) {
        if (newIds[bookmark.pageId] case final id?) {
          bookmarks.add(
            Bookmark.fromJson({
              ...bookmark.toJson(),
              'id': PinId.bookmark(),
              'page': id,
            }),
          );
        }
      }
    }
    return Manifest(
      id: PinId.notebook(),
      title: title,
      savedAt: DateTime.now().toUtc(),
      chapters: chapters,
      pages: pages,
      bookmarks: bookmarks,
      attachments: attachments,
      settings: _settings(manifests.first, manifests.last),
      extra: manifests.first.extra,
    );
  },
);

/// Makes a notebook called [title] in [parent] with what is in [ours] and in
/// [theirs], two versions of the same one. Neither is changed.
///
/// What they both had before is not known: nothing is deleted, and what
/// differs is in doubt, with both versions to choose from.
Future<NotebookDirectory> mergeVersions({
  required NotebookDirectory ours,
  required NotebookDirectory theirs,
  required Directory parent,
  required String title,
}) => createNotebookFrom(
  parent: parent,
  title: title,
  build: (staging) async {
    final our = await _read(ours), their = await _read(theirs);
    final ourFiles = our.pageFiles;
    final now = DateTime.now().toUtc();
    VersionOrigin origin(NotebookDirectory of, Manifest m) => (
      device: _nameOf(of),
      time: m.savedAt ?? of.manifestFile.lastModifiedSync().toUtc(),
    );
    final merged = await mergeNotebooks(
      base: null,
      ours: our,
      theirs: their,
      oursFrom: origin(ours, our),
      theirsFrom: origin(theirs, their),
      now: now,
      readPage: (id, file) => (ourFiles.contains(file) ? ours : theirs)
          .readPage(id, PageEntry(file: file), standardElements),
    );
    for (final page in merged.pages) {
      await staging.writePage(page);
    }
    for (final file in merged.manifest.pageFiles) {
      final target = staging.pageFile(file);
      if (!target.existsSync()) {
        final from = ourFiles.contains(file) ? ours : theirs;
        final source = from.pageFile(file);
        // The versions of a page in doubt may be only in the history.
        final bytes = source.existsSync()
            ? await source.readAsBytes()
            : await from.history.readPageFile(file);
        if (!matchesName(file, bytes)) {
          throw FileSystemException('A page is damaged', source.path);
        }
        await target.writeAsBytes(bytes, flush: true);
      }
      await _copyAssets(await target.readAsBytes(), [ours, theirs], staging);
    }
    return Manifest.fromJson({
      ...merged.manifest.toJson(),
      'id': PinId.notebook(),
      'title': title,
      'revision': 0,
      'parentRevisionHash': null,
      'settings': _settings(merged.manifest, our),
    });
  },
);

String _nameOf(NotebookDirectory notebook) =>
    p.basenameWithoutExtension(notebook.root.path);

Future<Manifest> _read(NotebookDirectory notebook) async {
  final manifest = await notebook.readManifest();
  // What a newer Ping put in it could be lost.
  if (manifest.isNewerFormat) throw NotebookReadOnlyException(manifest.format);
  return repairManifest(manifest).$1;
}

/// The settings of [main], with what the files of both were called.
Json _settings(Manifest main, Manifest other) {
  Json names(Manifest manifest) =>
      switch (manifest.settings[PingFile.fileNamesKey]) {
        final Json names => names,
        _ => const {},
      };
  final all = {...names(other), ...names(main)};
  return {...main.settings, if (all.isNotEmpty) PingFile.fileNamesKey: all};
}

/// Copies to [to] the PDFs and images that [page] uses.
Future<void> _copyAssets(
  List<int> page,
  List<NotebookDirectory> from,
  NotebookDirectory to,
) async {
  for (final asset in assetsIn(page)) {
    final target = to.assetFile(asset);
    if (target.existsSync()) continue;
    final source = from
        .map((notebook) => notebook.assetFile(asset))
        .firstWhere(
          (file) => file.existsSync(),
          orElse: () => throw FileSystemException(
            'A PDF or an image is missing',
            from.first.assetFile(asset).path,
          ),
        );
    await source.copy(target.path);
  }
}
