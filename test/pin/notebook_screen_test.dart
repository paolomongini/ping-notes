import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/editor/pin_toolbar.dart';
import 'package:ping_notes/pin/editor/text_selection_controller.dart';
import 'package:ping_notes/pin/editor/text_selection_overlay.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_view.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/import/pdf_import.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/search/search_ui.dart';
import 'package:ping_notes/pin/text/page_text.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pin_page_view.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

import '../utils/test_mock_channel_handlers.dart';

/// Takes the Text tool from under the Write one.
Future<void> pickTextTool(WidgetTester tester) async {
  await tester.longPress(
    find.byTooltip('Write: Markdown text (hold or right-click for others)'),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.tap(find.text('Text: select and copy from the PDF'));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

/// The whole notebook screen, as the app shows it: catches layout errors that
/// tests of single parts miss (an empty screen in release builds).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  late Directory folder;
  late String relativeFolder;

  setUpAll(() async {
    await FileManager.init(shouldWatchRootDirectory: false);
    await stows.recentFiles.waitUntilRead();
  });

  setUp(() async {
    // Remembered preferences must not leak from one test to the next.
    stows.pinWriteFontSize.value = 11;
    relativeFolder =
        '/pin_screen_test_${DateTime.now().microsecondsSinceEpoch}';
    folder = Directory('${FileManager.documentsDirectory}$relativeFolder')
      ..createSync(recursive: true);
    await createNotebook(
      parent: folder,
      title: 'Quaderno',
      build: (_) async => (
        pages: [
          for (var i = 0; i < 2; i++)
            PageData(
              id: PinId.generate('pg'),
              size: PageSize.a4Portrait,
              // Formatted Markdown with math, valid and not, and a free block.
              elements: [
                if (i == 0) ...[
                  MarkdownElement(
                    id: PinId.element(),
                    layout: MarkdownLayout.flow,
                    source:
                        '# Titolo\n\n```\ncodice\n```\n\n'
                        '> [!teorema] Pitagora\n> \$a^2+b^2=c^2\$\n\n'
                        'Testo **grassetto** e \$x^2\$ e \$\\frac{\$.\n\n'
                        '- [ ] compito\n- [x] fatto\n\n\$\$\\int_0^1 x\\,dx\$\$\n\n'
                        '| a | b |\n|---|---|\n| 1 | 2 |\n\n```\ncodice\n```\n\n> nota',
                  ),
                  MarkdownElement(
                    id: PinId.element(),
                    layout: MarkdownLayout.free,
                    rect: const PinRect(300, 600, 200, null),
                    source: '\$E = mc^2\$',
                  ),
                ],
              ],
            ),
        ],
        settings: <String, Object?>{},
      ),
    );
  });

  tearDown(() => folder.deleteSync(recursive: true));

  testWidgets('opens a notebook and shows its pages and tools', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: PinNotebookScreen(path: '$relativeFolder/Quaderno.ping'),
      ),
    );
    // Opening reads files: let real I/O run, then build.
    for (
      var i = 0;
      i < 20 && find.byType(PinPageView).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
    expect(find.byType(PinPageView), findsWidgets);
    // Wait for the pages themselves (real file reads).
    for (
      var i = 0;
      i < 40 && find.byType(MarkdownView).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    // A colored block with its name and title.
    expect(find.textContaining('Theorem'), findsOneWidget);
    expect(find.textContaining('Pitagora'), findsOneWidget);

    // The copy button of a code block copies it, even with the pen.
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final copy = await tester.startGesture(
      tester.getCenter(
        find
            .descendant(
              of: find.byType(MarkdownView),
              matching: find.byIcon(Icons.content_copy),
            )
            .first,
      ),
      kind: PointerDeviceKind.mouse,
    );
    await copy.up();
    await tester.pump();
    expect(copied, 'codice');
    expect(find.text('Code copied'), findsOneWidget);

    // The Text tool on a page without a PDF: a drag explains why nothing
    // is selected, and nothing breaks.
    await pickTextTool(tester);
    await tester.pump();
    final gesture = await tester.startGesture(
      const Offset(500, 300),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(const Offset(600, 320));
    await gesture.up();
    // The message comes once the page has loaded (real file reads).
    for (
      var i = 0;
      i < 40 && find.textContaining('no text to select').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.takeException(), isNull);
    expect(find.textContaining('no text to select'), findsOneWidget);

    // Close: saves in the background.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => pinNotebookStore.flushAll());
    await tester.pump(const Duration(seconds: 5));
  });

  group('with a real PDF', () {
    final pdfium = File(
      p.absolute('build/linux/x64/debug/bundle/lib/libpdfium.so'),
    );
    final skip = pdfium.existsSync()
        ? null
        : 'needs pdfium from a Linux build (./dev.sh build or run)';

    testWidgets('select text with the Text tool and highlight it', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        Pdfrx.pdfiumModulePath = pdfium.path;
        await pdfrxInitialize();
        await importPdf(
          pdf: File('test/pin/fixtures/text.pdf'),
          parent: folder,
          title: 'Testo',
        );
      });

      Future<void> settle(bool Function() done) async {
        for (var i = 0; i < 40 && !done(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
        }
      }

      await tester.pumpWidget(
        MaterialApp(
          home: PinNotebookScreen(path: '$relativeFolder/Testo.ping'),
        ),
      );
      await settle(() => find.byType(PinPageView).evaluate().isNotEmpty);
      await pickTextTool(tester);
      await tester.pump();

      // "Hello" sits at x 72..100 pt, ~66 pt from the top of page 1.
      final page = tester.getRect(find.byType(PinPageView).first);
      final scale = page.width / 595.2756;
      Offset at(double x, double y) => page.topLeft + Offset(x, y) * scale;
      final gesture = await tester.startGesture(
        at(71, 66),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(at(85, 66));
      await settle(() => find.text('Copy').evaluate().isNotEmpty);
      await gesture.moveTo(at(101, 66));
      await gesture.up();
      await tester.pump();
      expect(find.text('Copy'), findsOneWidget);

      await tester.tap(find.byTooltip('Highlight'));
      await tester.pump();
      expect(find.text('Copy'), findsNothing);
      expect(tester.takeException(), isNull);

      // Close, then let the save (a timer, then real file writes) finish.
      await tester.pumpWidget(const SizedBox());
      String saved() =>
          Directory(p.join(folder.path, 'Testo.ping', 'pages'))
              .listSync()
              .whereType<File>()
              .map((f) => f.readAsStringSync())
              .join();
      for (var i = 0; i < 40 && !saved().contains('textMark'); i++) {
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      }
      final pages = saved();
      expect(pages, contains('"type":"textMark"'));
      expect(pages, contains('"text":"Hello"'));
    }, skip: skip != null);
  });

  testWidgets('Ctrl+F searches the PDF text with options', (tester) async {
    final pdfium = File(
      p.absolute('build/linux/x64/debug/bundle/lib/libpdfium.so'),
    );
    if (!pdfium.existsSync()) return; // needs a Linux build
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final savedCase = stows.pinSearchCaseSensitive.value;
    addTearDown(() => stows.pinSearchCaseSensitive.value = savedCase);
    stows.pinSearchCaseSensitive.value = false;
    await tester.runAsync(() async {
      Pdfrx.pdfiumModulePath = pdfium.path;
      await pdfrxInitialize();
      await importPdf(
        pdf: File('test/pin/fixtures/text.pdf'),
        parent: folder,
        title: 'Cerca',
      );
    });
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 60 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
    }

    await tester.pumpWidget(
      MaterialApp(home: PinNotebookScreen(path: '$relativeFolder/Cerca.ping')),
    );
    await settle(() => find.byType(PinPageView).evaluate().isNotEmpty);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.byType(NotebookSearchBar), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'ESEMPIO');
    await settle(() => find.text('1 of 1').evaluate().isNotEmpty);
    expect(find.text('1 of 1'), findsOneWidget); // across "esem-" / "pio"

    await tester.tap(find.text('Aa'));
    await settle(() => find.text('No results').evaluate().isNotEmpty);
    expect(find.text('No results'), findsOneWidget);
    expect(stows.pinSearchCaseSensitive.value, isTrue); // remembered

    // Keys typed in the search field edit the text (they are not the
    // pages' shortcuts: Canc deletes a mark only on the pages).
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(find.text('ESEMPI'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(find.text('ESEMPI'), findsNothing);

    await tester.tap(find.byTooltip('Close (Esc)'));
    await tester.pump();
    expect(find.byType(NotebookSearchBar), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  });

  testWidgets('write Markdown on a blank page with the Write tool', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: PinNotebookScreen(path: '$relativeFolder/Quaderno.ping'),
      ),
    );
    for (
      var i = 0;
      i < 20 && find.byType(PinPageView).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.ensureVisible(
      find.byTooltip('Write: Markdown text (hold or right-click for others)'),
    );
    await tester.pump();
    await tester.tap(
      find.byTooltip('Write: Markdown text (hold or right-click for others)'),
    );
    await tester.pump();

    // Page 2 is blank: a click starts its text.
    // Go to page 2 (blank).
    final viewport = tester.state<PinViewportState>(find.byType(PinViewport));
    final page2Id = viewport.layout.slots[1].pageId;
    viewport.showPage(page2Id);
    for (var k = 0; k < 10; k++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    final page2View = find.byWidgetPredicate(
      (w) => w is PinPageView && w.info.pageId == page2Id,
    );
    final page2 = tester.getRect(page2View);
    expect(page2.top, lessThan(100));
    // The margins show while writing (once the page has loaded).
    final guides = find.byWidgetPredicate(
      (w) =>
          w is CustomPaint &&
          w.painter.runtimeType.toString() == '_MarginGuidesPainter',
    );
    for (var i = 0; i < 40 && guides.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is CustomPaint &&
            w.painter.runtimeType.toString() == '_MarginGuidesPainter',
      ),
      findsWidgets,
    );

    final spot = Offset(page2.center.dx, 400);
    Future<void> click(Offset at) async {
      final gesture = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.up();
      // A single click acts once no second click can follow.
      await tester.pump(const Duration(milliseconds: 400));
      // Real file reads (a page still loading) need real time.
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    Future<void> doubleClick(Offset at) async {
      for (var i = 0; i < 2; i++) {
        final gesture = await tester.startGesture(
          at,
          kind: PointerDeviceKind.mouse,
        );
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 80));
      }
      await tester.pump(const Duration(milliseconds: 400));
    }

    // A click and nothing typed leaves nothing behind.
    await click(spot);
    expect(find.byType(EditableText), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(EditableText), findsNothing);

    await click(spot);
    // Writing starts at the height of the click (empty lines added above).
    expect(
      (tester.getRect(find.byType(EditableText)).top - spot.dy).abs(),
      lessThan(40),
    );
    await tester.enterText(find.byType(EditableText), '# Novità');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(EditableText), findsNothing);
    // Formatted: the heading without its "# ".
    expect(find.textContaining('Novità'), findsOneWidget);
    expect(find.textContaining('# Novità'), findsNothing);

    // A click on it shows the source again.
    await click(tester.getCenter(find.textContaining('Novità')));
    expect(find.byType(EditableText), findsOneWidget);
    final editor = tester.widget<EditableText>(find.byType(EditableText));
    expect(editor.controller.text, '# Novità');

    // Ctrl+Z undoes the typing at once (and the creation with it).
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.textContaining('Novità'), findsNothing);

    // Canc on an empty line moves the line below up; Backspace at the start
    // of a line joins it to the one above.
    await click(spot);
    final caretLine = tester.widget<EditableText>(find.byType(EditableText));
    caretLine.controller.text = 'sopra';
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    final editing = tester.widget<EditableText>(find.byType(EditableText));
    editing.controller.text = 'sotto';
    editing.controller.selection = const TextSelection.collapsed(offset: 0);
    await tester.pump();
    final lowBefore = tester.getRect(find.byType(EditableText)).top;
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    final lowAfter = tester.getRect(find.byType(EditableText)).top;
    expect(lowAfter, lessThan(lowBefore - 5), reason: 'the line moved up');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    // A double click elsewhere adds a free block there.
    final spot2 = Offset(page2.center.dx, 600);
    await doubleClick(spot2);
    expect(find.byType(EditableText), findsOneWidget);
    // Only a free block: no page text was started by the first click.
    expect(
      (tester.getRect(find.byType(EditableText)).top - spot2.dy).abs(),
      lessThan(20),
    );
    await tester.enterText(find.byType(EditableText), 'Libero');
    await tester.pump();

    // The size picked in the toolbar applies to it.
    expect(find.byType(DropdownButton<double>), findsOneWidget);
    final before = tester.getRect(find.byType(EditableText)).height;
    tester.widget<PinToolbar>(find.byType(PinToolbar)).onFontSizePicked!(22);
    await tester.pump();
    final after = tester.getRect(find.byType(EditableText)).height;
    expect(after, closeTo(before * 2, before * 0.2)); // 11 pt → 22 pt
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    final texts = find.textContaining('Libero');
    expect(texts, findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('text past the bottom of a page goes on a new page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: PinNotebookScreen(path: '$relativeFolder/Quaderno.ping'),
      ),
    );
    Future<void> settle([int rounds = 10]) async {
      for (var i = 0; i < rounds; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle(20);
    final viewport = tester.state<PinViewportState>(find.byType(PinViewport));
    expect(viewport.layout.slots, hasLength(2));
    final page2Id = viewport.layout.slots[1].pageId;
    viewport.showPage(page2Id);
    await settle();
    await tester.ensureVisible(
      find.byTooltip('Write: Markdown text (hold or right-click for others)'),
    );
    await tester.pump();
    await tester.tap(
      find.byTooltip('Write: Markdown text (hold or right-click for others)'),
    );
    await tester.pump();
    final page2 = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is PinPageView && w.info.pageId == page2Id,
      ),
    );
    final gesture = await tester.startGesture(
      Offset(page2.center.dx, page2.top + 120),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(find.byType(EditableText), findsOneWidget);

    // 80 lines: about 46 fit on an A4 page at 11 pt.
    final lines = [for (var i = 1; i <= 80; i++) 'riga $i'].join('\n');
    await tester.enterText(find.byType(EditableText), lines);
    await settle();

    final slots = tester
        .state<PinViewportState>(find.byType(PinViewport))
        .layout
        .slots;
    expect(slots, hasLength(3), reason: 'a page was added after page 2');
    expect(slots[1].pageId, page2Id);
    // The caret followed the moved lines onto the new page.
    final editor = tester.widget<EditableText>(find.byType(EditableText));
    expect(editor.controller.text, contains('riga 80'));
    expect(editor.controller.text, isNot(contains('riga 1\n')));

    // A very long paste fills as many new pages as needed.
    final many = [for (var i = 1; i <= 200; i++) 'altra $i'].join('\n');
    await tester.enterText(find.byType(EditableText), many);
    await settle(20);
    final after = tester
        .state<PinViewportState>(find.byType(PinViewport))
        .layout
        .slots;
    expect(after.length, greaterThanOrEqualTo(6));
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      contains('altra 200'),
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle();

    // One Ctrl+Z: the typing and the new page go away together.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle();
    expect(
      tester.state<PinViewportState>(find.byType(PinViewport)).layout.slots,
      hasLength(2),
    );

    // The next page is taken: writing past the bottom of page 1 stops
    // there, nothing moves, and the user is told.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    final current = tester.state<PinViewportState>(find.byType(PinViewport));
    final page1Id = current.layout.slots[0].pageId;
    current.showPage(page1Id);
    await settle();
    final page1 = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is PinPageView && w.info.pageId == page1Id,
      ),
    );
    // Page 2 gets a drawing-free but written line, so it is taken.
    current.showPage(page2Id);
    await settle();
    final page2b = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is PinPageView && w.info.pageId == page2Id,
      ),
    );
    final g2 = await tester.startGesture(
      Offset(page2b.center.dx, page2b.top + 120),
      kind: PointerDeviceKind.mouse,
    );
    await g2.up();
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    await tester.enterText(find.byType(EditableText), 'occupata');
    await settle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    current.showPage(page1Id);
    await settle();
    final g1 = await tester.startGesture(
      Offset(page1.center.dx, page1.top + 30),
      kind: PointerDeviceKind.mouse,
    );
    await g1.up();
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(find.byType(EditableText), findsOneWidget);
    final before = tester
        .widget<EditableText>(find.byType(EditableText))
        .controller
        .text;
    await tester.enterText(
      find.byType(EditableText),
      [for (var i = 1; i <= 120; i++) 'troppo $i'].join('\n'),
    );
    await settle();
    expect(find.textContaining('The next page is taken'), findsOneWidget);
    expect(
      tester.state<PinViewportState>(find.byType(PinViewport)).layout.slots,
      hasLength(2),
    );
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      before,
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await settle();
  });

  testWidgets('the selection menu sits in a stack and lets taps through', (
    tester,
  ) async {
    var behindTaps = 0;
    var copies = 0;
    final camera = ViewportCamera()
      ..configure(const Size(800, 600), const Rect.fromLTWH(0, 0, 800, 2000));
    final text = PageText('Ciao', [
      for (var i = 0; i < 4; i++) Rect.fromLTWH(100.0 + i * 10, 200, 10, 12),
    ]);
    final selection = ValueNotifier<PinTextSelection?>(
      PinTextSelection(
        slot: const PageSlot(
          index: 0,
          pageId: 'pg',
          rect: Rect.fromLTWH(0, 0, 595, 842),
        ),
        source: const PdfBackground(asset: 'a.pdf', page: 0),
        text: text,
        start: 0,
        end: 4,
      ),
    );
    addTearDown(selection.dispose);
    final picked = ValueNotifier<SelectedMark?>(null);
    addTearDown(picked.dispose);
    final marks = <TextMarkStyle>[];
    var deletes = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => behindTaps++,
              ),
            ),
            TextSelectionMenu(
              selection: selection,
              selectedMark: picked,
              camera: camera,
              onCopy: () => copies++,
              onMark: marks.add,
              onDelete: () => deletes++,
            ),
          ],
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Copy'));
    expect(copies, 1);
    await tester.tapAt(const Offset(700, 500));
    expect(behindTaps, 1);

    await tester.tap(find.byTooltip('Underline'));
    expect(marks, [TextMarkStyle.underline]);
    expect(find.byTooltip('Delete'), findsNothing);

    // A picked mark: its style is shown and it can be deleted.
    selection.value = null;
    picked.value = (
      slot: const PageSlot(
        index: 0,
        pageId: 'pg',
        rect: Rect.fromLTWH(0, 0, 595, 842),
      ),
      mark: TextMarkElement(
        id: 'el_m',
        style: TextMarkStyle.highlight,
        color: 0x80ffff00,
        rects: const [Rect.fromLTWH(100, 200, 40, 12)],
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Delete'));
    expect(deletes, 1);

    picked.value = null;
    await tester.pump();
    expect(find.text('Copy'), findsNothing);

    // Read-only notebooks: only Copy.
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            TextSelectionMenu(
              selection: selection,
              selectedMark: picked,
              camera: camera,
              canEdit: (_) => false,
              onCopy: () {},
              onMark: marks.add,
              onDelete: () {},
            ),
          ],
        ),
      ),
    );
    selection.value = PinTextSelection(
      slot: const PageSlot(
        index: 0,
        pageId: 'pg',
        rect: Rect.fromLTWH(0, 0, 595, 842),
      ),
      source: const PdfBackground(asset: 'a.pdf', page: 0),
      text: text,
      start: 0,
      end: 4,
    );
    await tester.pump();
    expect(find.text('Copy'), findsOneWidget);
    expect(find.byTooltip('Highlight'), findsNothing);
  });
}
