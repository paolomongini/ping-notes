import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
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
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_view.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/import/pdf_import.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/sidebar/notebook_sidebar.dart';
import 'package:ping_notes/pin/sidebar/outline_index.dart';
import 'package:ping_notes/pin/sidebar/outline_rows.dart';
import 'package:ping_notes/pin/sidebar/page_commands.dart';
import 'package:ping_notes/pin/sidebar/pages_panel.dart';
import 'package:ping_notes/pin/sidebar/view_position.dart';
import 'package:ping_notes/pin/viewport/pin_page_view.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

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

    List<OutlineEntry> Function(String) entries(
      Map<String, List<(int, String, double)>> pages,
    ) =>
        (id) => [
          for (final (level, title, y)
              in pages[id] ?? const <(int, String, double)>[])
            (key: '$id/$title', level: level, title: title, y: y),
        ];

    const b = OutlineSource.bookmarks;
    const pdf = OutlineSource.pdf;
    const h = OutlineSource.headings;

    test('the first source decides the structure, then the second…', () {
      final outline = _outline([
        ('Cap1', 1, 100, 0),
        ('Cap1.1', 1, 200, 1),
        ('Cap2', 3, 0, 0),
      ]);
      String tree(List<OutlineSource> shown) => show(
        outlineRows(
          outline,
          shown: shown,
          headingsOf: entries({
            '1': [(1, '#prima', 10), (2, '##sotto', 50), (1, '#x', 300)],
            '2': [(2, '##y', 60), (1, '#z', 90)],
            '3': [(3, '###w', 60), (1, '#v', 90)],
          }),
          pdfEntriesOf: entries({
            '1': [(0, 'P1', 150)],
            '2': [(1, 'P1.1', 0)],
            '4': [(0, 'P2', 0)],
          }),
        ),
      );
      // The user's example: bookmark, its child, a heading.
      expect(
        tree([b, h]),
        '0#prima 1##sotto 0Cap1 1Cap1.1 2#x 3##y 2#z 0Cap2 1###w 1#v',
      );
      expect(tree([b]), '0Cap1 1Cap1.1 0Cap2');
      expect(tree([h]), '0#prima 1##sotto 0#x 1##y 0#z 1###w 0#v');
      expect(tree([pdf]), '0P1 1P1.1 0P2');
      expect(tree([]), '');
      // The default order: bookmarks, PDF, headings.
      expect(
        tree([b, pdf, h]),
        '0#prima 1##sotto 0Cap1 1P1 1Cap1.1 2#x 2P1.1 3##y 3#z '
        '0Cap2 1###w 1#v 1P2',
      );
      // The PDF dragged first: bookmarks go inside its chapters.
      expect(tree([pdf, b]), '0Cap1 0P1 1Cap1.1 1P1.1 2Cap2 0P2');
    });

    test('beside each other, the stronger source comes first', () {
      String tree(List<OutlineSource> shown) => show(
        outlineRows(
          _outline([('Cap', 1, 58, 0)]),
          shown: shown,
          headingsOf: entries({
            '1': [(1, '#x', 56)],
          }),
          pdfEntriesOf: entries({
            '1': [(0, 'P', 60)],
          }),
        ),
      );
      expect(tree([b, pdf, h]), '0Cap 1P 2#x');
      expect(tree([h, b, pdf]), '0#x 1Cap 2P');
    });

    test('the choice is read back, and anything unreadable is ignored', () {
      final read = OutlineSettings.parse(
        order: OutlineSettings.format([h, b, pdf]),
        hidden: OutlineSettings.format([b]),
      );
      expect(read.order, [h, b, pdf]);
      expect(read.shown, [h, pdf]);
      for (final bad in ['', ',', 'x,y', 'pdf,pdf,boh']) {
        final settings = OutlineSettings.parse(order: bad, hidden: 'boh');
        expect(settings.order, unorderedEquals(OutlineSource.values));
        expect(settings.hidden, isEmpty);
      }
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
      // The arrow names the parent it leads to, and only when it can move.
      String? parent(String id) => parentWhenNested(outline, id)?.id;
      expect(
        [
          for (final id in ['a', 'b', 'c', 'd']) parent(id),
        ],
        [null, 'a', null, 'b'],
      );
    });

    test('a new bookmark does not change the parent of the others', () {
      final outline = _outline([
        ('a', 1, 0, 0),
        ('b', 3, 0, 1),
        ('c', 4, 0, 0),
      ]);
      expect(levelForNew(outline, '2', 0).level, 1);
      expect(levelForNew(outline, '3', 50).level, 1);
      expect(levelForNew(outline, '4', 50).level, 0);
      expect(levelForNew(_outline([]), '1', 0).level, 0);
    });

    test('nor of one whose own parent is gone', () {
      // Shown at the margin, but its level says 1.
      final notebook = OpenNotebook(
        outline: _outline([('orphan', 3, 0, 1), ('inside', 4, 0, 2)]),
        loadPage: (id) async => throw StateError('not needed'),
      );
      final before = notebook.outline;
      final (:level, :others) = levelForNew(before, '1', 0);
      notebook.addBookmark(
        Bookmark(id: 'new', pageId: '1', title: 'new', level: level),
        levels: others,
      );
      expect(
        [
          for (final row in bookmarkTree(notebook.outline))
            (row.key, row.depth),
        ],
        [('new', 0), ('orphan', 0), ('inside', 1)],
      );
      notebook.undo();
      expect(
        [for (final b in notebook.outline.bookmarks) b.level],
        [for (final b in before.bookmarks) b.level],
      );
    });
  });

  group('dragging pages', () {
    /// Pages 1–6 in nested chapters: a(1 2 b(3 4)) c(5 6).
    OpenNotebook nested() => OpenNotebook(
      outline: NotebookOutline(
        id: 'nb',
        title: 'x',
        chapters: [
          Chapter(
            id: 'a',
            title: 'a',
            items: [
              const PageRef('1'),
              const PageRef('2'),
              Chapter(
                id: 'b',
                title: 'b',
                items: [const PageRef('3'), const PageRef('4')],
              ),
            ],
          ),
          Chapter(
            id: 'c',
            title: 'c',
            items: [const PageRef('5'), const PageRef('6')],
          ),
        ],
      ),
      loadPage: (id) async => PageData(id: id, size: PageSize.a4Portrait),
    );

    /// The order after [moved] is dropped before the page at index [gap];
    /// null if nothing moves.
    String? after(Set<String> moved, int gap) {
      final notebook = nested();
      final move = pagesDroppedAt(notebook.outline, moved, gap);
      if (move == null) return null;
      notebook.movePages(move.pageIds, move.at);
      return notebook.outline.pageIds.join();
    }

    test('one page goes where it is dropped', () {
      expect(after({'1'}, 6), '234561');
      expect(after({'6'}, 0), '612345');
      expect(after({'2'}, 4), '134256');
      expect(after({'5'}, 2), '125346');
    });

    test('a selection goes together, in reading order', () {
      expect(after({'5', '1', '3'}, 1), '135246');
      expect(after({'1', '2'}, 6), '345612');
      expect(after({'5', '6'}, 0), '561234');
    });

    test('dropping in the same place changes nothing', () {
      expect(after({'3'}, 2), isNull);
      expect(after({'3'}, 3), isNull);
      expect(after({'2', '3'}, 2), isNull);
      expect(after({'1', '2', '3', '4', '5', '6'}, 4), isNull);
    });

    test('no drop ever loses or repeats a page', () {
      final ids = ['1', '2', '3', '4', '5', '6'];
      for (var mask = 1; mask < 64; mask++) {
        final moved = {
          for (var i = 0; i < 6; i++)
            if (mask & (1 << i) != 0) ids[i],
        };
        for (var gap = 0; gap <= 6; gap++) {
          final order = after(moved, gap);
          if (order == null) continue;
          expect(order.split(''), unorderedEquals(ids));
          expect(
            order.split('').where(moved.contains),
            ids.where(moved.contains),
          );
        }
      }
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
      stows.pinSidebarPages.value = false;
      stows.pinPageThumbnailSize.value = 230;
      stows.pinViewPositions.value = '{}';
      stows.pinOutlineOrder.value = 'bookmarks,pdf,headings';
      stows.pinOutlineHidden.value = '';
      final relative =
          '/pin_sidebar_test_${DateTime.now().microsecondsSinceEpoch}';
      folder = Directory('${FileManager.documentsDirectory}$relative')
        ..createSync(recursive: true);
      path = '$relative/Quaderno.ping';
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
      await tester.tap(find.byTooltip('Sidebar'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(viewport(tester), same(before), reason: 'pages are not rebuilt');
      // A new notebook has nothing here.
      expect(inSidebar(find.text('Nothing to show')), findsOneWidget);

      Future<void> addBookmark(String name) async {
        await tester.tap(find.byTooltip('Add a bookmark here'));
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
      await tester.tap(find.byTooltip('Move under "Cap 1"'));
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
        // Its squares: the letters stand at the bottom of them.
        find
            .ancestor(
              of: find.descendant(
                of: find.byType(MarkdownView),
                matching: find.textContaining('Limiti'),
              ),
              matching: find.byType(MdSnap),
            )
            .first,
      );
      final viewTop = tester.getTopLeft(find.byType(PinViewport)).dy;
      expect((drawn.dy - viewTop) / before.camera.scale, closeTo(12, 3));
      await tester.tap(inSidebar(find.text('Cap 1.1')));
      await tester.pumpAndSettle();
      expect(before.camera.origin.dy, closeTo(top, 0.01));

      // A click on a symbol hides its lines, "Mostra tutto" brings all back.
      Finder symbol(String name) => find.byTooltip(RegExp('^$name'));
      await tester.tap(symbol('Bookmarks'));
      await tester.pumpAndSettle();
      expect(inSidebar(find.text('Cap 1')), findsNothing);
      expect(inSidebar(find.text('Limiti')), findsOneWidget);
      await tester.tap(find.byTooltip('Show all'));
      await tester.pumpAndSettle();
      expect(inSidebar(find.text('Cap 1')), findsOneWidget);

      // Dragging # to the left makes headings decide the structure.
      Future<void> drag(String name, double dx) async {
        final gesture = await tester.startGesture(
          tester.getCenter(symbol(name)),
          kind: PointerDeviceKind.mouse,
        );
        for (var i = 0; i < 10; i++) {
          await gesture.moveBy(Offset(dx / 10, 0));
          await tester.pump(const Duration(milliseconds: 20));
        }
        await gesture.up();
        await tester.pumpAndSettle();
      }

      await drag('# titles', -90);
      expect(stows.pinOutlineOrder.value, 'headings,bookmarks,pdf');
      expect(stows.pinOutlineHidden.value, '', reason: 'a drag is no click');
      expect(left('Limiti'), left('Cap 1'));
      await drag('# titles', 90);
      expect(stows.pinOutlineOrder.value, 'bookmarks,pdf,headings');
      expect(left('Limiti'), greaterThan(left('Cap 1.1')));

      // Right click, delete: its child moves out. Ctrl+Z works right after.
      await tester.tap(
        inSidebar(find.text('Cap 1')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(notebook.outline.bookmarks.single.level, 0);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(notebook.outline.bookmarks.map((b) => b.level), [0, 1]);

      // A new page goes after the one on screen, and is shown.
      await tester.tap(find.byTooltip('Add a page after this one'));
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
      await tester.tap(find.byTooltip('Sidebar'));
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

    final pdfium = File(
      p.absolute('build/linux/x64/debug/bundle/lib/libpdfium.so'),
    );
    testWidgets(
      'the outline inside a PDF appears by itself',
      (tester) async {
        useSize(tester, const Size(1100, 800));
        await tester.runAsync(() async {
          Pdfrx.pdfiumModulePath = pdfium.path;
          await pdfrxInitialize();
          await importPdf(
            pdf: File('test/pin/fixtures/outline.pdf'),
            parent: folder,
            title: 'Libro',
          );
        });
        path = path.replaceFirst('Quaderno.ping', 'Libro.ping');
        await open(tester);
        await tester.tap(find.byTooltip('Sidebar'));
        await settle(
          tester,
          () => inSidebar(find.text('Capitolo 1')).evaluate().isNotEmpty,
        );
        double left(String title) =>
            tester.getTopLeft(inSidebar(find.text(title))).dx;
        expect(left('Sezione 1.1'), greaterThan(left('Capitolo 1')));
        // A group without a destination leads where its first child does.
        expect(left('Parte'), left('Capitolo 1'));
        expect(left('Capitolo 2'), greaterThan(left('Parte')));
        // It is not the user's: nothing to edit.
        expect(inSidebar(find.byTooltip('More')), findsNothing);

        final view = viewport(tester);
        final second = view.widget.notebook.outline.pageIds.elementAt(1);
        await tester.tap(inSidebar(find.text('Sezione 1.1')));
        await tester.pumpAndSettle();
        // 200 pt from the top of page 2.
        expect(
          view.camera.origin.dy,
          closeTo(view.layout.slotOf(second)!.rect.top + 200 - 12, 1),
        );
        // A destination that gives no height is the top of its page.
        await tester.tap(inSidebar(find.text('Senza altezza')));
        await tester.pumpAndSettle();
        expect(
          view.camera.origin.dy,
          closeTo(view.layout.slotOf(second)!.rect.top - 12, 1),
        );
        expect(tester.takeException(), isNull);
        await close(tester);
      },
      skip: !pdfium.existsSync(), // needs pdfium from a Linux build
    );

    testWidgets('page thumbnails: select, drag, duplicate, delete', (
      tester,
    ) async {
      // Tall enough that dragging does not reach the edge and scroll.
      useSize(tester, const Size(1100, 1800));
      await open(tester);
      final view = viewport(tester);
      final notebook = view.widget.notebook;
      List<String> ids() => notebook.outline.pageIds.toList();
      await tester.tap(find.byTooltip('Sidebar'));
      await tester.pumpAndSettle();
      await tester.tap(inSidebar(find.text('Pages')));
      await settle(
        tester,
        () => inSidebar(find.byType(PinPageView)).evaluate().length > 2,
      );
      expect(tester.takeException(), isNull);
      expect(inSidebar(find.text('Page 1 of 6')), findsOneWidget);

      // A thumbnail, by its page.
      Finder thumb(String id) => find.descendant(
        of: find.byKey(ValueKey(id)),
        matching: find.byType(PinPageView),
      );
      Finder inList(String id) => inSidebar(thumb(id));

      await tester.tap(inList('pg_2'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(inSidebar(find.text('Page 2 of 6')), findsOneWidget);
      expect(
        view.camera.origin.dy,
        closeTo(view.layout.slotOf('pg_2')!.rect.top - 12, 1),
      );

      // Two pages with Ctrl, dragged together below the third.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(inList('pg_1'), warnIfMissed: false);
      await tester.tap(inList('pg_2'), warnIfMissed: false);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(inSidebar(find.text('2 selected')), findsOneWidget);
      double shownAt(String id) =>
          view.camera.toScreen(view.layout.slotOf(id)!.rect.topLeft).dy;
      final lookedAt = shownAt('pg_2');
      Future<void> dragTo(String from, Offset to) async {
        final start = tester.getCenter(inList(from));
        final gesture = await tester.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
        );
        for (var i = 1; i <= 10; i++) {
          await gesture.moveTo(Offset.lerp(start, to, i / 10)!);
          await tester.pump(const Duration(milliseconds: 20));
        }
        await gesture.up();
        await tester.pumpAndSettle();
      }

      final third = tester.getRect(inList('pg_3'));
      await dragTo('pg_1', third.bottomCenter - const Offset(0, 20));
      expect(ids(), ['pg_3', 'pg_1', 'pg_2', 'pg_4', 'pg_5', 'pg_6']);
      expect(
        shownAt('pg_2'),
        closeTo(lookedAt, 0.5),
        reason: 'the page being looked at stays where it is',
      );

      await tester.tap(find.byTooltip('Duplicate'));
      await settle(tester, () => ids().length == 8);
      await tester.pumpAndSettle();
      expect(ids().sublist(0, 3), ['pg_3', 'pg_1', 'pg_2']);
      expect(ids().sublist(5), ['pg_4', 'pg_5', 'pg_6']);

      // The copies are selected now: delete them, then undo.
      await tester.tap(find.byTooltip('Delete'));
      await settle(tester, () => ids().length == 6);
      await tester.pumpAndSettle();
      expect(ids(), ['pg_3', 'pg_1', 'pg_2', 'pg_4', 'pg_5', 'pg_6']);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(ids(), hasLength(8));

      // Smaller thumbnails stay in one column, so more of them are in view;
      // dragging works there too.
      final large = tester.getRect(inList(ids()[0]));
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byTooltip('Smaller thumbnails'));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      final first = tester.getRect(inList(ids()[0]));
      final second = tester.getRect(inList(ids()[1]));
      expect(first.width, lessThan(large.width));
      expect(second.center.dx, first.center.dx);
      expect(second.top, greaterThan(first.bottom));
      await dragTo('pg_1', first.topCenter + const Offset(0, 4));
      expect(ids().sublist(0, 3), ['pg_1', 'pg_3', 'pg_2']);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(ids().sublist(0, 3), ['pg_3', 'pg_1', 'pg_2']);
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byTooltip('Larger thumbnails'));
        await tester.pumpAndSettle();
      }

      // The last page is the current one once picked, even if this tall
      // window cannot scroll it to the top.
      Future<void> scrollList(double dy) async {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(find.byType(PagesPanel)),
            scrollDelta: Offset(0, dy),
          ),
        );
        await tester.pumpAndSettle();
      }

      await scrollList(10000);
      await tester.tap(inList(ids().last), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(inSidebar(find.text('Page 8 of 8')), findsOneWidget);

      // Shift selects up to the first; all of them cannot be deleted.
      await scrollList(-10000);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tap(inList(ids().first), warnIfMissed: false);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(inSidebar(find.text('8 selected')), findsOneWidget);
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      expect(ids(), hasLength(8));
      expect(find.textContaining('at least one page'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // What is saved is what is shown.
      final expected = ids();
      await close(tester);
      await open(tester);
      expect(
        viewport(tester).widget.notebook.outline.pageIds.toList(),
        expected,
      );
      await close(tester);
    });

    testWidgets('the current page is the one looked at or picked', (
      tester,
    ) async {
      stows.pinPageThumbnailSize.value = 64;
      stows.pinSidebarPages.value = true;
      useSize(tester, const Size(1100, 1800));
      await open(tester);
      final view = viewport(tester);
      List<String> ids() => view.widget.notebook.outline.pageIds.toList();
      await tester.tap(find.byTooltip('Sidebar'));
      await tester.pumpAndSettle();
      Finder thumb(String id) => inSidebar(
        find.descendant(
          of: find.byKey(ValueKey(id)),
          matching: find.byType(PinPageView),
        ),
      );
      Future<void> tap(String id, [LogicalKeyboardKey? key]) async {
        if (key != null) await tester.sendKeyDownEvent(key);
        await tester.tap(thumb(id), warnIfMissed: false);
        if (key != null) await tester.sendKeyUpEvent(key);
        await tester.pumpAndSettle();
      }

      double shownAt(String id) =>
          view.camera.toScreen(view.layout.slotOf(id)!.rect.topLeft).dy;

      // A page picked while the pages still coast is shown where it should.
      await tester.fling(find.byType(PinViewport), const Offset(0, -300), 2000);
      await tester.pump(const Duration(milliseconds: 100));
      final coasting = view.camera.origin.dy;
      await tester.pump(const Duration(milliseconds: 50));
      expect(view.camera.origin.dy, greaterThan(coasting));
      await tap('pg_2');
      expect(
        view.camera.origin.dy,
        closeTo(view.layout.slotOf('pg_2')!.rect.top - 12, 1),
      );

      // Moved to the end and back with undo: the view stays at the end, so
      // the page that left is not the current one any more.
      await tap('pg_1');
      final start = tester.getCenter(thumb('pg_1'));
      final end = tester.getRect(thumb('pg_6')).bottomCenter;
      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 1; i <= 10; i++) {
        await gesture.moveTo(Offset.lerp(start, end, i / 10)!);
        await tester.pump(const Duration(milliseconds: 20));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(ids().last, 'pg_1');
      expect(inSidebar(find.text('Page 6 of 6')), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(ids().first, 'pg_1');
      expect(inSidebar(find.text('Page 1 of 6')), findsNothing);

      // Deleting a page above keeps the picked one, and the view on it.
      await tap('pg_6');
      expect(inSidebar(find.text('Page 6 of 6')), findsOneWidget);
      final lookedAt = shownAt('pg_6');
      await tap('pg_2', LogicalKeyboardKey.controlLeft);
      await tester.tap(find.byTooltip('Delete'));
      await settle(tester, () => ids().length == 5);
      await tester.pumpAndSettle();
      expect(shownAt('pg_6'), closeTo(lookedAt, 0.5));
      expect(inSidebar(find.text('Page 5 of 5')), findsOneWidget);

      // Shift+click works after the last page clicked was deleted.
      await tap('pg_3');
      await tester.tap(find.byTooltip('Delete'));
      await settle(tester, () => ids().length == 4);
      await tester.pumpAndSettle();
      await tap('pg_6', LogicalKeyboardKey.shiftLeft);
      expect(inSidebar(find.textContaining('selected')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('on a narrow screen it opens over the pages', (tester) async {
      useSize(tester, const Size(400, 800));
      await open(tester);
      expect(find.byType(NotebookSidebar), findsNothing);
      await tester.tap(find.byTooltip('Sidebar'));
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
