import 'dart:async';
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/pin/editor/ink_controller.dart';
import 'package:ping_notes/pin/editor/pin_tools.dart';
import 'package:ping_notes/pin/editor/text_selection_controller.dart';
import 'package:ping_notes/pin/editor/tool_input.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/text/page_text.dart';
import 'package:ping_notes/pin/text/pdf_links.dart';
import 'package:ping_notes/pin/text/pdf_text_cache.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';

Future<PdfDocument> _noDocument(String asset) =>
    Future.error(StateError('no pdf in this test'));

/// Text cache with a fixed text for every page; [loading] delays it.
class FakeTexts extends PdfTextCache {
  new(this.text) : super(_noDocument);
  PageText text;
  Completer<PageText>? loading;

  @override
  PageText? peek(String asset, int page, PageSize size) =>
      loading == null ? text : null;

  @override
  Future<PageText> of(String asset, int page, PageSize size) =>
      loading?.future ?? Future.value(text);
}

class FakeLinks extends PdfLinkCache {
  new(this.links) : super(_noDocument);
  final PageLinks links;

  @override
  PageLinks? peek(String asset, int page, PageSize size) => links;

  @override
  Future<PageLinks> of(String asset, int page, PageSize size) =>
      Future.value(links);
}

/// "Hello Pin world" / "second line", 10×12 pt characters at (50, 100).
PageText sample() {
  const lines = ['Hello Pin world', 'second line'];
  final text = StringBuffer();
  final rects = <Rect>[];
  for (final (row, line) in lines.indexed) {
    final top = 100.0 + row * 20;
    for (var i = 0; i < line.length; i++) {
      text.write(line[i]);
      rects.add(Rect.fromLTWH(50.0 + i * 10, top, 10, 12));
    }
    if (row == 0) {
      text.write('\n');
      rects.add(Rect.fromLTRB(200, top, 200, top + 12));
    }
  }
  return PageText(text.toString(), rects);
}

