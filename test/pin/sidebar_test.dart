import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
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
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/sidebar/heading_index.dart';
import 'package:saber/pin/sidebar/notebook_sidebar.dart';
import 'package:saber/pin/sidebar/outline_rows.dart';
import 'package:saber/pin/sidebar/view_position.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';
import 'package:saber/pin/viewport/viewport_camera.dart';

import '../utils/test_mock_channel_handlers.dart';

/// Pages 1–4 in one chapter, with [bookmarks] as (id, page, y, level).
NotebookOutline _outline(List<(String, int, double, int)> bookmarks) =>
    NotebookOutline(
      id: 'nb',
      title: 'Analisi',
      chapters: [
        Chapter(
          id: 'ch',
          title: 'Analisi',
          items: [for (var i = 1; i <= 4; i++) PageRef('$i')],
        ),
      ],
      bookmarks: [
        for (final (id, page, y, level) in bookmarks)
          Bookmark(id: id, pageId: '$page', title: id, y: y, level: level),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  group('outline rows', () {
    /// Each row as its depth and name.
    String show(Iterable<OutlineRow> rows) =>
        rows.map((row) => '${row.depth}${row.title}').join(' ');

    List<PageHeading> Function(String) headings(
      Map<String, List<(int, String, double)>> pages,
    ) =>
        (id) => [
          for (final (level, title, y)
              in pages[id] ?? const <(int, String, double)>[])
            (key: '$id/$title', level: level, title: title, y: y),
        ];

    test('bookmarks decide the structure, headings go under them', () {
      final outline = _outline([
        ('Cap1', 1, 100, 0),
        ('Cap1.1', 1, 200, 1),
        ('Cap2', 3, 0, 0),
      ]);
      final found = headings({
        '1': [(1, '#prima', 10), (2, '##sotto', 50), (1, '#x', 300)],
        '2': [(2, '##y', 60), (1, '#z', 90)],
        '3': [(3, '###w', 60), (1, '#v', 90)],
      });
      expect(
        show(outlineRows(outline, found)),
        '0#prima 1##sotto 0Cap1 1Cap1.1 2#x 3##y 2#z 0Cap2 1###w 1#v',
      );
      expect(
        show(outlineRows(outline, found, filter: OutlineFilter.bookmarks)),
        '0Cap1 1Cap1.1 0Cap2',
      );
      expect(
        show(outlineRows(outline, found, filter: OutlineFilter.headings)),
        '0#prima 1##sotto 0#x 1##y 0#z 1###w 0#v',
      );
    });

    test('a bookmark put at a heading comes before it', () {
      final rows = outlineRows(
        _outline([('Cap', 1, 58, 0)]),
        headings({
          '1': [(1, '#x', 56)],
        }),
      );
      expect(show(rows), '0Cap 1#x');
    });

    test('levels never leave a gap, whatever is in the file', () {
      final outline = _outline([
        ('a', 1, 0, 5),
        ('b', 1, 10, 9),
        ('d', 4, 0, 1),
        ('c', 2, 0, 7),
      ]);
      expect(show(bookmarkTree(outline)), '0a 1b 2c 1d');
    });

    test('collapsing hides only what is inside', () {
      final rows = bookmarkTree(
        _outline([('a', 1, 0, 0), ('b', 2, 0, 1), ('c', 3, 0, 0)]),
      );
      final visible = visibleRows(rows, {'a', 'c'});
      expect(show(visible.map((r) => r.row)), '0a 0c');
      expect(visible.map((r) => r.parent), [true, false]);
    });

    test('nesting a bookmark takes what is inside it along', () {
      final outline = _outline([
        ('a', 1, 0, 0),
        ('b', 2, 0, 0),
        ('c', 3, 0, 1),
        ('d', 4, 0, 0),
      ]);
      expect(shiftedLevels(outline, 'b', 1), {'b': 1, 'c': 2});
      expect(shiftedLevels(outline, 'c', -1), {'c': 0});
      expect(shiftedLevels(outline, 'a', 1), isNull, reason: 'nothing before');
      expect(shiftedLevels(outline, 'a', -1), isNull);
      expect(shiftedLevels(outline, 'c', 1), isNull, reason: 'already a child');
      expect(levelsWithout(outline, 'b'), {'c': 0});
    });

    test('a new bookmark does not change the parent of the others', () {
      final outline = _outline([
        ('a', 1, 0, 0),
        ('b', 3, 0, 1),
        ('c', 4, 0, 0),
      ]);
      expect(levelForNew(outline, '2', 0), 1);
      expect(levelForNew(outline, '3', 50), 1);
      expect(levelForNew(outline, '4', 50), 0);
      expect(levelForNew(_outline([]), '1', 0), 0);
    });
  });

  group('remembered position', () {
    const position = ViewPosition(pageId: 'p', x: -3, y: 120.5, zoom: 1.5);

    setUp(() => stows.pinViewPositions.value = '{}');

    test('comes back as it was saved', () {
      position.save('nb');
      final read = ViewPosition.read('nb')!;
      expect((read.pageId, read.x, read.y, read.zoom), ('p', -3, 120.5, 1.5));
      expect(ViewPosition.read('other'), isNull);
    });

    test('damaged data is ignored, and can be saved over', () {
      for (final bad in [
        '',
        'x',
        '[]',
        '{"nb": 3}',
        '{"nb": ["p", 1]}',
        '{"nb": [null, 1, 1, 1]}',
        '{"nb": ["p", 1, 1, 0]}',
      ]) {
        stows.pinViewPositions.value = bad;
        expect(ViewPosition.read('nb'), isNull, reason: bad);
        position.save('nb');
        expect(ViewPosition.read('nb')?.pageId, 'p', reason: bad);
      }
    });

    test('the notebooks not opened for longest are forgotten', () {
      for (var i = 0; i < ViewPosition.maxRemembered; i++) {
        position.save('nb$i');
      }
      position
        ..save('nb0')
        ..save('new');
      expect(ViewPosition.read('nb0'), isNotNull);
      expect(ViewPosition.read('nb1'), isNull);
      expect(ViewPosition.read('new'), isNotNull);
    });
  });

  test('a fitted width stays fitted when the view is resized', () {
    const content = Rect.fromLTWH(0, 0, 600, 5000);
    final camera = ViewportCamera()
      ..configure(const Size(1200, 800), content)
      ..jumpTo(1000);
    expect(camera.scale, 2);
    camera.configure(const Size(900, 800), content);
    expect((camera.scale, camera.origin.dy), (1.5, 1000));
    // A zoom chosen by the user is kept.
    camera.zoomAt(Offset.zero, 2);
    camera.configure(const Size(1200, 800), content);
    expect(camera.scale, 3);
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
      stows.pinSidebarWidth.value = 280;
      stows.pinViewPositions.value = '{}';
      final relative =
          '/pin_sidebar_test_${DateTime.now().microsecondsSinceEpoch}';
      folder = Directory('${FileManager.documentsDirectory}$relative')
        ..createSync(recursive: true);
      path = '$relative/Quaderno.pin';
      await createNotebook(
        parent: folder,
        title: 'Quaderno',
        build: (_) async => (
          pages: [
            for (var i = 1; i <= 6; i++)
              PageData(id: 'pg_$i', size: PageSize.a4Portrait),
          ],
          settings: <String, Object?>{},
        ),
      );
    });

    tearDown(() => folder.deleteSync(recursive: true));

    /// Lets real file reads finish until [done].
    Future<void> settle(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(done(), isTrue);
    }

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(home: PinNotebookScreen(path: path)));
      await settle(
        tester,
        () => find.byType(PinViewport).evaluate().isNotEmpty,
      );
      await tester.pump();
      await tester.pump();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      // An autosave may have started in the test's fake time: keep both it
      // and the real file writes going until all is saved.
      var saved = false;
      unawaited(pinNotebookStore.flushAll().whenComplete(() => saved = true));
      await settle(tester, () => saved);
      await tester.pump(const Duration(seconds: 5));
    }

    PinViewportState viewport(WidgetTester tester) =>
        tester.state<PinViewportState>(find.byType(PinViewport));

    Finder inSidebar(Finder finder) =>
        find.descendant(of: find.byType(NotebookSidebar), matching: finder);

    void useSize(WidgetTester tester, Size size) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('bookmarks and headings from the sidebar', (tester) async {
      useSize(tester, const Size(1100, 800));
      await open(tester);
      final before = viewport(tester);
      final notebook = before.widget.notebook;
      await tester.tap(find.byTooltip('Barra laterale'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(viewport(tester), same(before), reason: 'pages are not rebuilt');
      // A new notebook has nothing here.
      expect(
        inSidebar(find.text('Nessun segnalibro e nessun titolo #')),
        findsOneWidget,
      );

      Future<void> addBookmark(String name) async {
        await tester.tap(find.byTooltip('Aggiungi segnalibro qui'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), name);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
      }

      await addBookmark('Cap 1');
      before.showPage('pg_2', y: 200);
      await tester.pump();
      final top = before.camera.origin.dy;
      await addBookmark('Cap 1.1');
      expect(notebook.outline.bookmarks.map((b) => b.level), [0, 0]);

      // The arrows under the mouse make it a child.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(inSidebar(find.text('Cap 1.1'))));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Rendi figlio del precedente'));
      await tester.pumpAndSettle();
      expect(notebook.outline.bookmarks.map((b) => b.level), [0, 1]);
      await mouse.removePointer();

      // Headings written on a page appear by themselves, under it.
      const source = 'riga\n\n# Limiti\n\ntesto\n\n## Notevoli';
      await tester.runAsync(() => notebook.page('pg_4'));
      notebook.addElements('pg_4', [
        const MarkdownElement(
          id: 'el_text',
          layout: MarkdownLayout.flow,
          source: source,
        ),
      ]);
      await settle(
        tester,
        () => inSidebar(find.text('Notevoli')).evaluate().isNotEmpty,
      );
      double left(String title) =>
          tester.getTopLeft(inSidebar(find.text(title))).dx;
      expect(left('Cap 1'), lessThan(left('Cap 1.1')));
      expect(left('Cap 1.1'), lessThan(left('Limiti')));
      expect(left('Limiti'), lessThan(left('Notevoli')));

      // A click goes to the heading: where it is really drawn.
      await tester.tap(inSidebar(find.text('Limiti')));
      await tester.pumpAndSettle();
      final drawn = tester.getTopLeft(
        find.descendant(
          of: find.byType(MarkdownView),
          matching: find.textContaining('Limiti'),
        ),
      );
      final viewTop = tester.getTopLeft(find.byType(PinViewport)).dy;
      expect((drawn.dy - viewTop) / before.camera.scale, closeTo(12, 3));
      await tester.tap(inSidebar(find.text('Cap 1.1')));
      await tester.pumpAndSettle();
      expect(before.camera.origin.dy, closeTo(top, 0.01));

      // Only one kind.
      await tester.tap(find.byTooltip('Solo titoli #'));
      await tester.pumpAndSettle();
      expect(inSidebar(find.text('Cap 1')), findsNothing);
      expect(inSidebar(find.text('Limiti')), findsOneWidget);
      await tester.tap(find.byTooltip('Solo segnalibri'));
      await tester.pumpAndSettle();
      expect(inSidebar(find.text('Cap 1')), findsOneWidget);
      expect(inSidebar(find.text('Limiti')), findsNothing);

      // Right click, delete: its child moves out. Ctrl+Z works right after.
      await tester.tap(
        inSidebar(find.text('Cap 1')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Elimina'));
      await tester.pumpAndSettle();
      expect(notebook.outline.bookmarks.single.level, 0);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(notebook.outline.bookmarks.map((b) => b.level), [0, 1]);

      // A new page goes after the one on screen, and is shown.
      await tester.tap(find.byTooltip('Aggiungi pagina dopo questa'));
      await settle(tester, () => notebook.outline.pageIds.length == 7);
      await tester.pumpAndSettle();
      final ids = notebook.outline.pageIds.toList();
      expect(ids.indexOf('pg_2'), 1);
      expect(ids.indexOf('pg_3'), 3);
      expect(
        before.camera.origin.dy,
        closeTo(before.layout.slotOf(ids[2])!.rect.top - 12, 1),
      );
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('reopens where it was left, sidebar included', (tester) async {
      useSize(tester, const Size(1100, 800));
      await open(tester);
      await tester.tap(find.byTooltip('Barra laterale'));
      await tester.pumpAndSettle();
      viewport(tester)
        ..camera.zoomAt(Offset.zero, 1.5)
        ..showPage('pg_4', y: 300);
      await tester.pump();
      final origin = viewport(tester).camera.origin;
      final scale = viewport(tester).camera.scale;
      await close(tester);

      await open(tester);
      expect(find.byType(NotebookSidebar), findsOneWidget);
      expect(viewport(tester).camera.scale, closeTo(scale, 0.001));
      expect(viewport(tester).camera.origin.dy, closeTo(origin.dy, 0.1));
      await close(tester);
    });

    testWidgets('on a narrow screen it opens over the pages', (tester) async {
      useSize(tester, const Size(400, 800));
      await open(tester);
      expect(find.byType(NotebookSidebar), findsNothing);
      await tester.tap(find.byTooltip('Barra laterale'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(PinViewport)).width, 400);
      // Picking a place closes it.
      viewport(tester).widget.notebook.addBookmark(
        const Bookmark(id: 'bm', pageId: 'pg_3', title: 'Lemma'),
      );
      await tester.pumpAndSettle();
      await tester.tap(inSidebar(find.text('Lemma')));
      await tester.pumpAndSettle();
      expect(find.byType(NotebookSidebar), findsNothing);
      expect(stows.pinSidebarOpen.value, isFalse);
      await close(tester);
    });
  });
}
