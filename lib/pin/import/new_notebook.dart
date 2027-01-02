import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// Creates a notebook `<parent>/<title>.ping` (or `<title> (2).ping`, …) with
/// one chapter holding the pages [build] returns.
///
/// [build] receives a staging notebook to store assets in. See
/// [createNotebookFrom].
Future<NotebookDirectory> createNotebook({
  required Directory parent,
  required String title,
  required Future<({List<PageData> pages, Json settings})> Function(
    NotebookDirectory staging,
  )
  build,
}) => createNotebookFrom(
  parent: parent,
  title: title,
  build: (staging) async {
    final (:pages, :settings) = await build(staging);
    final files = {
      for (final page in pages) page.id: await staging.writePage(page),
    };
    return Manifest(
      id: PinId.notebook(),
      title: title,
      chapters: [
        Chapter(
          id: PinId.chapter(),
          title: title,
          items: [for (final page in pages) PageRef(page.id)],
        ),
      ],
      pages: {
        for (final page in pages)
          page.id: PageEntry(file: files[page.id]!, size: page.size),
      },
      settings: settings,
    );
  },
);

/// Creates a notebook `<parent>/<title>.ping` (or `<title> (2).ping`, …) from
/// the manifest [build] returns, after writing its pages and assets in the
/// staging notebook it receives.
///
/// Everything is written to a hidden temporary folder that is renamed into
/// place at the end, so a failure or crash never leaves a half-made notebook.
Future<NotebookDirectory> createNotebookFrom({
  required Directory parent,
  required String title,
  required Future<Manifest> Function(NotebookDirectory staging) build,
}) async {
  final temp = Directory(p.join(parent.path, '.${PinId.generate('new')}.tmp'));
  try {
    final staging = await NotebookDirectory.prepare(temp);
    await staging.commit(await build(staging));

    final target = uniqueNotebookFolder(parent, title);
    await temp.rename(target.path);
    return NotebookDirectory(target);
  } catch (_) {
    if (temp.existsSync()) await temp.delete(recursive: true);
    rethrow;
  }
}

/// `<parent>/<title>.ping`, or `<title> (2).ping`, … if taken, also by one
/// with the old extension.
Directory uniqueNotebookFolder(Directory parent, String title) {
  final base = safeFolderName(title);
  for (var n = 1; ; n++) {
    final name = n == 1 ? base : '$base ($n)';
    final path = p.join(parent.path, name);
    final dir = Directory('$path${NotebookDirectory.extension}');
    final old = Directory('$path${NotebookDirectory.oldExtension}');
    if (_isFree(dir) && _isFree(old)) return dir;
  }
}

/// A file may have the name too.
bool _isFree(Directory folder) =>
    FileSystemEntity.typeSync(folder.path, followLinks: false) ==
    FileSystemEntityType.notFound;

/// A folder name that is valid on every platform Pin runs on: characters
/// Windows or POSIX forbid become `_`, Windows device names get a suffix,
/// and the name stays well under the 255-byte limit. The notebook's real
/// title is kept in its manifest.
String safeFolderName(String title) {
  var name = title
      .replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), '_')
      .trim()
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty) name = 'Notebook';
  if (RegExp(
    r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)',
    caseSensitive: false,
  ).hasMatch(name)) {
    name = '${name}_';
  }
  // Leave room for " (99).ping" within 255 bytes.
  while (utf8.encode(name).length > 200) {
    name = String.fromCharCodes(name.runes.take(name.runes.length - 1));
  }
  return name;
}
