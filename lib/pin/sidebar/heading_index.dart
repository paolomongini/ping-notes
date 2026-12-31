import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/markdown/md_parser.dart';
import 'package:saber/pin/elements/markdown/md_view.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/page_data.dart';

/// A Markdown heading (`#`) and where it is on its page.
typedef PageHeading = ({String key, int level, String title, double y});

/// The Markdown headings of every page of a notebook, kept up to date.
///
/// Pages not in memory are read once and not kept. After that only pages
/// that changed are looked at again, a moment after the last change: writing
/// and drawing do not wait for this.
class HeadingIndex extends ChangeNotifier {
  new({required this.notebook, required this._readPage}) {
    notebook.addListener(_onNotebookChanged);
    unawaited(_update());
  }

  final OpenNotebook notebook;

  /// Reads a page without loading it into the notebook.
  final Future<PageData> Function(String pageId) _readPage;

  static const _delay = Duration(milliseconds: 300);

  /// Pages read between two updates of the list, on opening.
  static const _batch = 25;

  /// The page each entry was made from; null = read from disk, not loaded.
  final _entries = <String, ({PageData? page, List<PageHeading> headings})>{};

  Timer? _timer;
  var _updating = false;
  var _again = false;
  var _disposed = false;

  List<PageHeading> of(String pageId) => _entries[pageId]?.headings ?? const [];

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
        await _updateOnce();
      } while (_again && !_disposed);
    } finally {
      _updating = false;
    }
  }

  Future<void> _updateOnce() async {
    final ids = notebook.outline.pageIds.toList();
    final present = ids.toSet();
    _entries.removeWhere((id, _) => !present.contains(id));
    var changed = false;
    var read = 0;
    for (final id in ids) {
      final loaded = notebook.loadedPage(id);
      final known = _entries[id];
      if (known != null && (loaded == null || identical(loaded, known.page))) {
        continue;
      }
      var headings = const <PageHeading>[];
      if (loaded != null) {
        headings = headingsOf(loaded);
      } else {
        try {
          headings = headingsOf(await _readPage(id));
        } on Object {
          // Unreadable: no headings, and no point in trying forever.
        }
        if (_disposed) return;
        read++;
      }
      _entries[id] = (page: loaded, headings: headings);
      if (!listEquals(headings, known?.headings ?? const [])) changed = true;
      if (changed && read >= _batch) {
        notifyListeners();
        changed = false;
        read = 0;
      }
    }
    if (changed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    notebook.removeListener(_onNotebookChanged);
    super.dispose();
  }
}

/// The headings of [page], from top to bottom.
List<PageHeading> headingsOf(PageData page) {
  final result = <PageHeading>[];
  for (final element in page.elements) {
    if (element is! MarkdownElement || !element.source.contains('#')) continue;
    final document = markdownDocumentOf(element);
    if (!document.blocks.any((b) => b.kind == MdBlockKind.heading)) continue;
    const margin = MdTypography.pageMargin;
    final rect = element.layout == MarkdownLayout.free ? element.rect : null;
    final scale = element.effectiveFontSize / MarkdownElement.defaultFontSize;
    final width = (rect?.width ?? page.size.width - 2 * margin) / scale;
    final tops = _headingTops(document, width);
    for (final (index, (block, top)) in tops.indexed) {
      final title = _plainText(document, block.lines.single.content);
      if (title.isEmpty) continue;
      result.add((
        key: '${page.id}/${element.id}/$index',
        level: block.level,
        title: title,
        y: (rect?.y ?? margin) + top * scale,
      ));
    }
  }
  return result..sort((a, b) => a.y.compareTo(b.y));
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
List<(MdBlock, double)> _headingTops(MdDocument document, double width) {
  final items = <(MdRange, MdBlock?)>[
    for (final block in document.blocks) (block.range, block),
    for (final line in document.blankLines) (line, null),
  ]..sort((a, b) => a.$1.start.compareTo(b.$1.start));
  final painter = TextPainter(textDirection: TextDirection.ltr);
  double measure(String text, TextStyle style) {
    painter
      ..text = TextSpan(text: text, style: style)
      ..layout(maxWidth: width > 0 ? width : 1);
    return painter.height;
  }

  final result = <(MdBlock, double)>[];
  var y = 0.0;
  for (final (range, block) in items) {
    if (block == null) {
      y += MarkdownView.lineHeight;
    } else if (block.kind == MdBlockKind.heading) {
      if (y > 0) y += MarkdownView.spaceBefore(block);
      result.add((block, y));
      y += measure(
        _plainText(document, block.lines.single.content),
        MdTypography.headingStyle(block.level),
      );
    } else {
      y += measure(document.text(range), MdTypography.base);
    }
  }
  painter.dispose();
  return result;
}
