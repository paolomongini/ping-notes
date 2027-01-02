import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/text/folded_text.dart';
import 'package:ping_notes/pin/text/page_text.dart';
import 'package:ping_notes/pin/text/pdf_links.dart';
import 'package:ping_notes/pin/text/pdf_text_cache.dart';

/// Lays out [lines] as 10×12 pt characters, 20 pt apart, like pdfrx does
/// (a zero-width box for each `\n`).
PageText layout(List<String> lines) {
  final text = StringBuffer();
  final rects = <Rect>[];
  for (final (row, line) in lines.indexed) {
    final top = 100.0 + row * 20;
    for (var i = 0; i < line.length; i++) {
      text.write(line[i]);
      rects.add(Rect.fromLTWH(50.0 + i * 10, top, 10, 12));
    }
    if (row < lines.length - 1) {
      text.write('\n');
      final right = 50.0 + line.length * 10;
      rects.add(Rect.fromLTRB(right, top, right, top + 12));
    }
  }
  return PageText(text.toString(), rects);
}

void main() {
  group('PageText', () {
    final page = layout(['Hello Pin world', 'second line']);

    test('splits lines at line breaks', () {
      expect(page.lines, hasLength(2));
      expect(
        page.text.substring(page.lines[0].start, page.lines[0].end),
        'Hello Pin world\n',
      );
      expect(page.lines[1].bounds, const Rect.fromLTRB(50, 120, 160, 132));
    });

    test('splits lines when characters stop being side by side', () {
      // Two columns with no `\n` between them.
      final text = PageText('ab', const [
        Rect.fromLTWH(0, 0, 10, 12),
        Rect.fromLTWH(300, 200, 10, 12),
      ]);
      expect(text.lines, hasLength(2));
    });

    test('caret snaps to the nearest character edge', () {
      expect(page.caretAt(const Offset(51, 105)), 0);
      expect(page.caretAt(const Offset(58, 105)), 1);
      // Right of the line: its end, before the `\n`.
      expect(page.caretAt(const Offset(400, 105)), 15);
      // Between the lines, nearer the second.
      expect(page.caretAt(const Offset(52, 119)), 16);
      // Far above the text: first line.
      expect(page.caretAt(const Offset(75, -50)), 3);
      expect(PageText.empty.caretAt(Offset.zero), 0);
    });

    test('word and line ranges', () {
      expect(page.wordAt(8), (6, 9)); // Pin
      expect(page.wordAt(5), (0, 5)); // end of Hello
      expect(page.lineRangeAt(3), (0, 15));
      expect(page.lineRangeAt(20), (16, 27));
    });

    test('one box per line, as tall as the line', () {
      final rects = page.rectsFor(6, 22);
      expect(rects, [
        const Rect.fromLTRB(110, 100, 200, 112),
        const Rect.fromLTRB(50, 120, 110, 132),
      ]);
      expect(page.rectsFor(3, 3), isEmpty);
    });
  });

  group('FoldedText', () {
    test('ignores case and accents and maps back', () {
      const source = 'La Città è Bella';
      final folded = FoldedText(source);
      expect(folded.text, 'la citta e bella');
      final at = folded.text.indexOf('citta');
      final (start, end) = folded.toSource(at, at + 5);
      expect(source.substring(start, end), 'Città');
    });

    test('keeps case and accents when asked', () {
      expect(
        FoldedText('Città', foldCase: false, foldAccents: false).text,
        'Città',
      );
    });

    test('splits ligatures', () {
      const source = 'deﬁnizione';
      final folded = FoldedText(source);
      expect(folded.text, 'definizione');
      final at = folded.text.indexOf('fi');
      expect(folded.toSource(at, at + 2), (2, 3));
      expect(folded.toSource(at + 1, at + 3), (2, 4));
    });

    test('joins words hyphenated at the end of a line', () {
      const source = 'un esem-\npio vero';
      final folded = FoldedText(source);
      expect(folded.text, 'un esempio vero');
      final at = folded.text.indexOf('esempio');
      final (start, end) = folded.toSource(at, at + 7);
      expect(source.substring(start, end), 'esem-\npio');
    });

    test('keeps real dashes', () {
      expect(FoldedText('Rossi-\nBianchi').text, 'rossi- bianchi');
      expect(FoldedText('2-\n3').text, '2- 3');
      expect(FoldedText('auto-mobile').text, 'auto-mobile');
    });

    test('collapses spaces and line breaks, drops soft hyphens', () {
      expect(FoldedText('a  \n\t b­c').text, 'a bc');
      expect(FoldedText('esem\x02pio').text, 'esempio');
      expect(FoldedText('esem-\n   pio').text, 'esempio');
    });

    test('handles surrogate pairs and empty input', () {
      const source = 'x😀y';
      final folded = FoldedText(source);
      expect(folded.toSource(1, 3), (1, 3));
      expect(FoldedText('').text, '');
      expect(FoldedText('').toSource(0, 0), (0, 0));
    });
  });

  group('PDF text', () {
    final pdfium = File(
      p.absolute('build/linux/x64/debug/bundle/lib/libpdfium.so'),
    );
    final skip = pdfium.existsSync()
        ? null
        : 'needs pdfium from a Linux build (./dev.sh build or run)';

    late PdfDocument document;
    setUpAll(() async {
      if (skip != null) return;
      Pdfrx.pdfiumModulePath = pdfium.path;
      await pdfrxInitialize();
      document = await PdfDocument.openFile('test/pin/fixtures/text.pdf');
    });
    tearDownAll(() async {
      if (skip == null) await document.dispose();
    });

    Future<PageText> load(int index, PageSize size) async {
      final page = document.pages[index];
      return pageTextFromPdf(
        await page.loadStructuredText(ensureLoaded: true),
        page,
        size,
      );
    }

    test('boxes are in page points, origin top left', () async {
      final text = await load(0, PageSize.a4Portrait);
      expect(text.text, startsWith('Hello Pin world\n'));
      final h = text.rects[0];
      // "Hello" baseline at y = 770 from the bottom: ~72 from the top.
      expect(h.left, closeTo(72, 1));
      expect(h.bottom, closeTo(841.89 - 770, 4));
      expect(h.height, inInclusiveRange(6, 16));
      // Characters advance to the right.
      expect(text.rects[1].left, greaterThan(h.left));
      // Searchable across the hyphenated line break.
      expect(FoldedText(text.text).text, contains('esempio finale'));
      final word = text.text.indexOf('esem');
      final pio = text.text.indexOf('pio', word) + 3;
      expect(text.copyText(word, pio), 'esem-\npio');
      // pdfium joined the word without `\n`: still two lines.
      final (start, end) = text.lineRangeAt(word);
      expect(text.text.substring(start, end), startsWith('esem'));
      expect(text.text.substring(start, end), isNot(contains('pio')));
    }, skip: skip);

    test('boxes scale with the Pin page size', () async {
      final text = await load(0, const PageSize(595.2756 * 2, 841.8898 * 2));
      expect(text.rects[0].left, closeTo(144, 2));
    }, skip: skip);

    test('rotated pages: boxes follow the rotation', () async {
      final page = document.pages[1];
      expect(page.width, greaterThan(page.height));
      final text = await load(1, PageSize(page.width, page.height));
      expect(text.text.trim(), 'Rotated');
      final r = text.rects[0];
      // Rotated 90° clockwise: the left edge becomes the top, the bottom
      // (y up) becomes the left. "R" at x=72, y=770 lands near (~770, 72).
      expect(r.top, closeTo(72, 2));
      expect(r.left, inInclusiveRange(755, 785));
      // The text now runs downwards.
      expect(text.rects[1].top, greaterThan(r.top));
      for (final rect in text.rects) {
        expect(rect.right, lessThanOrEqualTo(page.width + 1));
        expect(rect.bottom, lessThanOrEqualTo(page.height + 1));
      }
    }, skip: skip);

    test('cache: loads once, empty for missing pages and errors', () async {
      var opened = 0;
      final cache = PdfTextCache((asset) async {
        opened++;
        if (asset == 'broken.pdf') throw const FileSystemException('x');
        return document;
      });
      final a = cache.of('t.pdf', 0, PageSize.a4Portrait);
      final b = cache.of('t.pdf', 0, PageSize.a4Portrait);
      expect(identical(a, b), isTrue);
      expect((await a).text, startsWith('Hello'));
      expect(cache.peek('t.pdf', 0, PageSize.a4Portrait), isNotNull);
      expect(opened, 1);

      expect(
        (await cache.of('t.pdf', 99, PageSize.a4Portrait)).isEmpty,
        isTrue,
      );
      final broken = cache.of('broken.pdf', 0, PageSize.a4Portrait);
      expect((await broken).isEmpty, isTrue);
      // Failures are remembered, not retried.
      expect(
        identical(broken, cache.of('broken.pdf', 0, PageSize.a4Portrait)),
        isTrue,
      );
      cache.dispose();
    }, skip: skip);

    test('links: web addresses and pages, in page points', () async {
      final cache = PdfLinkCache((_) async => document);
      final links = await cache.of('t.pdf', 0, PageSize.a4Portrait);
      expect(links.links, hasLength(2));
      // Over "Hello" (x 72..100, y 766..782 from the bottom).
      final web = links.at(const Offset(80, 841.89 - 774));
      expect(web?.target.url, Uri.parse('https://example.org/pin'));
      final internal = links.at(const Offset(150, 841.89 - 774));
      expect(internal?.target.pdfPage, 1);
      expect(links.at(const Offset(300, 300)), isNull);
      expect((await cache.of('t.pdf', 1, PageSize.a4Landscape)).links, isEmpty);
      cache.dispose();
    }, skip: skip);

    test('cache stays within its budget', () async {
      final cache = PdfTextCache((_) async => document, budgetBytes: 1);
      await cache.of('t.pdf', 0, PageSize.a4Portrait);
      await cache.of('t.pdf', 1, PageSize.a4Landscape);
      await Future<void>.delayed(Duration.zero);
      expect(cache.bytes, lessThanOrEqualTo(1));
      expect(cache.peek('t.pdf', 0, PageSize.a4Portrait), isNull);
      cache.dispose();
    }, skip: skip);
  });
}
