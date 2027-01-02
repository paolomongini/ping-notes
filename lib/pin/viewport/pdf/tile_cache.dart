import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_grid.dart';

/// Rasterizes one tile: the [pixelRect] part of the page rendered at
/// [fullSize] pixels. Returns null if cancelled or impossible.
typedef TileRasterizer = Future<ui.Image?> Function(
  TileKey key,
  ui.Rect pixelRect,
  ui.Size fullSize,
  TileJob job,
);

/// A tile render in progress. [cancel] is called when nobody needs it any
/// more; a rasterizer can hook [onCancel] to stop work early.
class TileJob {
  var _cancelled = false;
  bool get cancelled => _cancelled;

  void Function()? onCancel;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    onCancel?.call();
  }
}

/// Rendered tiles, least recently used dropped first beyond [budgetBytes];
/// plus a queue that renders the tiles views ask for, a few at a time, and
/// drops requests no view needs any more.
///
/// Notifies listeners when a tile arrives, so views repaint.
class TileCache extends ChangeNotifier {
  new({
    required this.rasterize,
    this.budgetBytes = 256 << 20,
    this.concurrency = 2,
  });

  final TileRasterizer rasterize;
  final int budgetBytes;
  final int concurrency;

  final _images = <TileKey, ui.Image>{};
  var _bytes = 0;

  /// Tiles each view (owner) currently wants, in priority order.
  final _wanted = <Object, List<(TileKey, ui.Rect, ui.Size)>>{};
  final _running = <TileKey, TileJob>{};

  /// Tiles whose render threw: never retried, or a broken PDF page would
  /// be rendered again and again forever.
  final _failed = <TileKey>{};
  var _disposed = false;

  int get bytes => _bytes;
  int get length => _images.length;
  Iterable<TileKey> get keys => _images.keys;
  Iterable<TileKey> get rendering => _running.keys;

  /// The tile if rendered; marks it recently used.
  ui.Image? get(TileKey key) {
    final image = _images.remove(key);
    if (image != null) _images[key] = image;
    return image;
  }

  bool contains(TileKey key) => _images.containsKey(key);

  /// Replaces what [owner] wants rendered. Tiles already cached are
  /// skipped; running renders nobody wants any more are cancelled.
  void want(
    Object owner,
    List<(TileKey key, ui.Rect pixelRect, ui.Size fullSize)> tiles,
  ) {
    if (_disposed) return;
    if (tiles.isEmpty) {
      _wanted.remove(owner);
    } else {
      _wanted[owner] = tiles;
    }
    _cancelUnwanted();
    _pump();
  }

  /// [owner] no longer wants anything (e.g. its page scrolled away).
  void release(Object owner) => want(owner, const []);

  void _cancelUnwanted() {
    final wanted = {
      for (final list in _wanted.values)
        for (final (key, _, _) in list) key,
    };
    for (final MapEntry(:key, :value) in _running.entries) {
      if (!wanted.contains(key)) value.cancel();
    }
  }

  void _pump() {
    if (_disposed) return;
    for (final list in _wanted.values.toList()) {
      for (final (key, pixelRect, fullSize) in list) {
        if (_running.length >= concurrency) return;
        if (_images.containsKey(key) ||
            _running.containsKey(key) ||
            _failed.contains(key)) {
          continue;
        }
        _start(key, pixelRect, fullSize);
      }
    }
  }

  void _start(TileKey key, ui.Rect pixelRect, ui.Size fullSize) {
    final job = TileJob();
    _running[key] = job;
    unawaited(
      rasterize(key, pixelRect, fullSize, job)
          .then((image) {
            if (image == null) {
              // Nothing to render (e.g. the page is beyond the end of the
              // PDF): do not try again, or this would loop forever.
              if (!job.cancelled) _failed.add(key);
              return;
            }
            if (_disposed || job.cancelled) {
              image.dispose();
              return;
            }
            _put(key, image);
            notifyListeners();
          })
          .catchError((Object e, StackTrace st) {
            _failed.add(key);
            debugPrint('Tile $key failed, not retrying: $e');
          })
          .whenComplete(() {
            _running.remove(key);
            _pump();
          }),
    );
  }

  void _put(TileKey key, ui.Image image) {
    _images.remove(key)?.dispose();
    _images[key] = image;
    _bytes += image.width * image.height * 4;
    while (_bytes > budgetBytes && _images.length > 1) {
      final oldest = _images.keys.first;
      final evicted = _images.remove(oldest)!;
      _bytes -= evicted.width * evicted.height * 4;
      evicted.dispose();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final job in _running.values) {
      job.cancel();
    }
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _bytes = 0;
    super.dispose();
  }
}
