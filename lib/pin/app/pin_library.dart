import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/elements/ink_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_render.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/paper/paper.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// How Pin notebooks appear in the home screens (Recent, Browse).
///
/// The app identifies notes by paths relative to its documents folder; a Pin
/// notebook is identified by its folder path, ending in `.ping`.
abstract final class PinLibrary {
  /// Name of the preview image inside a notebook folder. It is derived data
  /// (not in the manifest) and is rebuilt whenever it is missing.
  static const thumbnailName = 'thumbnail.png';

  /// Width of the preview in pixels.
  static const thumbnailWidth = 360;

  static bool isNotebookPath(String path) => NotebookDirectory.isNotebook(path);

  /// The title shown on a card: the folder name without `.ping`.
  static String displayName(String path) => p.basenameWithoutExtension(path);

  /// Where the folders of the notebooks are, if not in the library itself:
  /// there, a notebook is then a file.
  static String? workDirectory;

  /// The folder that has those of the notebooks, each at its library path.
  static String get notebooksDirectory =>
      p.normalize(workDirectory ?? FileManager.documentsDirectory);

  /// A notebook's preview.
  static File thumbnailFile(String notebookPath) => workDirectory == null
      ? FileManager.getFile(thumbnailPath(notebookPath))
      : File('$workDirectory${thumbnailPath(notebookPath)}');

  /// Path (relative to the documents folder) of a notebook's preview.
  static String thumbnailPath(String notebookPath) =>
      '$notebookPath/$thumbnailName';

  /// Library path of an absolute notebook folder.
  static String relativePath(Directory root) =>
      libraryPath(root.path, from: notebooksDirectory);

  /// [path] relative to [from], as the app writes it: a leading `/` and `/`
  /// separators on every platform (Windows paths use `\`).
  static String libraryPath(String path, {required String from}) =>
      '/${p.split(p.relative(path, from: from)).join('/')}';

  /// Puts a notebook at the top of the "Recent" list.
  static void markRecentlyOpened(String notebookPath) {
    final recents = stows.recentFiles;
    recents.value
      ..remove(notebookPath)
      ..insert(0, notebookPath);
    while (recents.value.length > FileManager.maxRecentlyAccessedFiles) {
      recents.value.removeLast();
    }
    recents.notifyListeners();
  }

  /// Renders the first page of [notebook] to its preview image and tells
  /// The cards to reload it. Failures are logged, never thrown: a
  /// missing preview only shows "no preview".
  static Future<void> updateThumbnail(NotebookDirectory notebook) async {
    try {
      final manifest = await notebook.readManifest();
      final firstId = manifest.pageIds.firstOrNull;
      if (firstId == null) return;
      final page = await notebook.readPage(
        firstId,
        manifest.pages[firstId]!,
        standardElements,
      );
      final png = await _renderPng(notebook, page, manifest.settings);
      if (png == null) return;
      await writeFileAtomically(
        File(p.join(notebook.root.path, thumbnailName)),
        png,
      );
      // The cards listen here to reload their preview.
      FileManager.fileWriteStream.add(
        FileOperation(FileOperationType.write, relativePath(notebook.root)),
      );
    } on Object catch (e) {
      debugPrint('Pin: could not update thumbnail of ${notebook.root}: $e');
    }
  }

  static Future<Uint8List?> _renderPng(
    NotebookDirectory notebook,
    PageData page,
    Json settings,
  ) async {
    const width = thumbnailWidth;
    final height = (thumbnailWidth * page.size.height / page.size.width)
        .round();
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final paper = switch (page.background) {
      PatternBackground(color: final int color) => ui.Color(color),
      _ => const ui.Color(0xffffffff),
    };
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..color = paper,
    );

    if (page.background case PdfBackground(:final asset, page: final index)) {
      final document = await PdfDocument.openFile(
        notebook.assetFile(asset).path,
      );
      try {
        if (index < document.pages.length) {
          final rendered = await document.pages[index].render(
            fullWidth: width.toDouble(),
            fullHeight: height.toDouble(),
            backgroundColor: 0xffffffff,
          );
          if (rendered != null) {
            final image = await rendered.createImage();
            rendered.dispose();
            canvas.drawImage(image, ui.Offset.zero, ui.Paint());
            image.dispose();
          }
        }
      } finally {
        await document.dispose();
      }
    }

    PaperPainter.of(
      page.background,
      page: page.size,
      settings: settings,
    )?.paint(canvas, ui.Size(width.toDouble(), height.toDouble()));

    final strokes = [
      for (final element in page.elements.whereType<InkElement>())
        ...element.inkStrokes,
    ];
    if (strokes.isNotEmpty) {
      InkPainter(
        strokes: strokes,
        pageWidth: page.size.width,
        scale: width / page.size.width,
      ).paint(canvas, ui.Size(width.toDouble(), height.toDouble()));
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return bytes?.buffer.asUint8List();
  }
}
