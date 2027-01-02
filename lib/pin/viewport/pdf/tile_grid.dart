import 'dart:math';
import 'dart:ui';

import 'package:ping_notes/pin/model/geometry.dart';

/// Rasterized PDF pages are cut into square tiles of this many pixels.
const tileSizePx = 512;

/// Resolution levels in steps of √2: level `l` has `2^(l/2)` pixels per
/// point. Zooming reuses the tiles of the nearest level until the right one
/// is rendered.
abstract final class TileLevel {
  static const min = -12;
  static const max = 14;

  static double pixelsPerPoint(int level) => pow(2, level / 2).toDouble();

  /// The smallest level at least as sharp as [pixelsPerPoint].
  static int forPixelsPerPoint(double pixelsPerPoint) {
    if (pixelsPerPoint <= 0) return min;
    final level = (2 * log(pixelsPerPoint) / ln2 - 1e-9).ceil();
    return level.clamp(min, max);
  }

  /// A level at which the whole page fits in one tile: the always-ready
  /// low-resolution base drawn under everything else.
  static int baseFor(PageSize size) {
    final longest = size.width > size.height ? size.width : size.height;
    return (2 * log(tileSizePx / longest) / ln2).floor().clamp(min, max);
  }
}

/// Identifies one rendered tile.
typedef TileKey = ({String asset, int page, int level, int tx, int ty});

/// The tiles of one PDF page at one level.
final class TileGrid {
  new(this.pageSize, this.level)
    : pixelsPerPoint = TileLevel.pixelsPerPoint(level) {
    fullWidth = pageSize.width * pixelsPerPoint;
    fullHeight = pageSize.height * pixelsPerPoint;
    columns = max(1, (fullWidth / tileSizePx).ceil());
    rows = max(1, (fullHeight / tileSizePx).ceil());
  }

  final PageSize pageSize;
  final int level;
  final double pixelsPerPoint;

  /// The page's size in pixels at this level.
  late final double fullWidth;
  late final double fullHeight;
  late final int columns;
  late final int rows;

  /// Pixel rectangle of tile ([tx], [ty]) within the full page raster.
  /// Edge tiles are smaller than [tileSizePx].
  Rect pixelRect(int tx, int ty) {
    final left = tx * tileSizePx.toDouble();
    final top = ty * tileSizePx.toDouble();
    return Rect.fromLTRB(
      left,
      top,
      min(left + tileSizePx, fullWidth.ceilToDouble()),
      min(top + tileSizePx, fullHeight.ceilToDouble()),
    );
  }

  /// The same tile in page points.
  Rect pointRect(int tx, int ty) {
    final r = pixelRect(tx, ty);
    return Rect.fromLTRB(
      r.left / pixelsPerPoint,
      r.top / pixelsPerPoint,
      r.right / pixelsPerPoint,
      r.bottom / pixelsPerPoint,
    );
  }

  /// Tiles that intersect [visible] (page points).
  Iterable<(int tx, int ty)> covering(Rect visible) sync* {
    // Only the part of [visible] on the page can need tiles.
    final area = visible.intersect(
      Rect.fromLTWH(0, 0, pageSize.width, pageSize.height),
    );
    if (area.width <= 0 || area.height <= 0) return;
    visible = area;
    final x0 = max(0, (visible.left * pixelsPerPoint / tileSizePx).floor());
    final y0 = max(0, (visible.top * pixelsPerPoint / tileSizePx).floor());
    final x1 = min(
      columns - 1,
      ((visible.right * pixelsPerPoint) / tileSizePx).ceil() - 1,
    );
    final y1 = min(
      rows - 1,
      ((visible.bottom * pixelsPerPoint) / tileSizePx).ceil() - 1,
    );
    for (var ty = y0; ty <= y1; ty++) {
      for (var tx = x0; tx <= x1; tx++) {
        yield (tx, ty);
      }
    }
  }
}
