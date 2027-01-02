import 'dart:ui';

import 'package:pdfrx/pdfrx.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/text/pdf_text_cache.dart';

/// Where a link goes: a web address, or a page (zero-based) of the same PDF.
typedef PdfLinkTarget = ({Uri? url, int? pdfPage});

/// A link on a page: its areas, in page points.
final class PageLink {
  const new(this.rects, this.target);
  final List<Rect> rects;
  final PdfLinkTarget target;
}

/// The links of one page.
final class PageLinks {
  const new(this.links);
  static const empty = PageLinks([]);

  final List<PageLink> links;

  /// The link under [point], with a little slack for fingers and pens.
  PageLink? at(Offset point, {double slack = 2}) {
    for (final link in links) {
      for (final rect in link.rects) {
        if (rect.inflate(slack).contains(point)) return link;
      }
    }
    return null;
  }
}

/// The links of PDF pages: link annotations, plus web addresses written in
/// the text (pdfium detects them).
class PdfLinkCache extends PdfPageCache<PageLinks> {
  new(super.openDocument, {super.budgetBytes = 2 << 20})
    : super(empty: PageLinks.empty);

  @override
  Future<PageLinks> read(PdfPage page, PageSize size) async {
    final sx = size.width / page.width;
    final sy = size.height / page.height;
    final links = <PageLink>[];
    for (final link in await page.loadLinks()) {
      final pageNumber = link.dest?.pageNumber;
      final target = (
        url: link.url,
        pdfPage: pageNumber == null ? null : pageNumber - 1,
      );
      if (target.url == null && target.pdfPage == null) continue;
      links.add(
        PageLink([
          for (final r in link.rects)
            scalePdfRect(r.toRect(page: page), sx, sy),
        ], target),
      );
    }
    return PageLinks(links);
  }

  @override
  int bytesOf(PageLinks value) => 64 + value.links.length * 160;
}
