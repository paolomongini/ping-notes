import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/app/notebook_screen.dart';
import 'package:saber/pin/app/pin_app.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/markdown/md_view.dart';
import 'package:saber/pin/import/new_notebook.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/paper/text_grid.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

import '../utils/test_mock_channel_handlers.dart';

const _notes = r'''
# Analisi

Una funzione **continua** ha limite $f(x_0)$ in ogni punto.
Seconda riga del paragrafo.

- primo punto con $a^2 + b^2$
- secondo punto
- terzo punto con $\frac{1}{x}$

```
int main() {
  return 0;
}
```

> [!teorema] Weierstrass
> Una funzione continua su un compatto ha massimo.
> E anche minimo.

$$\int_0^1 x^2\,dx = \frac{1}{3}$$

Ultimo paragrafo con testo normale.''';

/// Writing text on the real screen: selection over more than one block,
/// clipboard, keyboard, and what a key builds again.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  late Directory folder;
  late String path;
  String? clipboard;

  setUpAll(() async {
    await FileManager.init(shouldWatchRootDirectory: false);
    await stows.recentFiles.waitUntilRead();
  });

  setUp(() async {
    stows.pinWriteFontSize.value = 11;
    stows.pinSidebarOpen.value = false;
    stows.pinSidebarPages.value = false;
    stows.pinViewPositions.value = '{}';
    clipboard = null;
    final relative = '/pin_text_test_${DateTime.now().microsecondsSinceEpoch}';
    folder = Directory('${FileManager.documentsDirectory}$relative')
      ..createSync(recursive: true);
    path = '$relative/Testo.pin';
    await createNotebook(
      parent: folder,
      title: 'Testo',
      build: (_) async => (
        pages: [
          PageData(
            id: 'pg_1',
            size: PageSize.a4Portrait,
            elements: const [
              MarkdownElement(
                id: 'text',
                layout: MarkdownLayout.flow,
                source: _notes,
              ),
            ],
          ),
          PageData(id: 'pg_2', size: PageSize.a4Portrait),
        ],
        settings: <String, Object?>{},
      ),
    );
  });

  tearDown(() => folder.deleteSync(recursive: true));

  final boundary = GlobalKey();

  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(done(), isTrue);
  }

  Future<PinViewportState> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        if (call.method == 'Clipboard.getData') {
          return clipboard == null ? null : {'text': clipboard};
        }
        if (call.method == 'Clipboard.hasStrings') {
          return {'value': clipboard != null};
        }
        return null;
      },
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(home: PinNotebookScreen(path: path)),
      ),
    );
    await settle(tester, () => find.byType(PinViewport).evaluate().isNotEmpty);
    final view = tester.state<PinViewportState>(find.byType(PinViewport));
    await settle(tester, () => view.widget.notebook.loadedPage('pg_1') != null);
    await tester.pump();
    await tester.ensureVisible(find.byTooltip('Write: Markdown text'));
    await tester.pump();
    await tester.tap(find.byTooltip('Write: Markdown text'));
    await tester.pump();
    return view;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    var saved = false;
    unawaited(pinNotebookStore.flushAll().whenComplete(() => saved = true));
    await settle(tester, () => saved);
    await tester.pump(const Duration(seconds: 5));
  }

  /// With PIN_SHOTS=folder, saves what is on screen there to look at it.
  Future<void> shot(WidgetTester tester, String name) async {
    final target = Platform.environment['PIN_SHOTS'];
    if (target == null) return;
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await render.toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$target/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  EditableText editor(WidgetTester tester) =>
      tester.widget<EditableText>(find.byType(EditableText));

  String source(PinViewportState view) => [
    for (final e in view.widget.notebook.loadedPage('pg_1')!.elements)
      if (e is MarkdownElement) e.source,
  ].join('|');

  /// On screen, just before [needle] in the formatted text or the editor.
  Offset before(WidgetTester tester, String needle) {
    for (final box
        in find
            .byWidgetPredicate((w) => w is RichText)
            .evaluate()
            .map((e) => e.renderObject)
            .whereType<RenderParagraph>()) {
      final at = box.text.toPlainText().indexOf(needle);
      if (at < 0) continue;
      final position = TextPosition(offset: at);
      return box.localToGlobal(
        box.getOffsetForCaret(position, Rect.zero) +
            Offset(1, box.getFullHeightForCaret(position) / 2),
      );
    }
    final box = tester
        .state<EditableTextState>(find.byType(EditableText))
        .renderEditable;
    final at = box.plainText.indexOf(needle);
    expect(at, isNonNegative, reason: 'no "$needle" on screen');
    return box.localToGlobal(
      box.getLocalRectForCaret(TextPosition(offset: at)).center +
          const Offset(1, 0),
    );
  }

  Future<void> key(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool control = false,
    bool shift = false,
  }) async {
    if (control) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    }
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump();
  }

  /// What the keyboard of the system does with a letter.
  Future<void> type(WidgetTester tester, String text) async {
    for (final letter in text.split('')) {
      final value = editor(tester).controller.value;
      final selection = value.selection;
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: value.text.replaceRange(selection.start, selection.end, letter),
          selection: TextSelection.collapsed(offset: selection.start + 1),
        ),
      );
      await tester.pump();
    }
  }

  Future<void> click(WidgetTester tester, Offset at, {int times = 1}) async {
    await tester.pump(const Duration(milliseconds: 600));
    for (var i = 0; i < times; i++) {
      final mouse = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(1, 1)); // a hand is never still
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  testWidgets('writing in a line keeps every line on its square', (
    tester,
  ) async {
    await open(tester);
    final last = before(tester, 'Ultimo paragrafo');
    // Blocks as tall in the source as formatted: nothing below them moves.
    for (final block in ['Analisi', 'Seconda riga', 'secondo punto']) {
      final at = before(tester, block);
      await tester.tapAt(at, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 400));
      await settle(
        tester,
        () => editor(tester).controller.text.contains(block),
      );
      expect(before(tester, 'Ultimo paragrafo'), last, reason: block);
      expect(before(tester, block).dy, closeTo(at.dy, 1.5), reason: block);
    }
    await close(tester);
  });

  testWidgets('only the line that does not fit goes to the next page', (
    tester,
  ) async {
    final view = await open(tester);
    const grid = TextGrid();
    final fitting =
        (PageGrid.of(PageSize.a4Portrait, null, grid).text.height / grid.line)
            .round();
    await tester.tapAt(before(tester, 'Ultimo'), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 400));
    await key(tester, LogicalKeyboardKey.keyA, control: true);
    clipboard = [for (var i = 1; i <= fitting + 1; i++) 'line $i'].join('\n');
    await key(tester, LogicalKeyboardKey.keyV, control: true);
    final next = view.widget.notebook;
    await settle(
      tester,
      () => next.loadedPage('pg_2')?.elements.isNotEmpty ?? false,
    );
    expect(source(view), endsWith('\nline $fitting'));
    expect(
      (next.loadedPage('pg_2')!.elements.single as MarkdownElement).source,
      'line ${fitting + 1}',
    );
    await close(tester);
  });

  testWidgets('select, copy, cut, paste and type over more blocks', (
    tester,
  ) async {
    final view = await open(tester);

    // From the first paragraph to the second item of the list.
    final from = before(tester, 'continua'), to = before(tester, 'secondo');
    final below = before(tester, 'Ultimo');
    final mouse = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    for (var i = 1; i <= 10; i++) {
      await mouse.moveTo(Offset.lerp(from, to, i / 10)!);
      await tester.pump();
    }
    // The text does not move while selecting.
    expect(before(tester, 'Ultimo'), below);
    await shot(tester, 'text_dragging');
    await mouse.up();
    await tester.pump();
    await shot(tester, 'text_selected');
    final start = _notes.indexOf('continua'), end = _notes.indexOf('secondo');
    await key(tester, LogicalKeyboardKey.keyC, control: true);
    expect(clipboard, _notes.substring(start, end));

    // A letter takes the place of all of it, as one undo step.
    await type(tester, 'xy');
    expect(source(view), _notes.replaceRange(start, end, 'xy'));
    await key(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(source(view), _notes);

    // Everything: cut, then pasted back.
    await key(tester, LogicalKeyboardKey.keyA, control: true);
    await shot(tester, 'text_all');
    await key(tester, LogicalKeyboardKey.keyX, control: true);
    expect(clipboard, _notes);
    expect(source(view), '');
    await key(tester, LogicalKeyboardKey.keyV, control: true);
    expect(source(view), _notes);
    // Lines of Windows, in the middle of a word, and typing goes on there.
    await click(tester, before(tester, 'nua'));
    clipboard = 'A\r\n\r\n# B';
    await key(tester, LogicalKeyboardKey.keyV, control: true);
    await type(tester, '!');
    expect(source(view), contains('**contiA\n\n# B!nua** ha'));
    await key(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(source(view), _notes);

    // Backwards with the keyboard, over the blocks above; Backspace.
    await click(tester, before(tester, 'Seconda'));
    for (var i = 0; i < 4; i++) {
      await key(tester, LogicalKeyboardKey.arrowUp, shift: true);
    }
    await key(tester, LogicalKeyboardKey.keyC, control: true);
    expect(clipboard, startsWith('Analisi\n\nUna funzione'));
    await key(tester, LogicalKeyboardKey.home, control: true, shift: true);
    await key(tester, LogicalKeyboardKey.backspace);
    expect(source(view), startsWith('Seconda riga'));
    await key(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(source(view), _notes);

    // With the mouse: the menu.
    await click(tester, before(tester, 'normale'), times: 2);
    expect(
      editor(tester).controller.selection
          .textInside(editor(tester).controller.text),
      'normale',
      reason: 'a double click selects the word, also if the hand moves',
    );
    await tester.tapAt(
      before(tester, 'normale'),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cut'));
    await tester.pumpAndSettle();
    expect(clipboard, 'normale');
    expect(source(view), endsWith('con testo .'));
    await type(tester, 'nuovo');
    expect(source(view), endsWith('con testo nuovo.'));

    // Three clicks: the line.
    await click(tester, before(tester, 'Seconda riga'), times: 3);
    await key(tester, LogicalKeyboardKey.keyC, control: true);
    expect(clipboard, 'Seconda riga del paragrafo.');

    // A cancelled press changes nothing.
    final cancelled = await tester.startGesture(
      before(tester, 'Analisi'),
      kind: PointerDeviceKind.mouse,
    );
    await cancelled.moveBy(const Offset(0, 60));
    await cancelled.cancel();
    await tester.pump();
    clipboard = null;
    await key(tester, LogicalKeyboardKey.keyC, control: true);
    expect(clipboard, 'Seconda riga del paragrafo.');
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('the keyboard goes through the blocks as one text', (
    tester,
  ) async {
    final view = await open(tester);
    int caret() {
      // Where a mark typed there lands.
      return source(view).indexOf('§');
    }

    Future<void> expectCaret(String before) async {
      await type(tester, '§');
      final at = caret();
      expect(source(view).substring(at + 1), startsWith(before));
      await key(tester, LogicalKeyboardKey.backspace);
      expect(source(view), _notes);
    }

    // A click inside boxes: on the line that was clicked.
    await click(tester, before(tester, 'return'));
    await expectCaret('return 0;');
    await click(tester, before(tester, 'minimo'));
    await expectCaret('minimo.');
    await click(tester, before(tester, 'Weierstrass'));
    await expectCaret('Weierstrass');

    // To the ends; up and down keep the column.
    await key(tester, LogicalKeyboardKey.home, control: true);
    await expectCaret('# Analisi');
    await key(tester, LogicalKeyboardKey.end, control: true);
    await type(tester, '§');
    expect(source(view), '$_notes§');
    await key(tester, LogicalKeyboardKey.backspace);

    await click(tester, before(tester, 'terzo'));
    final column = before(tester, 'terzo').dx;
    await key(tester, LogicalKeyboardKey.arrowDown); // the empty line
    await key(tester, LogicalKeyboardKey.arrowDown); // the code
    for (var i = 0; i < 3; i++) {
      await key(tester, LogicalKeyboardKey.arrowUp); // "```", empty, list
    }
    await type(tester, '§');
    expect((before(tester, '§').dx - column).abs(), lessThan(12));
    await key(tester, LogicalKeyboardKey.backspace);

    // From the top to the bottom with the down arrow alone.
    await key(tester, LogicalKeyboardKey.home, control: true);
    var last = '';
    for (var i = 0; i < 60 && last != 'Ultimo paragrafo'; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
      last = editor(tester).controller.text.split(' con').first;
    }
    expect(last, 'Ultimo paragrafo');

    // A click on the toolbar does not take the keyboard away.
    await click(
      tester,
      tester.getCenter(find.byTooltip('Write: Markdown text')),
    );
    expect(editor(tester).focusNode.hasFocus, isTrue);

    // Tab does not leave the text.
    await click(tester, before(tester, 'testo normale'));
    await key(tester, LogicalKeyboardKey.tab);
    await type(tester, '§');
    expect(source(view), endsWith('con     §testo normale.'));
    await key(tester, LogicalKeyboardKey.keyZ, control: true);
    await key(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(source(view), _notes);

    // Bold on and off.
    await click(tester, before(tester, 'normale'), times: 2);
    await key(tester, LogicalKeyboardKey.keyB, control: true);
    expect(source(view), endsWith('testo **normale**.'));
    await key(tester, LogicalKeyboardKey.keyI, control: true);
    expect(source(view), endsWith('testo ***normale***.'));
    await key(tester, LogicalKeyboardKey.keyB, control: true);
    expect(source(view), endsWith('testo *normale*.'));
    await key(tester, LogicalKeyboardKey.keyI, control: true);
    expect(source(view), _notes);

    // Enter in code is only a new line, also after "- ".
    await click(tester, before(tester, 'return'));
    await type(tester, '- ');
    await key(tester, LogicalKeyboardKey.enter);
    expect(source(view), contains('  - return 0;'));

    // The caret stays in view when the text goes under the edge.
    view.camera.zoomAt(Offset.zero, 2.5);
    await tester.pump();
    await key(tester, LogicalKeyboardKey.end, control: true);
    await tester.pump();
    final shown = tester.getRect(find.byType(PinViewport));
    final render = tester
        .state<EditableTextState>(find.byType(EditableText))
        .renderEditable;
    final at = render.localToGlobal(
      render
          .getLocalRectForCaret(
            TextPosition(offset: editor(tester).controller.text.length),
          )
          .center,
    );
    expect(shown.contains(at), isTrue, reason: '$at in $shown');
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('typing and selecting leave the other blocks alone', (
    tester,
  ) async {
    final view = await open(tester);
    await click(tester, before(tester, 'normale'));
    // Not built again = the same widgets: a key costs the same in a long
    // text, however many formulas it has.
    List<Widget> others() => [
      for (final element in find.byType(MarkdownBlockView).evaluate())
        element.widget,
    ];
    final blocks = others();
    expect(blocks.length, greaterThan(4));
    void expectSame() {
      final now = others();
      expect(now.length, blocks.length);
      for (final (i, block) in blocks.indexed) {
        expect(identical(now[i], block), isTrue);
      }
    }

    await type(tester, 'abc');
    expect(source(view), endsWith('testo abcnormale.'));
    expectSame();
    final mouse = await tester.startGesture(
      before(tester, 'primo'),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveTo(before(tester, 'massimo'));
    await tester.pump();
    expectSame();
    await mouse.up();
    await tester.pump();

    // A block that only moved down is still found where it is.
    await key(tester, LogicalKeyboardKey.home, control: true);
    await type(tester, 'zz');
    await click(tester, before(tester, 'massimo'));
    await type(tester, '§');
    expect(source(view), contains('ha §massimo.'));
    await close(tester);
  });

  testWidgets('caret and selection after undo, clicks, PageDown, accents', (
    tester,
  ) async {
    final view = await open(tester);
    const end = _notes.length;
    int caret() =>
        source(view).length -
        editor(tester).controller.text.length +
        editor(tester).controller.selection.extentOffset;

    // Undo of repeated text: the caret stays where the text changed.
    await click(tester, before(tester, 'normale'));
    await key(tester, LogicalKeyboardKey.end, control: true);
    for (var i = 0; i < 2; i++) {
      clipboard = 'normale.';
      await key(tester, LogicalKeyboardKey.keyV, control: true);
      await tester.pump(const Duration(seconds: 2));
    }
    await key(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(caret(), end + 8);
    await key(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(source(view), _notes);
    expect(caret(), end);

    // After a click, up and down keep the column of the click.
    await key(tester, LogicalKeyboardKey.home, control: true);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowDown);
    final spot = before(tester, 'massimo');
    await click(tester, spot);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowDown); // the empty line
    await key(tester, LogicalKeyboardKey.arrowUp);
    await type(tester, '§');
    expect(source(view), isNot(contains('\n§> E anche')));
    await key(tester, LogicalKeyboardKey.backspace);
    expect(source(view), _notes);

    // PageDown leaves the selection: a letter must not replace it.
    await key(tester, LogicalKeyboardKey.keyA, control: true);
    final state = tester.state<EditableTextState>(find.byType(EditableText));
    state.userUpdateTextEditingValue(
      state.textEditingValue.copyWith(
        selection: const TextSelection.collapsed(offset: 3),
      ),
      SelectionChangedCause.keyboard,
    );
    await tester.pump();
    await type(tester, 'x');
    expect(source(view), endsWith('\nUltximo paragrafo con testo normale.'));
    expect(source(view), startsWith('# Analisi'));
    await key(tester, LogicalKeyboardKey.keyZ, control: true);

    // An accent composed over a selection of all the blocks.
    await key(tester, LogicalKeyboardKey.keyA, control: true);
    final part = editor(tester).controller.value;
    tester.testTextInput.updateEditingValue(
      part.copyWith(
        text: '´',
        selection: const TextSelection.collapsed(offset: 1),
        composing: const TextRange(start: 0, end: 1),
      ),
    );
    await tester.pump();
    expect(source(view), '´');
    expect(
      editor(tester).controller.value.composing,
      const TextRange(start: 0, end: 1),
    );
    await key(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(source(view), _notes);

    // Bold over pieces that are bold already makes one piece.
    await key(tester, LogicalKeyboardKey.end, control: true);
    clipboard = '\n\n**a** e **b**';
    await key(tester, LogicalKeyboardKey.keyV, control: true);
    await key(tester, LogicalKeyboardKey.home, shift: true);
    if (editor(tester).controller.selection.isCollapsed) {
      final text = editor(tester).controller.text;
      state.userUpdateTextEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection(baseOffset: 0, extentOffset: text.length),
        ),
        SelectionChangedCause.keyboard,
      );
      await tester.pump();
    }
    await key(tester, LogicalKeyboardKey.keyB, control: true);
    expect(source(view), endsWith('\n**a e b**'));
    await key(tester, LogicalKeyboardKey.keyB, control: true);
    expect(source(view), endsWith('\na e b'));
    await close(tester);
  });
}
