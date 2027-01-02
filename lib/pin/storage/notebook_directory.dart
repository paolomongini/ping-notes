import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';

/// The manifest is missing, unreadable, or not a Pin manifest.
class NotebookFormatException implements Exception {
  new(this.message, [this.cause]);
  final String message;
  final Object? cause;
  @override
  String toString() =>
      'NotebookFormatException: $message'
      '${cause == null ? '' : ' ($cause)'}';
}

/// A page listed in the manifest cannot be read.
class PageUnreadableException implements Exception {
  new(this.pageId, this.file, this.cause);
  final String pageId;
  final String file;
  final Object cause;
  @override
  String toString() => 'PageUnreadableException: page $pageId ($file): $cause';
}

/// Tried to write a notebook made by a newer Pin.
class NotebookReadOnlyException implements Exception {
  new(this.format);
  final int format;
  @override
  String toString() =>
      'NotebookReadOnlyException: format $format is newer than '
      '${Manifest.currentFormat}';
}

/// A notebook on disk: a `<name>.pin/` folder.
///
/// ```text
/// manifest.json            the commit: the only file ever replaced
/// pages/<id>.<hash>.json   page contents, immutable
/// assets/<sha256>.<ext>    PDFs and images, immutable, named by content
/// ```
class NotebookDirectory {
  new(this.root);

  static const extension = '.pin';
  static const manifestName = 'manifest.json';
  static const pagesDirName = 'pages';
  static const assetsDirName = 'assets';

  final Directory root;

  File get manifestFile => File(p.join(root.path, manifestName));
  Directory get pagesDir => Directory(p.join(root.path, pagesDirName));
  Directory get assetsDir => Directory(p.join(root.path, assetsDirName));

  File pageFile(String fileName) => File(p.join(pagesDir.path, fileName));
  File assetFile(String fileName) => File(p.join(assetsDir.path, fileName));

  /// Creates a notebook with one chapter holding one empty page.
  static Future<NotebookDirectory> create(
    Directory root, {
    required String title,
    PageSize pageSize = PageSize.a4Portrait,
  }) async {
    final notebook = await prepare(root);
    final page = PageData(id: PinId.page(), size: pageSize);
    final pageFileName = await notebook.writePage(page);
    await notebook.commit(
      Manifest(
        id: PinId.notebook(),
        title: title,
        chapters: [
          Chapter(id: PinId.chapter(), title: title, items: [PageRef(page.id)]),
        ],
        pages: {page.id: PageEntry(file: pageFileName, size: page.size)},
      ),
    );
    return notebook;
  }

  /// Creates the folder structure without a manifest, for callers that write
  /// their own pages and then [commit] (e.g. importers).
  /// Throws [ArgumentError] if [root] exists and is not empty.
  static Future<NotebookDirectory> prepare(Directory root) async {
    if (root.existsSync() && root.listSync().isNotEmpty) {
      throw ArgumentError.value(root.path, 'root', 'is not empty');
    }
    final notebook = NotebookDirectory(root);
    await notebook.pagesDir.create(recursive: true);
    await notebook.assetsDir.create(recursive: true);
    return notebook;
  }

  /// Throws [NotebookFormatException] if the manifest is missing or corrupt.
  /// A manifest from a newer Pin is returned; check
  /// [Manifest.isNewerFormat] and open it read-only.
  Future<Manifest> readManifest() async {
    final List<int> bytes;
    try {
      bytes = await manifestFile.readAsBytes();
    } on FileSystemException catch (e) {
      throw NotebookFormatException('Cannot read ${manifestFile.path}', e);
    }
    try {
      return Manifest.decode(bytes);
    } on Object catch (e) {
      // FormatException for bad JSON, TypeError for wrong field types.
      throw NotebookFormatException('Corrupt ${manifestFile.path}', e);
    }
  }

  /// Throws [PageUnreadableException] if the file is missing or corrupt.
  Future<PageData> readPage(
    String pageId,
    PageEntry entry,
    ElementRegistry registry,
  ) async {
    try {
      final page = PageData.decode(
        await pageFile(entry.file).readAsBytes(),
        registry,
      );
      if (page.id != pageId) {
        throw FormatException('File holds page ${page.id}');
      }
      return page;
    } on Object catch (e) {
      throw PageUnreadableException(pageId, entry.file, e);
    }
  }

  /// Writes [page] and returns its file name for the manifest.
  /// Content-addressed: an identical page already on disk is not rewritten.
  /// Nothing is visible to readers until [commit].
  Future<String> writePage(PageData page) async {
    final fileName = page.fileName;
    final file = pageFile(fileName);
    if (!file.existsSync()) await writeFileAtomically(file, page.encode());
    return fileName;
  }

  /// Stores [bytes] as an asset and returns its file name, `<sha256>.<ext>`.
  /// The same content is stored once, however many pages use it.
  Future<String> putAsset(Uint8List bytes, String extension) async {
    final ext = extension.startsWith('.') ? extension.substring(1) : extension;
    final fileName = '${sha256.convert(bytes)}.${ext.toLowerCase()}';
    final file = assetFile(fileName);
    if (!file.existsSync()) await writeFileAtomically(file, bytes);
    return fileName;
  }

  /// Makes [manifest] the current state of the notebook, atomically.
  ///
  /// Every page file it lists must exist, except files [previous] (the
  /// manifest being replaced) already listed: a page whose file went missing
  /// (e.g. a bad sync) must not stop the rest of the notebook from saving.
  Future<void> commit(Manifest manifest, {Manifest? previous}) async {
    if (manifest.isNewerFormat) {
      throw NotebookReadOnlyException(manifest.format);
    }
    final alreadyListed = {
      for (final entry in previous?.pages.values ?? const <PageEntry>[])
        entry.file,
    };
    final missing = [
      for (final entry in manifest.pages.values)
        if (!alreadyListed.contains(entry.file) &&
            !pageFile(entry.file).existsSync())
          entry.file,
    ];
    if (missing.isNotEmpty) {
      throw StateError('Commit references unwritten page files: $missing');
    }
    await writeFileAtomically(manifestFile, manifest.encode());
  }

  /// Deletes page files no manifest in [keep] refers to, and temporary files
  /// left by interrupted writes. Returns the deleted file names.
  ///
  /// Pass the current manifest plus any other version still needed (e.g. the
  /// last synced one, which merges use as the common ancestor).
  Future<List<String>> deleteUnreferencedPageFiles(
    Iterable<Manifest> keep,
  ) async {
    final referenced = {
      for (final manifest in keep)
        for (final entry in manifest.pages.values) entry.file,
    };
    final deleted = <String>[];
    for (final dir in [root, pagesDir, assetsDir]) {
      if (!dir.existsSync()) continue;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final isTemp = name.endsWith(tempFileSuffix);
        final isOrphanPage =
            dir.path == pagesDir.path && !referenced.contains(name);
        if (isTemp || isOrphanPage) {
          await entity.delete();
          deleted.add(name);
        }
      }
    }
    return deleted;
  }
}
