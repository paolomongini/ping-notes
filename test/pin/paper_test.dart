import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/home/preview_card.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/paper/paper.dart';
import 'package:ping_notes/pin/paper/paper_dialog.dart';
import 'package:ping_notes/pin/paper/text_grid.dart';
import 'package:ping_notes/pin/sheets/post_it.dart';
import 'package:ping_notes/pin/sidebar/page_commands.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:sbn/canvas_background_pattern.dart';

import '../utils/test_mock_channel_handlers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  test('the distance is its own, the imported one or the usual one', () {
    const grid = PatternBackground(pattern: 'grid', color: 0xffffff00);
    final free = const TextGrid(squaresPerLine: 0).writtenIn({});
    double? spacing(PatternBackground paper, [Json more = const {}]) =>
        measured(paper, {...free, ...more}).spacing;
    expect(measured(grid, free).color, grid.color);
    expect(measured(grid, free).margin, isNull);
    expect(spacing(grid), closeTo(14.17, 0.01));
    expect(spacing(grid, {'lineHeight': 24}), 24);
    expect(spacing(grid, {'lineHeight': 'x'}), closeTo(14.17, 0.01));
    const wide = PatternBackground(pattern: 'college', spacing: 30);
    expect(spacing(wide, {'lineHeight': 24}), 30);
    expect(measured(wide, free).margin, 60);
    const tiny = PatternBackground(pattern: 'grid', spacing: 1e-9);
    expect(spacing(tiny), 4);

    // Otherwise the text decides, unless the paper has nothing to do with it.
    final two = const TextGrid(size: 10, squaresPerLine: 2).writtenIn({});
    expect(measured(tiny, {}).spacing, closeTo(15.4, 1e-9));
    expect(measured(tiny, two).spacing, closeTo(7, 1e-9));
    expect(measured(wide, two).spacing, closeTo(14, 1e-9));
    const music = PatternBackground(pattern: 'staffs', spacing: 9);
    expect(measured(music, {}).spacing, 9);
  });

  test('every pattern is drawn, on any size, and none leaves the page', () {
    for (final pattern in CanvasBackgroundPattern.values) {
      final painter = PaperPainter.of(
        PatternBackground(pattern: pattern.name, spacing: 1e-9),
        page: PageSize.a4Portrait,
        settings: {},
      );
      expect(painter == null, pattern == .none);
      for (final size in [
        Size.zero,
        const Size(5, 3),
        const Size(1190, 1684),
      ]) {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        painter?.paint(canvas, size);
        recorder.endRecording().dispose();
      }
    }
    for (final name in ['none', '', 'from the future']) {
      final paper = PatternBackground(pattern: name);
      expect(
        PaperPainter.of(paper, page: PageSize.a4Portrait, settings: {}),
        isNull,
      );
    }
  });

  test('new pages take the paper of the notebook, or of the page beside', () {
    const grid = PatternBackground(pattern: 'grid', spacing: 12);
    const yellow = PatternBackground(pattern: 'dots', color: 0xffffff00);
    const pdf = PdfBackground(asset: 'a.pdf', page: 0, over: yellow);
    expect(paperForNewPage({}), const PatternBackground());
    expect(paperForNewPage({}, beside: yellow), yellow);
    expect(paperForNewPage({}, beside: pdf), yellow);
    final settings = withNotebookPaper({'lineHeight': 24}, grid);
    expect(settings['lineHeight'], 24);
    expect(paperForNewPage(settings), grid);
    expect(paperForNewPage(settings, beside: pdf), grid);
    expect(paperForNewPage(settings, beside: yellow), yellow.withLinesOf(grid));
    expect(notebookPaper({'paper': 'broken'}), isNull);
  });

  testWidgets('importing a PDF asks for the paper', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    final first = askImportPaper(context);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import'));
    await tester.pumpAndSettle();
    const grid = PatternBackground(
      pattern: 'grid',
      thickness: 0.2 * millimetre,
    );
    expect(await first, (paper: grid, overPdf: false, text: const TextGrid()));

    final second = askImportPaper(context);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show it over the PDF pages too'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import'));
    await tester.pumpAndSettle();
    expect((await second)!.overPdf, isTrue);

    final third = askImportPaper(context);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await third, isNull);
  });

  group('the notebook screen', () {
    late Directory folder;
    late String path;

    setUpAll(() async {
      await FileManager.init(shouldWatchRootDirectory: false);
      await stows.recentFiles.waitUntilRead();
    });

    setUp(() async {
      stows.pinSidebarOpen.value = false;
      stows.pinViewPositions.value = '{}';
      final relative =
          '/pin_paper_test_${DateTime.now().microsecondsSinceEpoch}';
      folder = Directory('${FileManager.documentsDirectory}$relative')
        ..createSync(recursive: true);
      path = '$relative/Notes.ping';
      await createNotebook(
        parent: folder,
        title: 'Notes',
        build: (_) async => (
          pages: [
            for (var i = 1; i <= 2; i++)
              PageData(id: 'pg_$i', size: PageSize.a4Portrait),
            PageData(
              id: 'pg_3',
              size: PageSize.a4Portrait,
              background: PdfBackground(asset: '${'b' * 64}.pdf', page: 0),
            ),
          ],
          settings: <String, Object?>{},
        ),
      );
    });

    tearDown(() => folder.deleteSync(recursive: true));

    Future<void> settle(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(done(), isTrue);
    }

    testWidgets('from Home: right click, text and paper', (tester) async {
      tester.view.physicalSize = const Size(900, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final selected = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 200,
                height: 300,
                child: PreviewCard(
                  filePath: path,
                  toggleSelection: (path, on) => selected.add(path),
                  selected: false,
                  isAnythingSelected: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      Future<void> menu(String choice) async {
        await tester.tap(
          find.byType(PreviewCard),
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(choice));
        await tester.pump();
      }

      await menu('Text and paper…');
      expect(selected, isEmpty);
      await settle(tester, () => find.text('Use').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Grid'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Two'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use'));
      final not = find.text('Not on the PDF');
      await settle(tester, () => not.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(not);
      // It is written in the notebook, which is closed again.
      final root = Directory('${FileManager.documentsDirectory}$path');
      final manifest = File('${root.path}/manifest.json');
      await settle(
        tester,
        () =>
            !pinNotebookStore.isOpen(root) &&
            manifest.readAsStringSync().contains('squaresPerLine'),
      );
      final json = jsonDecode(manifest.readAsStringSync()) as Json;
      final settings = json['settings']! as Json;
      expect(TextGrid.of(settings), const TextGrid(squaresPerLine: 2));
      expect(notebookPaper(settings)!.pattern, 'grid');

      // Only the size of the text: nothing is asked about the PDF, and the
      // pages keep their paper.
      Object? papersIn(Json manifest) =>
          (manifest['settings']! as Json)['paper'];
      // The name of a page's file says its content.
      Object? pagesIn(Json manifest) => manifest['pages'];
      await tester.pumpAndSettle();
      await menu('Text and paper…');
      await settle(tester, () => find.text('Use').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      tester
          .widget<DropdownButton<double>>(
            find.byKey(const ValueKey('Text size')),
          )
          .onChanged!(14);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use'));
      Json now() => jsonDecode(manifest.readAsStringSync()) as Json;
      await settle(
        tester,
        () =>
            !pinNotebookStore.isOpen(root) &&
            TextGrid.of(now()['settings']! as Json).size == 14,
      );
      expect(papersIn(now()), papersIn(json));
      expect(pagesIn(now()), pagesIn(json));

      await tester.pumpAndSettle();
      await menu('Select');
      expect(selected, [path]);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('paper: one page, the notebook, a post-it, undo', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1300, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(home: PinNotebookScreen(path: path)),
        ),
      );
      final viewport = find.byType(PinViewport);
      await settle(tester, () => viewport.evaluate().isNotEmpty);
      final view = tester.state<PinViewportState>(viewport);
      final notebook = view.widget.notebook;
      await settle(tester, () => notebook.loadedPage('pg_1') != null);
      await tester.pump();

      Future<void> shot(String name) async {
        final target = Platform.environment['PIN_SHOTS'];
        if (target == null) return;
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await render.toImage();
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          File('$target/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
        });
      }

      Offset at(Offset world) =>
          tester.getTopLeft(viewport) + view.camera.toScreen(world);
      Future<void> paperMenu(Offset global) async {
        await tester.tapAt(
          global,
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Paper…'));
        await settle(
          tester,
          () => find.byType(AlertDialog).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
      }

      PageBackground? paperOf(String id) => notebook.loadedPage(id)?.background;
      final papers = find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter is PaperPainter,
      );
      final page = view.layout.slotOf('pg_1')!.rect;
      final inPage = at(page.topCenter + const Offset(0, 100));

      expect(papers, findsNothing);
      await paperMenu(inPage);
      await tester.tap(find.text('Grid'));
      await tester.pumpAndSettle();
      await shot('paper_dialog');
      await tester.tap(find.text('Use'));
      await tester.pumpAndSettle();
      const squares = PatternBackground(
        pattern: 'grid',
        thickness: 0.2 * millimetre,
      );
      await settle(tester, () => paperOf('pg_1') == squares);
      await tester.pumpAndSettle();
      expect(papers, findsOneWidget);

      // A page added after it has the same paper.
      final added = (await tester.runAsync(
        () => addBlankPage(notebook, 'pg_1'),
      ))!;
      expect(paperOf(added), squares);

      // The whole notebook, but not its PDF; one undo step.
      await paperMenu(inPage);
      await tester.tap(find.text('Lines and margin'));
      await tester.pumpAndSettle();
      void slide(String measure, double value) => tester
          .widget<Slider>(find.byKey(ValueKey(measure)))
          .onChanged!(value);
      expect(find.byKey(const ValueKey('Distance')), findsNothing);
      slide('Thickness', 0.5);
      await tester.pump();
      slide('Margin', 30);
      await tester.pumpAndSettle();
      expect(find.text('30 mm'), findsOneWidget);
      await shot('paper_margin');
      await tester.tap(find.text('The whole notebook, new pages too'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use'));
      // It has a PDF page: asked before anything changes.
      final over = find.text('Over the PDF');
      await settle(tester, () => over.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(paperOf('pg_1'), squares);
      await tester.tap(over);
      const lines = PatternBackground(
        pattern: 'college',
        thickness: 0.5 * millimetre,
        margin: 30 * millimetre,
      );
      await settle(tester, () => paperOf('pg_1') == lines);
      expect(paperOf('pg_2'), lines);
      expect(paperOf(added), lines);
      final pdf = paperOf('pg_3')! as PdfBackground;
      expect(pdf.over, lines);
      expect(notebookPaper(notebook.outline.settings), lines);
      final last = (await tester.runAsync(
        () => addBlankPage(notebook, 'pg_3'),
      ))!;
      expect(paperOf(last), lines);
      notebook
        ..undo()
        ..undo();
      await tester.pumpAndSettle();
      expect((paperOf('pg_3')! as PdfBackground).over, isNull);
      expect(notebookPaper(notebook.outline.settings), isNull);
      expect(paperOf('pg_1'), squares);
      expect(paperOf('pg_2'), const PatternBackground());

      // Again, but not on the PDF.
      await paperMenu(inPage);
      await tester.tap(find.text('The whole notebook, new pages too'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use'));
      final notOver = find.text('Not on the PDF');
      await settle(tester, () => notOver.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(notOver);
      await settle(tester, () => paperOf('pg_2') == squares);
      expect((paperOf('pg_3')! as PdfBackground).over, isNull);

      // The size of the text: the squares and the texts follow it.
      notebook.addElements('pg_2', [
        const MarkdownElement(
          id: 'el_usual',
          layout: MarkdownLayout.flow,
          source: 'As the notebook',
        ),
        const MarkdownElement(
          id: 'el_small',
          layout: MarkdownLayout.free,
          source: 'Chosen',
          fontSize: 8,
          rect: PinRect(300, 300, 100),
        ),
      ]);
      await tester.pumpAndSettle();
      await paperMenu(inPage);
      expect(find.byKey(const ValueKey('Text size')), findsNothing);
      await tester.tap(find.text('The whole notebook, new pages too'));
      await tester.pumpAndSettle();
      tester
          .widget<DropdownButton<double>>(
            find.byKey(const ValueKey('Text size')),
          )
          .onChanged!(14);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Two'));
      await tester.pumpAndSettle();
      await shot('paper_text');
      await tester.tap(find.text('Use'));
      await settle(tester, () => notOver.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(notOver);
      const chosen = TextGrid(size: 14, squaresPerLine: 2);
      await settle(
        tester,
        () => TextGrid.of(notebook.outline.settings) == chosen,
      );
      await tester.pumpAndSettle();
      List<double> sizes() => [
        for (final element in notebook.loadedPage('pg_2')!.elements)
          (element as MarkdownElement).effectiveFontSize,
      ];
      expect(sizes(), [14, 8]);
      final painter = tester.widget<CustomPaint>(papers.first).painter;
      expect((painter! as PaperPainter).paper.spacing, closeTo(9.8, 1e-9));
      notebook.undo();
      expect(sizes(), [11, 8]);
      expect(TextGrid.of(notebook.outline.settings), const TextGrid());
      await tester.pumpAndSettle();

      // A post-it keeps its lines in another color, and its color on
      // another paper.
      final note = addPostItAt(notebook, 'pg_1', const Offset(300, 200));
      await tester.pumpAndSettle();
      final strip = at(page.topLeft + const Offset(300, 200));
      final color = (paperOf(note)! as PatternBackground).color;
      await paperMenu(strip);
      expect(find.byType(CheckboxListTile), findsNothing);
      await tester.tap(find.text('Dots'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use'));
      await settle(
        tester,
        () => (paperOf(note)! as PatternBackground).pattern == 'dots',
      );
      expect((paperOf(note)! as PatternBackground).color, color);
      await tester.pumpAndSettle();
      await tester.tapAt(
        strip,
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Light blue').last);
      await tester.pumpAndSettle();
      expect(
        paperOf(note),
        const PatternBackground(
          pattern: 'dots',
          color: 0xffb3e5fc,
          thickness: 0.5 * millimetre,
        ),
      );
      await shot('paper_page');

      await tester.pumpWidget(const SizedBox());
      var saved = false;
      unawaited(pinNotebookStore.flushAll().whenComplete(() => saved = true));
      await settle(tester, () => saved);
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
    });
  });
}
