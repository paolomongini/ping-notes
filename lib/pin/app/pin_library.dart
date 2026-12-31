import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/elements/ink_element.dart';
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/elements/standard_elements.dart';
import 'package:saber/pin/elements/stroke/stroke_render.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/paper/paper.dart';
import 'package:saber/pin/storage/atomic_file.dart';
import 'package:saber/pin/storage/notebook_directory.dart';

/// How Pin notebooks appear in Saber's home screens (Recent, Browse).
///
/// Saber identifies notes by paths relative to its documents folder; a Pin
/// notebook is identified by its folder path, ending in `.pin`.
abstract final class PinLibrary {
  /// Name of the preview image inside a notebook folder. It is derived data
  /// (not in the manifest) and is rebuilt whenever it is missing.
  static const thumbnailName = 'thumbnail.png';

  /// Width of the preview in pixels.
  static const thumbnailWidth = 360;

  static bool isNotebookPath(String path) =>
      path.endsWith(NotebookDirectory.extension);

  /// The title shown on a card: the folder name without `.pin`.
  static String displayName(String path) => p.basenameWithoutExtension(path);

  /// Path (relative to the documents folder) of a notebook's preview.
  static String thumbnailPath(String notebookPath) =>
      '$notebookPath/$thumbnailName';

  /// Relative path of an absolute notebook folder.
  static String relativePath(Directory root) =>
      saberPath(root.path, from: FileManager.documentsDirectory);

  /// [path] relative to [from], in Saber's form: a leading `/` and `/`
  /// separators on every platform (Windows paths use `\`).
  static String saberPath(String path, {required String from}) =>
      '/${p.split(p.relative(path, from: from)).join('/')}';

  /// Puts a notebook at the top of Saber's "Recent" list.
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
  /// Saber's cards to reload it. Failures are logged, never thrown: a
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
      // Saber's cards listen here to reload their preview.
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
      pageWidth: page.size.width,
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
