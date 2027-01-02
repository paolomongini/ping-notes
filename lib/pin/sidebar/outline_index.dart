import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_parser.dart';
import 'package:ping_notes/pin/elements/markdown/md_view.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/paper/text_grid.dart';
import 'package:ping_notes/pin/sidebar/pdf_outline.dart';

/// A line for the sidebar found in a page or a PDF: its level among the
/// others of its kind (only the order of levels counts) and its height on
/// the page, in points.
typedef OutlineEntry = ({String key, int level, String title, double y});

/// What the sidebar finds by itself: the Markdown headings (`#`) of every
/// page and the outlines inside the PDFs, kept up to date.
///
/// Pages not in memory are read once and not kept. After that only pages
/// that changed are looked at again, a moment after the last change: writing
/// and drawing do not wait for this.
class OutlineIndex extends ChangeNotifier {
  new({
    required this.notebook,
    required this._readPage,
    required this._readPdfOutline,
  }) {
    notebook.addListener(_onNotebookChanged);
    unawaited(_update());
  }

  final OpenNotebook notebook;

  /// Reads a page without loading it into the notebook.
  final Future<PageData> Function(String pageId) _readPage;

  /// Reads the outline inside a PDF asset.
  final Future<List<PdfOutlineEntry>> Function(String asset) _readPdfOutline;

  static const _delay = Duration(milliseconds: 300);

  /// Pages read between two updates of the list, on opening.
  static const _batch = 25;

  /// What is known of each page. `page` is the value it was made from; null
  /// = read from disk, not loaded.
  final _pages =
      <
        String,
        ({PageData? page, List<OutlineEntry> headings, PdfBackground? pdf})
      >{};

  /// The outline of each PDF, read once: an asset never changes.
  final _pdfs = <String, List<PdfOutlineEntry>>{};
  var _pdfEntries = <String, List<OutlineEntry>>{};

  Timer? _timer;
  var _updating = false;
  var _again = false;
  TextGrid? _grid;
  var _disposed = false;

  /// The Markdown headings of a page, from top to bottom.
  List<OutlineEntry> headingsOf(String pageId) =>
      _pages[pageId]?.headings ?? const [];

  /// The PDF outline entries that lead to a page, from top to bottom.
  List<OutlineEntry> pdfEntriesOf(String pageId) =>
      _pdfEntries[pageId] ?? const [];

  void _onNotebookChanged() {
    _timer?.cancel();
    _timer = Timer(_delay, () => unawaited(_update()));
  }

  Future<void> _update() async {
    if (_updating) {
      _again = true;
      return;
    }
    _updating = true;
    try {
      do {
        _again = false;
        await _updatePages();
        if (!_disposed) await _updatePdfs();
      } while (_again && !_disposed);
    } finally {
      _updating = false;
    }
  }

  Future<void> _updatePages() async {
    final grid = TextGrid.of(notebook.outline.settings);
    // Headings are elsewhere with another text size.
    if (grid != _grid) _pages.clear();
    _grid = grid;
    final ids = notebook.outline.pageIds.toList();
    final present = ids.toSet();
    _pages.removeWhere((id, _) => !present.contains(id));
    var changed = false;
    var read = 0;
    for (final id in ids) {
      final loaded = notebook.loadedPage(id);
      final known = _pages[id];
      if (known != null && (loaded == null || identical(loaded, known.page))) {
        continue;
      }
      var page = loaded;
      if (page == null) {
        try {
          page = await _readPage(id);
        } on Object {
          // Unreadable: nothing to list, and no point in trying forever.
        }
        if (_disposed) return;
        read++;
      }
      final headings = page == null
          ? const <OutlineEntry>[]
          : headingsOfPage(page, grid);
      _pages[id] = (
        page: loaded,
        headings: headings,
        pdf: switch (page?.background) {
          final PdfBackground pdf => pdf,
          _ => null,
        },
      );
      if (!listEquals(headings, known?.headings ?? const [])) changed = true;
      if (changed && read >= _batch) {
        notifyListeners();
        changed = false;
        read = 0;
      }
    }
    if (changed) notifyListeners();
  }

