import 'dart:async';
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_cache.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_grid.dart';

/// Opens each PDF asset once and rasterizes tiles of its pages with pdfium.
class PdfRasterizer {
  new(this.assetPath);

  /// Maps an asset name (`<sha256>.pdf`) to its file on disk.
  final String Function(String asset) assetPath;

  final _documents = <String, Future<PdfDocument>>{};

  Future<PdfDocument> open(String asset) =>
      _documents[asset] ??= PdfDocument.openFile(assetPath(asset));

  /// A [TileRasterizer] for [TileCache].
  Future<ui.Image?> rasterize(
    TileKey key,
    ui.Rect pixelRect,
    ui.Size fullSize,
    TileJob job,
  ) async {
    if (job.cancelled) return null;
    final document = await open(key.asset);
    if (job.cancelled || key.page >= document.pages.length) return null;

    final page = document.pages[key.page];
    final token = page.createCancellationToken();
    job.onCancel = token.cancel;
    final rendered = await page.render(
      x: pixelRect.left.round(),
      y: pixelRect.top.round(),
      width: pixelRect.width.round(),
      height: pixelRect.height.round(),
      fullWidth: fullSize.width,
      fullHeight: fullSize.height,
      backgroundColor: 0xffffffff,
      cancellationToken: token,
    );
    if (rendered == null) return null;
    try {
      return job.cancelled ? null : await rendered.createImage();
    } finally {
      rendered.dispose();
    }
  }

  Future<void> dispose() async {
    final documents = _documents.values.toList();
    _documents.clear();
    for (final document in documents) {
      try {
        await (await document).dispose();
      } on Object {
        // A document that failed to open has nothing to release.
      }
    }
  }
}
