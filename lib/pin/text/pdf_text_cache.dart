import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/text/page_text.dart';

/// Converts pdfium's text of [page] to a [PageText] in the points of a Pin
/// page of [size]. pdfium's boxes are unrotated with the origin at the bottom
/// left; pdfrx's `toRect` applies the page rotation.
PageText pageTextFromPdf(PdfPageText raw, PdfPage page, PageSize size) {
  final count = raw.fullText.length < raw.charRects.length
      ? raw.fullText.length
      : raw.charRects.length;
  final sx = size.width / page.width;
  final sy = size.height / page.height;
  return PageText(raw.fullText.substring(0, count), [
    for (var i = 0; i < count; i++)
      scalePdfRect(raw.charRects[i].toRect(page: page), sx, sy),
  ]);
}

Rect scalePdfRect(Rect r, double sx, double sy) =>
    Rect.fromLTRB(r.left * sx, r.top * sy, r.right * sx, r.bottom * sy);

typedef _Key = ({String asset, int page, double width, double height});

class _Entry<T> {
  new(this.future);
  final Future<T> future;
  T? value;
}

/// Loads something per PDF page on demand (text, links) and keeps the most
/// recent results within [budgetBytes]. A PDF asset never changes (it is
/// named by its hash), so a result never goes stale. A page that fails to
/// load counts as [failed] and is not retried (reopening the notebook does).
abstract class PdfPageCache<T extends Object> {
  new(
    this.openDocument, {
    required this.empty,
    T? failed,
    required this.budgetBytes,
  }) : failed = failed ?? empty;

  final Future<PdfDocument> Function(String asset) openDocument;

  /// For pages that do not exist.
  final T empty;

  /// For pages that could not be read.
  final T failed;
  final int budgetBytes;

  /// Reads the data of [page], in the points of a Pin page of [size].
  @protected
  Future<T> read(PdfPage page, PageSize size);

  /// Rough memory cost of [value].
  @protected
  int bytesOf(T value);

  final _entries = <_Key, _Entry<T>>{}; // insertion order = LRU order
  var _bytes = 0;
  var _disposed = false;

  static _Key _key(String asset, int page, PageSize size) =>
      (asset: asset, page: page, width: size.width, height: size.height);

  /// The data if already loaded, without waiting.
  T? peek(String asset, int page, PageSize size) {
    final key = _key(asset, page, size);
    final entry = _entries.remove(key);
    if (entry == null) return null;
    _entries[key] = entry; // most recently used
    return entry.value;
  }

  /// The data of [page] (zero-based) of [asset], for a Pin page of [size].
  Future<T> of(String asset, int page, PageSize size) {
    final key = _key(asset, page, size);
    final existing = _entries.remove(key);
    if (existing != null) {
      _entries[key] = existing;
      return existing.future;
    }
    final entry = _Entry<T>(_load(asset, page, size));
    _entries[key] = entry;
    entry.future.then((value) {
      if (_disposed || !identical(_entries[key], entry)) return;
      entry.value = value;
      _bytes += bytesOf(value);
      _evict();
    });
    return entry.future;
  }

  Future<T> _load(String asset, int page, PageSize size) async {
    try {
      final document = await openDocument(asset);
      if (page < 0 || page >= document.pages.length) return empty;
      return await read(document.pages[page], size);
    } on Object catch (e) {
      debugPrint('Pin: could not read $asset page $page: $e');
      return failed;
    }
  }

  void _evict() {
    for (final key in _entries.keys.toList()) {
      if (_bytes <= budgetBytes) break;
      final value = _entries[key]!.value;
      if (value == null) continue; // still loading
      _entries.remove(key);
      _bytes -= bytesOf(value);
    }
  }

  void dispose() {
    _disposed = true;
    _entries.clear();
    _bytes = 0;
  }

  @visibleForTesting
  int get bytes => _bytes;
}

/// The text of PDF pages, see [PageText].
class PdfTextCache extends PdfPageCache<PageText> {
  new(super.openDocument, {super.budgetBytes = 16 << 20})
    : super(empty: PageText.empty, failed: PageText.unreadable);

  @override
  Future<PageText> read(PdfPage page, PageSize size) async => pageTextFromPdf(
    await page.loadStructuredText(ensureLoaded: true),
    page,
    size,
  );

  @override
  int bytesOf(PageText value) => value.bytes;
}
