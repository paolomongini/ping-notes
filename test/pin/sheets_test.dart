import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/sidebar/pages_panel.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pin_page_view.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

import '../utils/test_mock_channel_handlers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  test('sheets never cover each other or the pages, whatever is open', () {
    final random = Random(3);
    for (var i = 0; i < 400; i++) {
      final sizes = <String, PageSize>{};
      final attachments = <String, List<Attachment>>{};
      var next = 0;
      void hang(String mother, SheetSide side, int depth) {
        var room = sizes[mother]!.height;
        final children = attachments[mother] ??= [];
        while (random.nextInt(3) > 0 && room > 60) {
          final id = 's${next++}';
          final height = 40 + random.nextDouble() * (room - 40);
          sizes[id] = PageSize(60 + random.nextDouble() * 500, height);
          room -= height + ContinuousLayout.sheetGap;
          children.add(Attachment(pageId: id, side: side));
          if (depth < 3) hang(id, side, depth + 1);
        }
      }

      final pages = [
        for (var p = 0; p < 4; p++)
          (
            id: 'p$p',
            size: sizes['p$p'] = PageSize(
              300 + random.nextDouble() * 500,
              300 + random.nextDouble() * 700,
            ),
          ),
      ];
      for (final page in pages) {
        for (final side in SheetSide.values) {
          hang(page.id, side, 0);
        }
      }
      final open = {
        for (final id in sizes.keys)
          if (random.nextBool()) id,
      };
      ContinuousLayout layoutWith(Set<String> open) => ContinuousLayout(
        pages,
        attachments: attachments,
        sizeOf: (id) => sizes[id]!,
        isOpen: open.contains,
      );
      final layout = layoutWith(open), closed = layoutWith(const {});
      final everything = layout.bounds.inflate(1);
      final slots = layout.visible(everything);
      final strips = layout.visibleStrips(everything);
      final rects = [
        for (final slot in slots) slot.rect,
        for (final strip in strips) strip.rect,
      ];
      for (final (a, rect) in rects.indexed) {
        expect(everything.contains(rect.topLeft), isTrue);
        expect(everything.contains(rect.bottomRight), isTrue);
        for (final other in rects.skip(a + 1)) {
          expect(rect.deflate(0.001).overlaps(other), isFalse);
        }
      }
      for (final slot in slots) {
        expect(layout.nearest(slot.rect.center)!.pageId, slot.pageId);
        expect(layout.slotOf(slot.pageId), same(slot));
      }
      // Opening moves neither the pages nor the strips beside them, and
      // closed sheets take no extra room.
      expect(closed.bounds, closed.column.expandToInclude(closed.bounds));
      expect(closed.bounds.width, closed.column.width);
      for (final page in pages) {
        expect(layout.slotOf(page.id)!.rect, closed.slotOf(page.id)!.rect);
      }
      for (final strip in closed.visibleStrips(everything)) {
        expect(layout.stripOf(strip.pageId)!.rect, strip.rect);
      }
    }
  });

  test('fitted with a sheet open, fitted again when it is closed', () {
    const pages = Rect.fromLTWH(0, 0, 600, 5000);
    const withSheet = Rect.fromLTWH(0, 0, 900, 5000);
    const view = Size(1200, 800);
    final camera = ViewportCamera()..configure(view, pages);
    camera.configure(view, withSheet, column: pages);
    expect(camera.scale, 2, reason: 'opening does not zoom');
    camera.fitWidth();
    expect(camera.scale, closeTo(4 / 3, 1e-9));
    expect(camera.relativeZoom, 1, reason: 'it reopens fitted');
    camera.configure(const Size(900, 800), withSheet, column: pages);
    expect(camera.scale, 1);
    camera.configure(const Size(900, 800), pages, column: pages);
    expect(camera.scale, 1.5);
    // A zoom chosen by the user is kept.
    camera
      ..configure(view, withSheet, column: pages)
      ..zoomAt(Offset.zero, 1.1);
    final chosen = camera.scale;
    camera.configure(view, pages, column: pages);
    expect(camera.scale, chosen);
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
      stows.pinSidebarPages.value = false;
      stows.pinViewPositions.value = '{}';
      final relative =
          '/pin_sheets_test_${DateTime.now().microsecondsSinceEpoch}';
      folder = Directory('${FileManager.documentsDirectory}$relative')
        ..createSync(recursive: true);
      path = '$relative/Quaderno.ping';
      await createNotebook(
        parent: folder,
        title: 'Quaderno',
        build: (_) async => (
          pages: [
            for (var i = 1; i <= 3; i++)
              PageData(id: 'pg_$i', size: PageSize.a4Portrait),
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

    final boundary = GlobalKey();

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(home: PinNotebookScreen(path: path)),
        ),
      );
      await settle(
        tester,
        () => find.byType(PinViewport).evaluate().isNotEmpty,
      );
      await settle(
        tester,
        () =>
            tester
                .state<PinViewportState>(find.byType(PinViewport))
                .widget
                .notebook
                .loadedPage('pg_1') !=
            null,
      );
      await tester.pump();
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

    testWidgets('sheets: add, open, close, resize, draw, delete', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1300, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      final notebook = view.widget.notebook;
      final origin = tester.getTopLeft(find.byType(PinViewport));
      // Room at both sides of the page.
      view.camera.zoomAt(const Offset(650, 0), 0.32);
      await tester.pumpAndSettle();

      Offset at(Offset world) => origin + view.camera.toScreen(world);
      Rect rectOf(String id) => view.layout.slotOf(id)!.rect;
      Rect stripOf(String id) => view.layout.stripOf(id)!.rect;
      List<String> sheetsOf(String id, SheetSide side) => [
        for (final sheet in notebook.outline.sheetsOf(id, side)) sheet.pageId,
      ];
      Future<void> menu(Offset global, String choice) async {
        await tester.tapAt(
          global,
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(choice));
        await tester.pumpAndSettle();
      }

      // Two at the right, one below the other; the second takes what is left.
      final page = rectOf('pg_1');
      final pageOnScreen = at(page.topLeft);
      await menu(at(page.center), 'Attach a sheet on the right');
      final a = sheetsOf('pg_1', SheetSide.right).single;
      expect(rectOf(a).left, stripOf(a).right);
      expect(at(page.topLeft), pageOnScreen, reason: 'the page stays there');
      await menu(at(page.center), 'Attach a sheet on the right');
      final b = sheetsOf('pg_1', SheetSide.right).last;
      expect(rectOf(b).bottom, closeTo(page.bottom, 0.01));
      // No more room at the right, but there is at the left.
      await tester.tapAt(
        at(page.center),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Attach a sheet on the right (no room)'),
        findsOneWidget,
      );
      await tester.tap(find.text('Attach a sheet on the left'));
      await tester.pumpAndSettle();
      final left = sheetsOf('pg_1', SheetSide.left).single;
      expect(rectOf(left).right, stripOf(left).left);

      // One more at the side of a sheet.
      await menu(at(rectOf(a).center), 'Attach another sheet at the side');
      final nested = sheetsOf(a, SheetSide.right).single;
      expect(rectOf(nested).left, greaterThan(rectOf(a).right));

      // Drawing on a sheet stays on the sheet, even past its edge.
      await tester.runAsync(() => notebook.page(a));
      final stroke = await tester.startGesture(
        at(rectOf(a).center),
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 30; i++) {
        await stroke.moveBy(const Offset(-8, 2));
        await tester.pump(const Duration(milliseconds: 8));
      }
      await stroke.up();
      await tester.pumpAndSettle();
      expect(
        notebook.loadedPage(a)!.elements.whereType<StrokeElement>(),
        hasLength(1),
      );
      expect(notebook.loadedPage('pg_1')!.elements, isEmpty);
      notebook.addElements(b, [
        const MarkdownElement(
          id: 'el_text',
          layout: MarkdownLayout.flow,
          source: '# Lemma di Zorn\n\nOgni **catena** ha un maggiorante.',
        ),
      ]);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await shot(tester, 'aperti');

      // Closing one leaves a strip as tall as it was; nothing else moves.
      final bBefore = rectOf(b), aStrip = stripOf(a);
      await tester.tapAt(at(aStrip.center));
      await tester.pumpAndSettle();
      expect(view.layout.slotOf(a), isNull);
      expect(view.layout.slotOf(nested), isNull, reason: 'hidden with it');
      expect(stripOf(a), aStrip);
      expect(rectOf(b), bBefore);
      expect(rectOf('pg_1'), page);
      await tester.tapAt(at(stripOf(b).center));
      await tester.pumpAndSettle();
      expect(find.text('Lemma di Zorn'), findsOneWidget);
      await shot(tester, 'chiusi');
      await tester.tapAt(at(stripOf(a).center));
      await tester.pumpAndSettle();
      expect(view.layout.slotOf(nested), isNotNull, reason: 'as it was');

      // The corner resizes, up to the room there is and what is inside.
      Future<void> resize(String id, Offset by) async {
        final gesture = await tester.startGesture(
          at(rectOf(id).bottomRight - const Offset(5, 5)),
          kind: PointerDeviceKind.mouse,
        );
        for (var i = 0; i < 10; i++) {
          await gesture.moveBy(by / 10);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pumpAndSettle();
      }

      final wide = rectOf(a).size;
      await resize(a, const Offset(60, 400));
      expect(rectOf(a).width, greaterThan(wide.width + 50));
      expect(rectOf(a).height, closeTo(wide.height, 0.01), reason: 'no room');
      expect(notebook.pageSize(a).width, closeTo(rectOf(a).width, 0.01));
      notebook.undo();
      await tester.pumpAndSettle();
      expect(
        rectOf(a).width,
        closeTo(wide.width, 0.01),
        reason: 'one undo step',
      );
      await resize(nested, const Offset(0, -80));
      expect(rectOf(nested).height, lessThan(wide.height));
      await resize(a, const Offset(0, -400));
      expect(rectOf(a).height, closeTo(rectOf(nested).height, 0.01));

      // Deleted with its own sheets, and back with undo.
      await menu(at(stripOf(a).center), 'Delete the sheet');
      await settle(tester, () => !notebook.outline.containsPage(a));
      await tester.pumpAndSettle();
      expect(notebook.outline.containsPage(nested), isFalse);
      notebook.undo();
      await tester.pumpAndSettle();
      expect(sheetsOf(a, SheetSide.right), [nested]);
      expect(tester.takeException(), isNull);

      // All there after reopening, closed.
      final before = notebook.outline.toJson();
      await close(tester);
      await open(tester);
      final again = tester.state<PinViewportState>(find.byType(PinViewport));
      final Json after = again.widget.notebook.outline.toJson();
      expect(after, before);
      expect(again.layout.slotOf(a), isNull);
      expect(again.layout.stripOf(a), isNotNull);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('a search opens the sheets it finds; thumbnails show them', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1300, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      stows.pinSidebarOpen.value = true;
      stows.pinSidebarPages.value = true;
      stows.pinPageThumbnailSize.value = 120;
      await open(tester);
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      final notebook = view.widget.notebook;
      PageData sheet(String id, String text) => PageData(
        id: id,
        size: const PageSize(250, 200),
        elements: [
          MarkdownElement(
            id: 'el_$id',
            layout: MarkdownLayout.flow,
            source: text,
          ),
        ],
      );
      notebook
        ..addSheet('pg_3', SheetSide.right, sheet('pg_a', 'vuoto'))
        ..addSheet('pg_a', SheetSide.right, sheet('pg_b', 'Lemma di Zorn'))
        ..addSheet('pg_1', SheetSide.left, sheet('pg_c', 'altro lemma'));
      await tester.pumpAndSettle();
      await shot(tester, 'miniature');

      // The strip is beside its page, as tall in proportion.
      Rect ofThumbnail(Key key) => tester.getRect(
        find.descendant(of: find.byType(PagesPanel), matching: find.byKey(key)),
      );
      final page = tester.getRect(
        find
            .descendant(
              of: find.byKey(const ValueKey('pg_3')),
              matching: find.byType(PinPageView),
            )
            .first,
      );
      final strip = ofThumbnail(const ValueKey(('sheet', 'pg_a')));
      expect(strip.left, greaterThanOrEqualTo(page.right));
      expect(strip.top, closeTo(page.top, 0.5));
      expect(
        strip.height / page.height,
        closeTo(200 / PageSize.a4Portrait.height, 0.01),
      );
      expect(
        ofThumbnail(const ValueKey(('sheet', 'pg_c'))).right,
        lessThan(page.left),
      );

      // Closed, and one inside the other: found, opened and in view.
      await tester.tap(find.byTooltip('Search (Ctrl+F)'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'zorn');
      await settle(tester, () => view.layout.slotOf('pg_b') != null);
      await tester.pumpAndSettle();
      final found = view.layout.slotOf('pg_b')!.rect;
      final visible = view.camera.visibleWorld.inflate(0.01);
      expect(visible.contains(found.topLeft), isTrue);
      expect(visible.right, greaterThanOrEqualTo(found.right));
      expect(view.layout.slotOf('pg_c'), isNull, reason: 'nothing found there');

      // From the page on screen; the next result goes round to page 1.
      await tester.enterText(find.byType(TextField).first, 'lemma');
      await settle(
        tester,
        () => find
            .textContaining(RegExp(r'^\d \S+ 2$|^\d/2$'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.byTooltip('Next (Enter)'));
      await settle(tester, () => view.layout.slotOf('pg_c') != null);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('a result picked on a sheet opens it', (tester) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      tester
          .state<PinViewportState>(find.byType(PinViewport))
          .widget
          .notebook
          .addSheet(
            'pg_3',
            SheetSide.right,
            PageData(id: 'pg_s', size: const PageSize(250, 200)),
          );
      await close(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: PinNotebookScreen(path: path, initialPageId: 'pg_s'),
        ),
      );
      await settle(
        tester,
        () => find.byType(PinViewport).evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      expect(
        view.camera.visibleWorld.overlaps(view.layout.slotOf('pg_s')!.rect),
        isTrue,
      );
      await close(tester);
    });

    testWidgets('writing on a sheet stops at its bottom', (tester) async {
      tester.view.physicalSize = const Size(1300, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      final notebook = view.widget.notebook;
      notebook.addSheet(
        'pg_1',
        SheetSide.right,
        PageData(id: 'pg_s', size: const PageSize(300, 200)),
      );
      view.camera.zoomAt(const Offset(650, 0), 0.5);
      await tester.pumpAndSettle();
      Offset at(Offset world) =>
          tester.getTopLeft(find.byType(PinViewport)) +
          view.camera.toScreen(world);
      Rect sheet() => view.layout.slotOf('pg_s')!.rect;
      await tester.tapAt(at(view.layout.stripOf('pg_s')!.rect.center));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byTooltip('Write: Markdown text (hold or right-click for others)'),
      );
      await tester.pumpAndSettle();
      // At the top: lower, empty lines would be added above.
      await tester.tapAt(
        at(sheet().topCenter + const Offset(0, 30)),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      String text() => notebook
          .loadedPage('pg_s')!
          .elements
          .whereType<MarkdownElement>()
          .single
          .source;
      Future<void> type(String text) async {
        await tester.enterText(find.byType(EditableText), text);
        await tester.pumpAndSettle();
      }

      String lines(int count) =>
          [for (var i = 0; i < count; i++) 'riga $i'].join('\n');
      final fits = lines(8);
      await type(fits);
      expect(text(), fits);
      await type(lines(40));
      expect(text(), fits, reason: 'refused');
      expect(find.textContaining('This note is full'), findsOneWidget);
      // Also when it is a single block that grows.
      await type('```\n${lines(5)}\n```');
      final code = text();
      expect(code, contains('riga 4'));
      await type('```\n${lines(40)}\n```');
      expect(text(), code);
      expect(notebook.loadedPage('pg_2')?.elements ?? const [], isEmpty);

      // Made smaller while writing: what is too long can be shortened.
      await type(fits);
      notebook.updatePage(
        'pg_s',
        (page) => page.copyWith(size: const PageSize(300, 60)),
      );
      await tester.pumpAndSettle();
      final shorter = fits.substring(0, fits.length - 1);
      await type(shorter);
      expect(text(), shorter);
      await type('$shorter e altro');
      expect(text(), shorter);
      // On the lowest sheet there is still room for a line.
      await type('una riga');
      expect(text(), 'una riga');
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('strips do not block scrolling, nor a corner that goes away', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1300, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      final notebook = view.widget.notebook;
      notebook.addSheet(
        'pg_1',
        SheetSide.right,
        PageData(id: 'pg_s', size: const PageSize(300, 400)),
      );
      view.camera.zoomAt(const Offset(650, 0), 0.5);
      await tester.pumpAndSettle();
      Offset at(Offset world) =>
          tester.getTopLeft(find.byType(PinViewport)) +
          view.camera.toScreen(world);

      // A finger that starts on the strip scrolls and does not open it.
      final strip = view.layout.stripOf('pg_s')!.rect;
      await tester.dragFrom(at(strip.center), const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(view.camera.origin.dy, greaterThan(50));
      expect(view.layout.slotOf('pg_s'), isNull);
      view.camera.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.tapAt(at(strip.center));
      await tester.pumpAndSettle();

      // The sheet goes away while its corner is dragged, then comes back.
      final sheet = view.layout.slotOf('pg_s')!.rect;
      final gesture = await tester.startGesture(
        at(sheet.bottomRight - const Offset(5, 5)),
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 5; i++) {
        await gesture.moveBy(const Offset(10, 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(view.layout.slotOf('pg_s')!.rect.width, greaterThan(310));
      notebook.undo();
      await tester.pumpAndSettle();
      await gesture.up();
      notebook.redo();
      await tester.pumpAndSettle();
      expect(view.layout.slotOf('pg_s')!.rect.width, closeTo(300, 0.01));
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('a sheet opened with no room at the side comes into view', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(700, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      view.widget.notebook.addSheet(
        'pg_1',
        SheetSide.right,
        PageData(id: 'pg_s', size: const PageSize(200, 150)),
      );
      await tester.pumpAndSettle();
      final start = view.camera.origin;
      final strip = view.layout.stripOf('pg_s')!.rect;
      expect(view.camera.visibleWorld.right, greaterThan(strip.right));
      final onStrip =
          tester.getTopLeft(find.byType(PinViewport)) +
          view.camera.toScreen(strip.center);
      await tester.tapAt(onStrip);
      await tester.pumpAndSettle();
      expect(
        view.camera.visibleWorld.right,
        greaterThanOrEqualTo(view.layout.slotOf('pg_s')!.rect.right - 0.01),
      );
      await tester.tapAt(
        tester.getTopLeft(find.byType(PinViewport)) +
            view.camera.toScreen(strip.center),
      );
      await tester.pumpAndSettle();
      expect(view.camera.origin, start, reason: 'back where it was');
      await close(tester);
    });
  });
}
