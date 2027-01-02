import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/elements/markdown/md_parser.dart';
import 'package:ping_notes/pin/elements/markdown/md_view.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/paper/paper.dart';
import 'package:ping_notes/pin/paper/text_grid.dart';

const _everything = r'''
# A long title that does not fit in one line of this narrow page at all
Some text with `code`, **bold**, a formula $x^2$ and enough words to need a second line, ≤ and → too.
A tall one $\frac{\frac{a}{b}}{\frac{c}{d}}$ in the middle of a line, with more words after it.

## Second
- one
- [ ] two, long enough to go on the next line of the page, as it happens in notes
  - three $\sum_{i=0}^n i$
1. four
### Third
> A quote
> on two lines
#### Fourth
```dart
final a = 1;
final b = 2;
```
$$\int_0^1 \frac{x^2}{1 + x} dx$$
| a | b |
|---|---|
| 1 | $\frac12$ |
---
> [!theorem] Pitagora
> For *every* triangle:
> $$a^2 + b^2 = c^2$$

The end.''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // The real font: the one of the tests has other proportions.
    for (final (family, folder) in [
      ('AtkinsonHyperlegibleNext', 'Atkinson'),
      ('FiraMono', 'Fira'),
    ]) {
      final loader = FontLoader(family);
      for (final file
          in Directory('assets/google_fonts')
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.contains(folder))) {
        loader.addFont(
          file.readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
        );
      }
      await loader.load();
    }
  });

  test('settings: kept, missing or unreadable', () {
    const usual = TextGrid();
    const chosen = TextGrid(size: 14, squaresPerLine: 2);
    expect(TextGrid.of({}), usual);
    final settings = chosen.writtenIn({
      'other': 1,
      'text': {'new': true},
    });
    expect(TextGrid.of(settings), chosen);
    expect(settings['other'], 1);
    expect((settings['text']! as Map)['new'], true);
    for (final bad in [
      3,
      'x',
      {'size': 'big', 'squaresPerLine': 7},
      {'size': double.nan, 'squaresPerLine': -1},
      {'size': 1e9, 'squaresPerLine': 1.5},
    ]) {
      expect(TextGrid.of({'text': bad}), usual);
    }
  });

  test('a post-it has a margin only at its sticky side', () {
    for (final (pattern, left) in [('college', true), ('college-rtl', false)]) {
      const size = PageSize(170, 150);
      final paper = PatternBackground(pattern: pattern);
      final line = PageGrid.marginLineOf(paper, size.width)!;
      final text = PageGrid.of(
        size,
        paper,
        const TextGrid(),
        stick: StickSide.top,
      ).text;
      // After the margin line of the paper.
      expect(left ? text.left : size.width - text.right, greaterThan(line));
      expect(left ? size.width - text.right : text.left, 8);
    }
    for (final grid in [
      const TextGrid(),
      const TextGrid(size: 14),
      const TextGrid(squaresPerLine: 0),
    ]) {
      for (final stick in StickSide.values) {
        const size = PageSize(170, 150);
        final text = PageGrid.of(size, null, grid, stick: stick).text;
        final margins = {
          StickSide.top: text.top,
          StickSide.right: size.width - text.right,
          StickSide.bottom: size.height - text.bottom,
          StickSide.left: text.left,
        };
        margins.forEach((side, margin) {
          if (side == stick) {
            expect(margin, greaterThanOrEqualTo(15), reason: '$side');
          } else {
            expect(margin, inInclusiveRange(4, 13), reason: '$side');
          }
        });
      }
    }
  });

  test('on every page the text is on the squares, inside a white border', () {
    for (final size in [
      PageSize.a4Portrait,
      PageSize.slide16x9,
      const PageSize(120, 100),
      const PageSize(170, 150),
      const PageSize(240, 700),
    ]) {
      for (final font in [8.0, 11.0, 14.0]) {
        for (final squares in [1, 2]) {
          for (final pattern in ['grid', 'college', 'college-rtl']) {
            final grid = PageGrid.of(
              size,
              PatternBackground(pattern: pattern, margin: 40),
              TextGrid(size: font, squaresPerLine: squares),
            );
            bool onLine(double at, double from) {
              final steps = (at - from) / grid.square;
              return (steps - steps.round()).abs() < 1e-6;
            }

            final area = grid.squares, text = grid.text;
            expect(area.left, greaterThanOrEqualTo(4));
            expect(area.top, greaterThanOrEqualTo(4));
            expect(area.right, closeTo(size.width - area.left, 1e-6));
            for (final x in [text.left, text.right]) {
              expect(onLine(x, area.left), isTrue);
            }
            for (final y in [text.top, text.bottom]) {
              expect(onLine(y, area.top), isTrue);
            }
            expect(text.width, greaterThan(size.width * 0.3));
            expect(text.height, greaterThan(font));
            expect(text.top, greaterThanOrEqualTo(15));
            if (pattern == 'college') expect(text.left, greaterThan(40));
            final snapped = grid.snap(const Offset(61, 47));
            expect(onLine(snapped.dx, area.left), isTrue);
            expect(onLine(snapped.dy, area.top), isTrue);
          }
        }
      }
    }
  });

  testWidgets('every line and every block takes whole squares', (tester) async {
    tester.view.physicalSize = const Size(700, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();
    for (final (font, squares) in [
      for (final font in [8.0, 9.0, 10.0, 11.0, 12.0, 14.0, 18.0])
        for (final squares in [1, 2]) (font, squares),
    ]) {
      // Text of another size on the squares of a notebook at 11.
      for (final notebook in {11.0, font}) {
        final text = TextGrid(size: notebook, squaresPerLine: squares);
        final metrics = text.metricsFor(font);
        final settings = text.writtenIn({});
        const page = PageSize(350, 700);
        const paper = PatternBackground(pattern: 'grid');
        final area = PageGrid.of(page, paper, text).text;
        final scale = text.scaleFor(font);
        await tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: boundary,
                child: SizedBox(
                  width: 700,
                  height: 1400,
                  child: ColoredBox(
                    color: Colors.white,
                    child: CustomPaint(
                      painter: PaperPainter.of(
                        paper,
                        page: page,
                        settings: settings,
                      ),
                      child: Stack(
                        children: [
                          Positioned(
                            left: area.left * 2,
                            top: area.top * 2,
                            width: area.width * 2,
                            child: FittedBox(
                              fit: BoxFit.fitWidth,
                              child: SizedBox(
                                width: area.width / scale,
                                child: MarkdownView(
                                  document: MdDocument.parse(_everything),
                                  metrics: metrics,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final view = tester.renderObject<RenderBox>(find.byType(MarkdownView));
        final blocks = find.byType(MdSnap);
        expect(blocks, findsAtLeast(12));
        for (final element in blocks.evaluate()) {
          final box = element.renderObject! as RenderBox;
          final top = box.localToGlobal(Offset.zero, ancestor: view).dy;
          for (final length in [top, box.size.height]) {
            final steps = length / metrics.square;
            expect(
              (steps - steps.round()).abs(),
              lessThan(0.01),
              reason: '$font on $notebook/$squares: $element',
            );
          }
        }
        // The lines inside a paragraph too, not only its end.
        for (final paragraph in tester.renderObjectList<RenderParagraph>(
          find.descendant(
            of: find.byType(MarkdownView),
            matching: find.byWidgetPredicate(
              (w) => w is RichText && w.text.toPlainText().length > 20,
            ),
          ),
        )) {
          // Flutter rounds its height up to a whole point.
          final over = paragraph.size.height % metrics.square;
          expect(
            over < 1 || over > metrics.square - 0.01,
            isTrue,
            reason: '$font/$squares ${paragraph.text.toPlainText()}',
          );
        }
        // The letters stand just above a rule, formula in the line or not.
        for (final paragraph in tester.renderObjectList<RenderParagraph>(
          find.descendant(
            of: find.byType(MarkdownView),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is RichText &&
                  RegExp('[a-z]{3}').hasMatch(w.text.toPlainText()),
            ),
          ),
        )) {
          final shown = paragraph.text.toPlainText();
          for (final words in RegExp('[^\uFFFC]+').allMatches(shown)) {
            for (final box in paragraph.getBoxesForSelection(
              TextSelection(baseOffset: words.start, extentOffset: words.end),
            )) {
              // The part of a letter's height above its baseline.
              final baseline = box.top + (box.bottom - box.top) * 0.757;
              final y = paragraph
                  .localToGlobal(Offset(0, baseline), ancestor: view)
                  .dy;
              expect(
                metrics.square - y % metrics.square,
                closeTo(metrics.body * 0.08, 0.6),
                reason: '$font on $notebook/$squares $shown',
              );
            }
          }
        }
        final target = Platform.environment['PIN_SHOTS'];
        if (target != null) {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await render.toImage();
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            File(
              '$target/grid_${notebook.toInt()}_${font.toInt()}_$squares.png',
            ).writeAsBytesSync(png!.buffer.asUint8List());
          });
        }
      }
    }
    expect(tester.takeException(), isNull);
  });
}
