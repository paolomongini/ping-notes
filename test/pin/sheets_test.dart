import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/app/notebook_screen.dart';
import 'package:saber/pin/app/pin_app.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/elements/stroke/stroke_element.dart';
import 'package:saber/pin/import/new_notebook.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/sidebar/pages_panel.dart';
import 'package:saber/pin/viewport/page_layout.dart';
import 'package:saber/pin/viewport/pin_page_view.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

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
      path = '$relative/Quaderno.pin';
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
      await menu(at(page.center), 'Attacca un foglio a destra');
      final a = sheetsOf('pg_1', SheetSide.right).single;
      expect(rectOf(a).left, stripOf(a).right);
      expect(at(page.topLeft), pageOnScreen, reason: 'the page stays there');
      await menu(at(page.center), 'Attacca un foglio a destra');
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
        find.text('Attacca un foglio a destra (non c\'è spazio)'),
        findsOneWidget,
      );
      await tester.tap(find.text('Attacca un foglio a sinistra'));
      await tester.pumpAndSettle();
      final left = sheetsOf('pg_1', SheetSide.left).single;
      expect(rectOf(left).right, stripOf(left).left);

      // One more at the side of a sheet.
      await menu(at(rectOf(a).center), 'Attacca un altro foglio di lato');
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
      await menu(at(stripOf(a).center), 'Elimina il foglio');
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
      await tester.tap(find.byTooltip('Cerca (Ctrl+F)'));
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
      await tester.tap(find.byTooltip('Successivo (Invio)'));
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
