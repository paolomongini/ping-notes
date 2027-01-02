import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_cache.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_grid.dart';

/// Draws one PDF page sharply at any zoom.
///
/// Underneath is the page rendered once at low resolution, so the page is
/// never blank. On top go tiles at the resolution the current zoom needs,
/// only for the part on screen; while those render, tiles of nearby levels
/// already in the cache fill in.
class PdfPageLayer extends StatefulWidget {
  const new({
    super.key,
    required this.asset,
    required this.page,
    required this.pageSize,
    required this.scale,
    required this.visible,
    required this.cache,
  });

  /// PDF asset name.
  final String asset;

  /// Zero-based page in the PDF.
  final int page;

  final PageSize pageSize;

  /// Screen (logical) pixels per point.
  final double scale;

  /// The part of the page on screen, in page points.
  final Rect visible;

  final TileCache cache;

  @override
  State<PdfPageLayer> createState() => _PdfPageLayerState();
}

class _PdfPageLayerState extends State<PdfPageLayer> {
  @override
  void dispose() {
    widget.cache.release(this);
    super.dispose();
  }

  @override
  void didUpdateWidget(PdfPageLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cache != widget.cache) oldWidget.cache.release(this);
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final target = TileLevel.forPixelsPerPoint(widget.scale * dpr);
    final base = TileLevel.baseFor(widget.pageSize);
    widget.cache.want(this, [
      _request(base, 0, 0),
      for (final (tx, ty) in TileGrid(
        widget.pageSize,
        target,
      ).covering(widget.visible))
        _request(target, tx, ty),
    ]);
    return CustomPaint(
      painter: _PdfTilesPainter(
        asset: widget.asset,
        page: widget.page,
        pageSize: widget.pageSize,
        visible: widget.visible,
        base: base,
        target: target,
        cache: widget.cache,
      ),
      size: Size.infinite,
    );
  }

  (TileKey, Rect, Size) _request(int level, int tx, int ty) {
    final grid = TileGrid(widget.pageSize, level);
    return (
      (asset: widget.asset, page: widget.page, level: level, tx: tx, ty: ty),
      grid.pixelRect(tx, ty),
      Size(grid.fullWidth.ceilToDouble(), grid.fullHeight.ceilToDouble()),
    );
  }
}

class _PdfTilesPainter extends CustomPainter {
  new({
    required this.asset,
    required this.page,
    required this.pageSize,
    required this.visible,
    required this.base,
    required this.target,
    required this.cache,
  }) : super(repaint: cache);

  final String asset;
  final int page;
  final PageSize pageSize;
  final Rect visible;
  final int base;
  final int target;
  final TileCache cache;

  @override
  void paint(Canvas canvas, Size size) {
    final toScreen = size.width / pageSize.width;
    final paint = Paint()..filterQuality = FilterQuality.medium;
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    // Coarse to fine: each layer covers what the previous one blurred.
    final levels = {
      base,
      for (final level in [target - 2, target - 1, target + 1, target])
        if (level > base) level,
    };
    for (final level in levels) {
      final grid = TileGrid(pageSize, level);
      final tiles = level == base ? [(0, 0)] : grid.covering(visible);
      for (final (tx, ty) in tiles) {
        final image = cache.get((
          asset: asset,
          page: page,
          level: level,
          tx: tx,
          ty: ty,
        ));
        if (image == null) continue;
        final dst = grid.pointRect(tx, ty);
        canvas.drawImageRect(
          image,
          Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
          Rect.fromLTRB(
            dst.left * toScreen,
            dst.top * toScreen,
            dst.right * toScreen,
            dst.bottom * toScreen,
          ),
          paint,
        );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PdfTilesPainter old) =>
      old.visible != visible ||
      old.target != target ||
      old.asset != asset ||
      old.page != page ||
      old.pageSize != pageSize;
}
