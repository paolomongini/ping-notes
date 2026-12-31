import 'package:pdfrx/pdfrx.dart';

/// An entry of a PDF's own outline: [page] is zero-based, [y] is the height
/// from the top as a fraction of the page.
typedef PdfOutlineEntry = ({String title, int level, int page, double y});

/// The outline of [document] as a flat list, parents before children.
///
/// An entry without a destination (a plain group title) goes where the first
/// one inside it goes; if there is none it is left out, and what is inside it
/// keeps its level.
Future<List<PdfOutlineEntry>> readPdfOutline(PdfDocument document) async {
  final pages = document.pages;
  ({int page, double y})? place(PdfOutlineNode node, int depth) {
    final dest = node.dest;
    if (dest != null &&
        dest.pageNumber >= 1 &&
        dest.pageNumber <= pages.length) {
      return (
        page: dest.pageNumber - 1,
        y: _heightOf(dest, pages[dest.pageNumber - 1]),
      );
    }
    if (depth > _maxDepth) return null;
    for (final child in node.children) {
      final found = place(child, depth + 1);
      if (found != null) return found;
    }
    return null;
  }

  final result = <PdfOutlineEntry>[];
  void visit(List<PdfOutlineNode> nodes, int level) {
    if (level > _maxDepth) return;
    for (final node in nodes) {
      final title = node.title.replaceAll(_spaces, ' ').trim();
      final at = place(node, level);
      if (title.isNotEmpty && at != null) {
        result.add((title: title, level: level, page: at.page, y: at.y));
      }
      visit(node.children, level + 1);
    }
  }

  visit(await document.loadOutline(), 0);
  return result;
}

final _spaces = RegExp(r'\s+');

/// A damaged file must not make this recurse without end.
const _maxDepth = 32;

double _heightOf(PdfDest dest, PdfPage page) {
  final params = dest.params ?? const <double?>[];
  final top = switch (dest.command) {
    PdfDestCommand.xyz when params.length > 1 => params[1],
    PdfDestCommand.fitH ||
    PdfDestCommand.fitBH when params.isNotEmpty => params[0],
    PdfDestCommand.fitR when params.length > 3 => params[3],
    _ => null,
  };
  // PDF heights go up from the bottom of the unrotated page: on a rotated
  // one they are not heights any more, so the top of the page is used.
  // pdfium gives 0 for a height the file leaves out ("keep the current one").
  if (top == null || !top.isFinite || top <= 0 || page.height <= 0) return 0;
  if (page.rotation != PdfPageRotation.none) return 0;
  return ((page.height - top) / page.height).clamp(0.0, 1.0);
}
