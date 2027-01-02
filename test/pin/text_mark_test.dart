import 'dart:async';
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/tools/stroke_properties.dart';
import 'package:ping_notes/pin/editor/ink_controller.dart';
import 'package:ping_notes/pin/editor/pin_tools.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_render.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/text/page_text.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';

import 'text_selection_test.dart' show FakeTexts, sample;

TextMarkElement mark({
  TextMarkStyle style = TextMarkStyle.highlight,
  List<Rect> rects = const [Rect.fromLTRB(50, 100, 200, 112)],
}) => TextMarkElement(
  id: 'el_mark',
  style: style,
  color: 0x80ffeb3b,
  rects: rects,
  source: const TextMarkSource(pdf: 'a.pdf', page: 0, start: 0, end: 15),
  text: 'Hello Pin world',
);

void main() {
  FlavorConfig.setup();
  StrokeOptionsExtension.setDefaults();

  group('TextMarkElement', () {
    test('round trip, keeping unknown fields', () {
      final json = {...mark().toJson(), 'future': 42};
      final decoded = standardElements.decode(json) as TextMarkElement;
      expect(decoded.toJson(), json);
      expect(decoded.style, TextMarkStyle.highlight);
      expect(decoded.rects, mark().rects);
      expect(decoded.source?.end, 15);
      expect(decoded.text, 'Hello Pin world');
    });

    test('without the optional fields', () {
      final json = mark().toJson()
        ..remove('source')
        ..remove('text');
      final decoded = standardElements.decode(json) as TextMarkElement;
      expect(decoded.source, isNull);
      expect(decoded.text, isEmpty);
    });

    test('damaged data is kept unchanged, not lost', () {
      for (final damage in <Json>[
        {'style': 'squiggle'},
        {'rects': 'oops'},
        {
          'rects': [
            [1, 2, 3],
          ],
        },
        {
          'rects': [
            [10, 0, 5, 1],
          ],
        },
        {'color': 'yellow'},
        {
          'source': {'pdf': 'a.pdf'},
        },
      ]) {
        final json = {...mark().toJson(), ...damage};
        final decoded = standardElements.decode(json);
        expect(decoded, isA<UnknownElement>(), reason: '$damage');
        expect(decoded.toJson(), json);
      }
    });

    test('colors: only #aarrggbb', () {
      expect(colorFromJson('#80ffeb3b'), 0x80ffeb3b);
      expect(colorToJson(0x0000000f), '#0000000f');
      for (final bad in ['#-0000001', '#fff', 'ffeb3b80', 42, null]) {
        expect(() => colorFromJson(bad), throwsFormatException, reason: '$bad');
      }
    });

    test('a newer version is kept unchanged', () {
      final json = {...mark().toJson(), 'v': 99};
      expect(standardElements.decode(json), isA<UnknownElement>());
    });

    test('highlight: one highlighter stroke per line, as tall as it', () {
      final element = mark(
        rects: const [
          Rect.fromLTRB(50, 100, 200, 112),
          Rect.fromLTRB(50, 120, 110, 132),
        ],
      );
      expect(element.inkStrokes, hasLength(2));
      expect(identical(element.inkStrokes, element.inkStrokes), isTrue);
      for (final (i, stroke) in element.inkStrokes.indexed) {
        expect(stroke.tool, 'Highlighter');
        expect(stroke.pressure, isFalse);
        final saber = StrokeRender.penStroke(stroke);
        final bounds = saber.highQualityPath.getBounds();
        final rect = element.rects[i];
        expect(bounds.top, closeTo(rect.top, 1));
        expect(bounds.bottom, closeTo(rect.bottom, 1));
        expect(bounds.left, closeTo(rect.left, 1));
        expect(bounds.right, closeTo(rect.right, 1));
      }
    });

    test('underline and strike: a thin even pencil line', () {
      final under = mark(style: TextMarkStyle.underline).inkStrokes.single;
      final strike = mark(style: TextMarkStyle.strike).inkStrokes.single;
      expect(under.tool, 'Pencil');
      expect(under.size, closeTo(1, 0.01)); // 12 pt line / 12
      expect(under.points[1], greaterThan(110)); // near the bottom
      expect(strike.points[1], closeTo(106, 0.01)); // the middle
    });

    test('a box narrower than the line height still draws', () {
      final element = mark(rects: const [Rect.fromLTRB(50, 100, 54, 112)]);
      final bounds = StrokeRender.penStroke(element.inkStrokes.single)
          .highQualityPath
          .getBounds();
      expect(bounds.isFinite, isTrue);
      expect(bounds.width, greaterThan(0));
    });
  });

  group('PageText.rangeUnderStroke', () {
    final text = sample(); // "Hello Pin world" / "second line"

    test('a stroke along a line covers the characters it crosses', () {
      final range = text.rangeUnderStroke([
        for (var x = 112.0; x <= 158; x += 4) Offset(x, 106),
      ], 12);
      expect(range, (6, 11)); // "Pin w"
    });

    test('a stroke away from the text does not snap', () {
      expect(
        text.rangeUnderStroke([
          for (var x = 50.0; x <= 200; x += 10) Offset(x, 400),
        ], 12),
        isNull,
      );
      // Crossing one letter on the way does not make it a highlight.
      expect(
        text.rangeUnderStroke([
          const Offset(55, 106),
          for (var y = 150.0; y <= 400; y += 10) Offset(55, y),
        ], 12),
        isNull,
      );
      expect(PageText.empty.rangeUnderStroke([Offset.zero], 1), isNull);
    });

    test('a thick stroke on one line does not reach the next', () {
      // Points in the lower part of line 1 (100..112), 8 pt above line 2.
      final range = text.rangeUnderStroke([
        for (var x = 52.0; x <= 98; x += 2) Offset(x, 111),
      ], 40);
      expect(range, (0, 5)); // "Hello" only
    });

    test('two columns: only the line touched most', () {
      // Column 1: three lines at x 50..90; column 2 starts after them in
      // reading order, but on the same row as column 1's first line.
      final text = StringBuffer();
      final rects = <Rect>[];
      void line(String chars, double x, double y, {bool breakAfter = true}) {
        for (var i = 0; i < chars.length; i++) {
          text.write(chars[i]);
          rects.add(Rect.fromLTWH(x + i * 10, y, 10, 12));
        }
        if (breakAfter) {
          text.write('\n');
          final right = x + chars.length * 10;
          rects.add(Rect.fromLTRB(right, y, right, y + 12));
        }
      }

      line('aaaa', 50, 100);
      line('bbbb', 50, 120);
      line('cccc', 50, 140);
      line('xy', 400, 100, breakAfter: false);
      final columns = PageText(text.toString(), rects);
      final range = columns.rangeUnderStroke([
        for (var x = 52.0; x <= 88; x += 2) Offset(x, 106),
        for (var x = 402.0; x <= 406; x += 2) Offset(x, 106),
      ], 12);
      expect(range, (0, 4)); // "aaaa", not columns 1 and 2 in between
    });
  });

  group('highlighter and eraser', () {
    late OpenNotebook notebook;
    late PinToolState tools;
    late FakeTexts texts;
    late InkController ink;
    const slot = PageSlot(
      index: 0,
      pageId: 'pg',
      rect: Rect.fromLTWH(0, 0, 595.2756, 841.8898),
    );

    setUp(() async {
      notebook = OpenNotebook(
        outline: NotebookOutline(
          id: 'nb',
          title: 't',
          chapters: [
            Chapter(id: 'ch', title: 't', items: [const PageRef('pg')]),
          ],
        ),
        loadPage: (id) async => PageData(
          id: id,
          size: PageSize.a4Portrait,
          background: const PdfBackground(asset: 'a.pdf', page: 0),
        ),
        knownPageSizes: {'pg': PageSize.a4Portrait},
      );
      await notebook.page('pg');
      tools = PinToolState()..select(PinTool.highlighter);
      texts = FakeTexts(sample());
      ink = InkController(notebook: notebook, tools: tools, texts: texts);
    });
    tearDown(() {
      tools.highlighterSnapsToText = false;
      ink.dispose();
      tools.dispose();
    });

    List<PinElement> elements() => notebook.loadedPage('pg')!.elements;

    void stroke(List<Offset> points, {PointerDeviceKind? kind}) {
      final device = kind ?? PointerDeviceKind.stylus;
      ink.pointerDown(PointerDownEvent(kind: device, position: points.first), (
        slot: slot,
        point: points.first,
      ), 1);
      for (final point in points.skip(1)) {
        ink.pointerMove(
          PointerMoveEvent(kind: device, position: point),
          point,
          1,
        );
      }
      ink.pointerUp(PointerUpEvent(kind: device, position: points.last));
    }

    final alongPin = [for (var x = 112.0; x <= 138; x += 2) Offset(x, 106)];

    test('with the option off, a highlighter stroke stays a stroke', () {
      stroke(alongPin);
      expect(elements().single, isA<StrokeElement>());
    });

    test('with the option on, it becomes a highlight of the text', () {
      tools.highlighterSnapsToText = true;
      stroke(alongPin);
      final element = elements().single as TextMarkElement;
      expect(element.text, 'Pin');
      expect(element.style, TextMarkStyle.highlight);
      expect(element.color, tools.pens[PinTool.highlighter]!.color.toARGB32());
      expect(element.source?.start, 6);
      // One command: one undo removes it.
      notebook.undo();
      expect(elements(), isEmpty);
    });

    test('with the option on, a stroke away from text stays a stroke', () {
      tools.highlighterSnapsToText = true;
      stroke([for (var y = 300.0; y < 400; y += 5) Offset(100, y)]);
      expect(elements().single, isA<StrokeElement>());
    });

    test('other pens never snap', () {
      tools
        ..highlighterSnapsToText = true
        ..select(PinTool.ballpointPen);
      stroke(alongPin);
      expect(elements().single, isA<StrokeElement>());
    });

    test('text not loaded at pen-up: the stroke stays, right away', () {
      tools.highlighterSnapsToText = true;
      texts.loading = Completer();
      stroke(alongPin);
      expect(elements().single, isA<StrokeElement>());
      texts.loading!.complete(sample());
    });

    test('the eraser removes a text mark it touches', () {
      notebook.addElements('pg', [mark()]);
      tools.select(PinTool.eraser);
      stroke([const Offset(120, 106), const Offset(122, 106)]);
      expect(elements(), isEmpty);
    });
  });
}
