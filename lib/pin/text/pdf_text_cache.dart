import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/text/page_text.dart';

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
      _scale(raw.charRects[i].toRect(page: page), sx, sy),
  ]);
}

Rect _scale(Rect r, double sx, double sy) =>
    Rect.fromLTRB(r.left * sx, r.top * sy, r.right * sx, r.bottom * sy);

typedef _Key = ({String asset, int page, double width, double height});

class _Entry {
  new(this.future);
  final Future<PageText> future;
  PageText? value;
}

/// Loads the text of PDF pages on demand and keeps the most recent ones
/// within [budgetBytes]. A PDF asset never changes (it is named by its hash),
/// so a loaded text never goes stale. A page whose text fails to load counts
/// as empty and is not retried.
class PdfTextCache {
  new(this.openDocument, {this.budgetBytes = 16 << 20});

  final Future<PdfDocument> Function(String asset) openDocument;
  final int budgetBytes;

  final _entries = <_Key, _Entry>{};
  var _bytes = 0;
  var _disposed = false;

  static _Key _key(String asset, int page, PageSize size) =>
      (asset: asset, page: page, width: size.width, height: size.height);

  /// The text if already loaded, without waiting.
  PageText? peek(String asset, int page, PageSize size) {
    final key = _key(asset, page, size);
    final entry = _entries.remove(key);
    if (entry == null) return null;
    _entries[key] = entry; // most recently used
    return entry.value;
  }

  /// The text of [page] (zero-based) of [asset], for a Pin page of [size].
  Future<PageText> textOf(String asset, int page, PageSize size) {
    final key = _key(asset, page, size);
    final existing = _entries.remove(key);
    if (existing != null) {
      _entries[key] = existing;
      return existing.future;
    }
    final entry = _Entry(_load(asset, page, size));
    _entries[key] = entry;
    entry.future.then((text) {
      if (_disposed || !identical(_entries[key], entry)) return;
      entry.value = text;
      _bytes += text.bytes;
      _evict();
    });
    return entry.future;
  }

  Future<PageText> _load(String asset, int page, PageSize size) async {
    try {
      final document = await openDocument(asset);
      if (page < 0 || page >= document.pages.length) return PageText.empty;
      final pdfPage = document.pages[page];
      final raw = await pdfPage.loadStructuredText(ensureLoaded: true);
      return pageTextFromPdf(raw, pdfPage, size);
    } on Object catch (e) {
      debugPrint('Pin: no text for $asset page $page: $e');
      return PageText.empty;
    }
  }

  void _evict() {
    final keys = _entries.keys.toList();
    for (final key in keys) {
      if (_bytes <= budgetBytes) break;
      final entry = _entries[key]!;
      final value = entry.value;
      if (value == null) continue; // still loading
      _entries.remove(key);
      _bytes -= value.bytes;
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