void main() {
  FlavorConfig.setup();

  late OpenNotebook notebook;
  late FakeTexts texts;
  late TextSelectionController controller;
  final messages = <String>[];
  final followed = <PdfLinkTarget>[];
  const slot = PageSlot(
    index: 0,
    pageId: 'pg_pdf',
    rect: Rect.fromLTWH(0, 0, 595.2756, 841.8898),
  );
  const plainSlot = PageSlot(
    index: 1,
    pageId: 'pg_plain',
    rect: Rect.fromLTWH(0, 900, 595.2756, 841.8898),
  );
  const link = PageLink(
    [Rect.fromLTWH(400, 400, 50, 12)],
    (url: null, pdfPage: 4),
  );

  setUp(() async {
    messages.clear();
    followed.clear();
    notebook = OpenNotebook(
      outline: NotebookOutline(
        id: 'nb',
        title: 't',
        chapters: [
          Chapter(
            id: 'ch',
            title: 't',
            items: [const PageRef('pg_pdf'), const PageRef('pg_plain')],
          ),
        ],
      ),
      loadPage: (id) async => PageData(
        id: id,
        size: PageSize.a4Portrait,
        background: id == 'pg_pdf'
            ? const PdfBackground(asset: 'a.pdf', page: 0)
            : const PatternBackground(pattern: 'blank'),
      ),
      knownPageSizes: {
        'pg_pdf': PageSize.a4Portrait,
        'pg_plain': PageSize.a4Portrait,
      },
    );
    await notebook.page('pg_pdf');
    await notebook.page('pg_plain');
    texts = FakeTexts(sample());
    controller = TextSelectionController(
      notebook: notebook,
      texts: texts,
      links: FakeLinks(const PageLinks([link])),
      onMessage: messages.add,
      onLink: (slot, source, target) => followed.add(target),
    );
  });
  tearDown(() => controller.dispose());

  var clock = Duration.zero;

  /// Presses at page point [from], moves through [to] and releases.
  void drag(
    Offset from, [
    List<Offset> to = const [],
    PageSlot on = slot,
    bool cancel = false,
  ]) {
    clock += const Duration(seconds: 1);
    // Screen = page points here (scale 1, page at the origin).
    controller.pointerDown(
      PointerDownEvent(
        timeStamp: clock,
        position: from,
        kind: PointerDeviceKind.mouse,
      ),
      (slot: on, point: from),
      1,
    );
    for (final point in to) {
      controller.pointerMove(
        PointerMoveEvent(
          timeStamp: clock,
          position: point,
          kind: PointerDeviceKind.mouse,
        ),
        point,
        1,
      );
    }
    final end = to.isEmpty ? from : to.last;
    controller.pointerUp(
      cancel
          ? PointerCancelEvent(timeStamp: clock, position: end)
          : PointerUpEvent(timeStamp: clock, position: end),
    );
  }

  /// [count] quick clicks at [point].
  void clicks(Offset point, int count) {
    clock += const Duration(seconds: 1);
    for (var i = 0; i < count; i++) {
      clock += const Duration(milliseconds: 100);
      controller.pointerDown(
        PointerDownEvent(timeStamp: clock, position: point),
        (slot: slot, point: point),
        1,
      );
      controller.pointerUp(PointerUpEvent(timeStamp: clock, position: point));
    }
  }

  String? selected() => controller.selection.value?.copyText;

  test('drag selects exactly from the press to the release', () {
    // From the left half of "P" to the right half of "w".
    drag(const Offset(111, 105), [
      const Offset(130, 106),
      const Offset(158, 106),
    ]);
    expect(selected(), 'Pin w');
    expect(controller.selection.value!.rects, hasLength(1));
  });

  test('dragging backwards and across lines', () {
    drag(const Offset(84, 125), [const Offset(111, 105)]);
    expect(selected(), 'Pin world\nsec');
    expect(controller.selection.value!.rects, hasLength(2));
  });

  test(
    'a click clears the selection, a double click a word, a triple a line',
    () {
      drag(const Offset(51, 105), [const Offset(101, 105)]);
      expect(selected(), 'Hello');
      clicks(const Offset(300, 300), 1);
      expect(selected(), isNull);
      clicks(const Offset(125, 105), 2);
      expect(selected(), 'Pin');
      clicks(const Offset(125, 105), 3);
      expect(selected(), 'Hello Pin world');
    },
  );

  test('a click on a link follows it', () {
    clicks(const Offset(420, 405), 1);
    expect(followed, [link.target]);
    // Dragging from a link selects instead.
    followed.clear();
    drag(const Offset(420, 405), [const Offset(51, 105)]);
    expect(followed, isEmpty);
  });

  test('a cancelled pointer leaves no selection', () {
    drag(const Offset(51, 105), [const Offset(101, 105)], slot, true);
    expect(selected(), isNull);
  });

  test('pages without text say so', () {
    drag(const Offset(51, 105), [const Offset(101, 105)], plainSlot);
    expect(messages.single, contains('no text to select'));
    texts.text = PageText.empty;
    drag(const Offset(51, 105), [const Offset(101, 105)]);
    expect(messages.last, contains('it is an image'));
  });

  test(
    'a selection made while the text loads appears when it is ready',
    () async {
      texts.loading = Completer();
      clock += const Duration(seconds: 1);
      controller.pointerDown(
        PointerDownEvent(timeStamp: clock, position: const Offset(51, 105)),
        (slot: slot, point: const Offset(51, 105)),
        1,
      );
      controller.pointerMove(
        PointerMoveEvent(timeStamp: clock, position: const Offset(101, 105)),
        const Offset(101, 105),
        1,
      );
      expect(selected(), isNull);
      texts.loading!.complete(sample());
      await Future<void>.delayed(Duration.zero);
      expect(selected(), 'Hello');
      controller.pointerUp(
        PointerUpEvent(timeStamp: clock, position: const Offset(101, 105)),
      );
      expect(selected(), 'Hello');
    },
  );

  test('a drag released before the text loads still selects', () async {
    texts.loading = Completer();
    drag(const Offset(51, 105), [const Offset(101, 105)]);
    expect(selected(), isNull);
    texts.loading!.complete(sample());
    await Future<void>.delayed(Duration.zero);
    expect(selected(), 'Hello');
    expect(messages, isEmpty);
  });

  test('text that arrives after a cancel is ignored', () async {
    texts.loading = Completer();
    drag(const Offset(51, 105), [const Offset(101, 105)], slot, true);
    texts.loading!.complete(sample());
    await Future<void>.delayed(Duration.zero);
    expect(selected(), isNull);
  });

  test('an unreadable page is not called an image', () {
    texts.text = PageText.unreadable;
    drag(const Offset(51, 105), [const Offset(101, 105)]);
    expect(messages.single, contains('Reopen the notebook'));
  });

  test('the selection goes away when pages move, not when ink is added', () {
    drag(const Offset(51, 105), [const Offset(101, 105)]);
    notebook.addElements('pg_pdf', const []);
    expect(selected(), 'Hello');
    notebook.addChapter('Nuovo');
    expect(selected(), isNull);
  });

  test('a click on a text mark picks it; erasing it unpicks it', () {
    final mark = TextMarkElement(
      id: 'el_m',
      style: TextMarkStyle.highlight,
      color: 0x80ffff00,
      rects: const [Rect.fromLTRB(110, 100, 140, 112)],
      text: 'Pin',
    );
    notebook.addElements('pg_pdf', [mark]);
    clicks(const Offset(125, 105), 1);
    expect(controller.selectedMark.value?.mark, same(mark));
    expect(selected(), isNull);
    // A drag selects text and drops the picked mark.
    drag(const Offset(51, 105), [const Offset(101, 105)]);
    expect(controller.selectedMark.value, isNull);
    clicks(const Offset(125, 105), 1);
    notebook.removeElements('pg_pdf', {'el_m'});
    expect(controller.selectedMark.value, isNull);
  });

  test('a double click on a mark selects its word and unpicks the mark', () {
    notebook.addElements('pg_pdf', [
      TextMarkElement(
        id: 'el_m',
        style: TextMarkStyle.highlight,
        color: 0x80ffff00,
        rects: const [Rect.fromLTRB(110, 100, 140, 112)],
      ),
    ]);
    clicks(const Offset(125, 105), 2);
    expect(selected(), 'Pin');
    expect(controller.selectedMark.value, isNull);
  });

  test('a click released before the page loads still picks the mark', () async {
    final page = Completer<PageData>();
    final lazy = OpenNotebook(
      outline: NotebookOutline(
        id: 'nb2',
        title: 't',
        chapters: [
          Chapter(id: 'ch', title: 't', items: [const PageRef('pg_pdf')]),
        ],
      ),
      loadPage: (_) => page.future,
      knownPageSizes: {'pg_pdf': PageSize.a4Portrait},
    );
    final lazyController = TextSelectionController(
      notebook: lazy,
      texts: texts,
      links: FakeLinks(PageLinks.empty),
      onMessage: messages.add,
      onLink: (_, _, _) {},
    );
    addTearDown(lazyController.dispose);
    final mark = TextMarkElement(
      id: 'el_m',
      style: TextMarkStyle.highlight,
      color: 0x80ffff00,
      rects: const [Rect.fromLTRB(110, 100, 140, 112)],
    );
    const point = Offset(125, 105);
    lazyController
      ..pointerDown(const PointerDownEvent(position: point), (
        slot: slot,
        point: point,
      ), 1)
      ..pointerUp(const PointerUpEvent(position: point));
    page.complete(
      PageData(
        id: 'pg_pdf',
        size: PageSize.a4Portrait,
        background: const PdfBackground(asset: 'a.pdf', page: 0),
        elements: [mark],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(lazyController.selectedMark.value?.mark, same(mark));
    expect(messages, isEmpty);
  });

  test('a click on a mark over a link picks the mark', () {
    notebook.addElements('pg_pdf', [
      TextMarkElement(
        id: 'el_m',
        style: TextMarkStyle.underline,
        color: 0xff000000,
        rects: const [Rect.fromLTWH(400, 400, 50, 12)],
      ),
    ]);
    clicks(const Offset(420, 405), 1);
    expect(followed, isEmpty);
    expect(controller.selectedMark.value, isNotNull);
  });

  group('PinToolInput', () {
    late PinToolState tools;
    late InkController ink;
    late PinToolInput input;
    setUp(() {
      tools = PinToolState()..select(PinTool.text);
      ink = InkController(notebook: notebook, tools: tools);
      input = PinToolInput(tools: tools, ink: ink, text: controller);
    });
    tearDown(() {
      input.dispose();
      ink.dispose();
      tools.dispose();
    });

    test('the Text tool selects; the back of the pen still erases', () {
      expect(
        input.accepts(const PointerDownEvent(kind: PointerDeviceKind.mouse)),
        isTrue,
      );
      input.pointerDown(const PointerDownEvent(position: Offset(51, 105)), (
        slot: slot,
        point: const Offset(51, 105),
      ), 1);
      input.pointerMove(
        const PointerMoveEvent(position: Offset(101, 105)),
        const Offset(101, 105),
        1,
      );
      input.pointerUp(const PointerUpEvent(position: Offset(101, 105)));
      expect(selected(), 'Hello');

      expect(
        input.accepts(
          const PointerDownEvent(kind: PointerDeviceKind.invertedStylus),
        ),
        isTrue,
      );
      input.pointerDown(
        const PointerDownEvent(kind: PointerDeviceKind.invertedStylus),
        (slot: slot, point: const Offset(300, 300)),
        1,
      );
      expect(ink.live.value, isNull); // erasing, not drawing
      input.pointerUp(const PointerUpEvent());
      expect(selected(), 'Hello'); // untouched by the eraser pass
    });

    test('fingers scroll; leaving the Text tool clears the selection', () {
      expect(input.scrollDevices, contains(PointerDeviceKind.touch));
      expect(
        input.accepts(const PointerDownEvent(kind: PointerDeviceKind.touch)),
        isFalse,
      );
      drag(const Offset(51, 105), [const Offset(101, 105)]);
      expect(selected(), 'Hello');
      tools.select(PinTool.ballpointPen);
      expect(selected(), isNull);
    });
  });
}