  Future<void> _updatePdfs() async {
    final ids = notebook.outline.pageIds.toList();
    // Where each PDF page is shown; the first place if more than one.
    final shown = <(String, int), String>{};
    for (final id in ids) {
      if (_pages[id]?.pdf case final pdf?) {
        shown.putIfAbsent((pdf.asset, pdf.page), () => id);
      }
    }
    final entries = <String, List<OutlineEntry>>{};
    for (final asset in {for (final (asset, _) in shown.keys) asset}) {
      var outline = _pdfs[asset];
      if (outline == null) {
        try {
          outline = await _readPdfOutline(asset);
        } on Object catch (e) {
          debugPrint('Pin: could not read the outline of $asset: $e');
          outline = const [];
        }
        if (_disposed) return;
        _pdfs[asset] = outline;
      }
      for (final (index, entry) in outline.indexed) {
        final pageId = shown[(asset, entry.page)];
        if (pageId == null) continue; // That page is not in the notebook.
        (entries[pageId] ??= []).add((
          key: '$asset/$index',
          level: entry.level,
          title: entry.title,
          y: entry.y * notebook.pageSize(pageId).height,
        ));
      }
    }
    for (final MapEntry(key: id, value: list) in entries.entries) {
      entries[id] = _byHeight(list);
    }
    final same =
        entries.length == _pdfEntries.length &&
        entries.entries.every((e) => listEquals(e.value, _pdfEntries[e.key]));
    if (same) return;
    _pdfEntries = entries;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    notebook.removeListener(_onNotebookChanged);
    super.dispose();
  }
}

/// Sorted by height; entries at the same height stay in the order given
/// (List.sort does not promise that).
List<OutlineEntry> _byHeight(List<OutlineEntry> entries) {
  final indexed = entries.indexed.toList()
    ..sort((a, b) {
      final byHeight = a.$2.y.compareTo(b.$2.y);
      return byHeight != 0 ? byHeight : a.$1.compareTo(b.$1);
    });
  return [for (final (_, entry) in indexed) entry];
}

/// The headings of [page], from top to bottom.
List<OutlineEntry> headingsOfPage(
  PageData page, [
  TextGrid grid = const TextGrid(),
]) {
  final result = <OutlineEntry>[];
  for (final element in page.elements) {
    if (element is! MarkdownElement || !element.source.contains('#')) continue;
    final document = markdownDocumentOf(element);
    if (!document.blocks.any((b) => b.kind == MdBlockKind.heading)) continue;
    final area = PageGrid.of(page.size, page.background, grid).text;
    final metrics = grid.metricsOf(element);
    final rect = element.layout == MarkdownLayout.free ? element.rect : null;
    final scale = grid.scaleOf(element);
    final width = (rect?.width ?? area.width) / scale;
    final tops = _headingTops(document, width, metrics);
    for (final (index, (block, top)) in tops.indexed) {
      final title = _plainText(document, block.lines.single.content);
      if (title.isEmpty) continue;
      result.add((
        key: '${page.id}/${element.id}/$index',
        level: block.level,
        title: title,
        y: (rect?.y ?? area.top) + top * scale,
      ));
    }
  }
  return _byHeight(result);
}

/// The text of a line without Markdown's own signs.
String _plainText(MdDocument document, MdRange range) => [
  for (final run in document.inline(range))
    if (!run.marker) document.text(run.range),
].join().trim();

/// Each heading and its height in the text, in points at the default size.
///
/// Measured without building the page, so it is close but not exact after
/// formulas, tables and colored blocks.
List<(MdBlock, double)> _headingTops(
  MdDocument document,
  double width,
  MdMetrics metrics,
) {
  final items = <(MdRange, MdBlock?)>[
    for (final block in document.blocks) (block.range, block),
    for (final line in document.blankLines) (line, null),
  ]..sort((a, b) => a.$1.start.compareTo(b.$1.start));
  final painter = TextPainter(textDirection: TextDirection.ltr);
  double measure(String text, TextStyle style) {
    painter
      ..text = TextSpan(text: text, style: style)
      ..layout(maxWidth: width > 0 ? width : 1);
    return metrics.snap(painter.height);
  }

  final result = <(MdBlock, double)>[];
  var y = 0.0;
  for (final (range, block) in items) {
    if (block == null) {
      y += metrics.line;
    } else if (block.kind == MdBlockKind.heading) {
      if (y > 0) y += metrics.spaceBefore(block);
      result.add((block, y));
      y += measure(
        _plainText(document, block.lines.single.content),
        metrics.heading(block.level),
      );
    } else {
      y += measure(document.text(range), metrics.base);
    }
  }
  painter.dispose();
  return result;
}
