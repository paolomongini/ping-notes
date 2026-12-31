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
import 'package:saber/pin/import/new_notebook.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/sidebar/notebook_sidebar.dart';
import 'package:saber/pin/sidebar/outline_rows.dart';
import 'package:saber/pin/sidebar/view_position.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';
import 'package:saber/pin/viewport/viewport_camera.dart';

import '../utils/test_mock_channel_handlers.dart';

NotebookOutline _outline() => NotebookOutline(
  id: 'nb',
  title: 'Analisi',
  chapters: [
    Chapter(
      id: 'a',
      title: 'A',
      items: [
        const PageRef('1'),
        Chapter(id: 'b', title: 'B', items: [const PageRef('2')]),
        const PageRef('3'),
        Chapter(id: 'c', title: 'C'),
      ],
    ),
    Chapter(id: 'd', title: 'D', items: [const PageRef('4')]),
  ],
  bookmarks: [
    const Bookmark(id: 'late', pageId: '2', title: 'dopo', y: 500),
    const Bookmark(id: 'early', pageId: '2', title: 'prima', y: 10),
    const Bookmark(id: 'last', pageId: '4', title: 'ultimo'),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  group('outline rows', () {
    List<String> show(List<OutlineRow> rows) => [
      for (final row in rows)
        switch (row) {
          ChapterRow() => '${row.depth}${row.chapter.id}@${row.firstPage}',
          BookmarkRow() => '${row.depth}*${row.bookmark.id}@${row.page}',
        },
    ];

    test('reading order, with page numbers and bookmarks at their place', () {
      expect(show(outlineRows(_outline())), [
        '0a@1',
        '1b@2',
        '2*early@2',
        '2*late@2',
        '1c@null',
        '0d@4',
        '1*last@4',
      ]);
    });

    test('collapsing hides what is inside but not the page numbers', () {
      expect(show(outlineRows(_outline(), collapsed: {'a'})), [
        '0a@1',
        '0d@4',
        '1*last@4',
      ]);
    });

    test('only bookmarks, also from collapsed chapters', () {
      expect(
        show(outlineRows(_outline(), collapsed: {'a'}, onlyBookmarks: true)),
        ['0*early@2', '0*late@2', '0*last@4'],
      );
    });

    test('chapter moves lead to the expected structure', () {
      String after(String id, ChapterMove move) {
        final notebook = OpenNotebook(
          outline: _outline(),
          loadPage: (id) async => PageData(id: id, size: PageSize.a4Portrait),
        );
        final target = chapterMoveTarget(notebook.outline, id, move);
        if (target == null) return 'no';
        notebook.moveChapter(id, target);
        String text(ChapterItem item) => switch (item) {
          PageRef(:final pageId) => pageId,
          Chapter() => '${item.id}(${item.items.map(text).join(' ')})',
        };
        return notebook.outline.chapters.map(text).join(' ');
      }

      expect(after('c', ChapterMove.up), 'a(1 c() b(2) 3) d(4)');
      expect(after('b', ChapterMove.down), 'a(1 3 c() b(2)) d(4)');
      expect(after('d', ChapterMove.up), 'd(4) a(1 b(2) 3 c())');
      expect(after('d', ChapterMove.into), 'a(1 b(2) 3 c() d(4))');
      expect(after('b', ChapterMove.out), 'a(1 3 c()) b(2) d(4)');
      expect(after('a', ChapterMove.up), 'no');
      expect(after('d', ChapterMove.down), 'no');
      expect(after('b', ChapterMove.into), 'no');
      expect(after('d', ChapterMove.out), 'no');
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

    Future<void> add(WidgetTester tester, String entry, {String? name}) async {
      await tester.tap(find.byTooltip('Aggiungi'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
      if (name != null) {
        await tester.enterText(find.byType(TextField), name);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
      }
    }

    void useSize(WidgetTester tester, Size size) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('chapters, bookmarks and pages from the sidebar', (
      tester,
    ) async {
      useSize(tester, const Size(1100, 800));
      await open(tester);
      final before = viewport(tester);
      await tester.tap(find.byTooltip('Barra laterale'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(viewport(tester), same(before), reason: 'pages are not rebuilt');
      expect(inSidebar(find.text('Quaderno')), findsOneWidget);

      final notebook = before.widget.notebook;
      // A chapter from the fourth page; the first page cannot start one.
      await add(tester, 'Capitolo da questa pagina');
      expect(find.textContaining('è già l\'inizio'), findsOneWidget);
      before.showPage('pg_4');
      await tester.pump();
      await add(tester, 'Capitolo da questa pagina', name: 'Derivate');
      expect(notebook.outline.chapters, hasLength(2));
      expect(notebook.outline.chapters.last.pageIds, ['pg_4', 'pg_5', 'pg_6']);

      // A bookmark in the middle of page 5 brings back exactly there.
      before.showPage('pg_5', y: 200);
      await tester.pump();
      await add(tester, 'Segnalibro qui', name: 'Teorema');
      final top = before.camera.origin.dy;
      await tester.tap(inSidebar(find.text('Quaderno')));
      await tester.pumpAndSettle();
      expect(before.camera.origin.dy, lessThan(100));
      await tester.tap(inSidebar(find.text('Teorema')));
      await tester.pumpAndSettle();
      expect(before.camera.origin.dy, closeTo(top, 0.01));

      // A new page goes after the one on screen, and is shown.
      await tester.tap(find.byTooltip('Aggiungi'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pagina dopo questa'));
      await settle(tester, () => notebook.outline.pageIds.length == 7);
      await tester.pumpAndSettle();
      final ids = notebook.outline.pageIds.toList();
      expect(ids.sublist(0, 5), ['pg_1', 'pg_2', 'pg_3', 'pg_4', 'pg_5']);
      expect(ids.last, 'pg_6');
      expect(
        before.camera.origin.dy,
        closeTo(before.layout.slotOf(ids[5])!.rect.top - 12, 1),
      );

      // Right click: delete the chapter, keep its pages.
      await tester.tap(
        inSidebar(find.text('Derivate')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Elimina'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tieni le pagine'));
      await tester.pumpAndSettle();
      expect(notebook.outline.chapters, hasLength(1));
      expect(notebook.outline.pageIds, ids);

      // Ctrl+Z works right after using the sidebar.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(inSidebar(find.text('Derivate')), findsOneWidget);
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
      await tester.tap(inSidebar(find.text('Quaderno')));
      await tester.pumpAndSettle();
      expect(find.byType(NotebookSidebar), findsNothing);
      expect(stows.pinSidebarOpen.value, isFalse);
      await close(tester);
    });
  });
}
