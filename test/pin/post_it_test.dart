import 'dart:async';
import 'dart:io';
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
import 'package:saber/pin/elements/stroke/stroke_element.dart';
import 'package:saber/pin/import/new_notebook.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/sheets/sheets_controller.dart';
import 'package:saber/pin/sidebar/pages_panel.dart';
import 'package:saber/pin/viewport/page_layout.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

import '../utils/test_mock_channel_handlers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  test('post-its stay on their page, in front in their order', () {
    final layout = ContinuousLayout(
      [
        (id: 'p0', size: const PageSize(500, 700)),
        (id: 'p1', size: const PageSize(500, 700)),
      ],
      attachments: const {
        'p1': [
          Attachment(pageId: 'low', kind: Attachment.postIt, x: 100, y: 100),
          Attachment(pageId: 'high', kind: Attachment.postIt, x: 150, y: 150),
          Attachment(pageId: 'off', kind: Attachment.postIt, x: 9e9, y: -50),
          Attachment(pageId: 'up', kind: Attachment.postIt, x: 0, y: 500),
        ],
      },
      sizeOf: (_) => const PageSize(100, 100),
      isLifted: (id) => id == 'up',
    );
    final page = layout.slotOf('p1')!.rect;
    Offset on(double x, double y) => page.topLeft + Offset(x, y);
    expect(layout.nearest(on(120, 120))!.pageId, 'low');
    expect(layout.nearest(on(170, 170))!.pageId, 'high');
    expect(layout.nearest(on(20, 520))!.pageId, 'p1', reason: 'lifted');
    final off = layout.slotOf('off')!.rect;
    expect(off.topRight, page.topRight, reason: 'brought back on the page');
    expect(layout.slotOf('up'), isNull);
    expect(layout.visible(page).map((s) => s.pageId), [
      'p1',
      'low',
      'high',
      'off',
    ]);
    expect(layout.visibleNotes(page), hasLength(4));
    expect(layout.visibleNotes(layout.slotOf('p0')!.rect), isEmpty);
    for (final side in StickSide.values) {
      final strip = PostItStrip.stickyPart(const Size(100, 80), side);
      expect(
        (Offset.zero & const Size(100, 80)).expandToInclude(strip).size,
        const Size(100, 80),
      );
      expect(strip.shortestSide, PostItStrip.width);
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
      stows.pinPostItWidth.value = 170;
      stows.pinPostItHeight.value = 150;
      stows.pinPostItColor.value = 0xfffff176;
      stows.pinPostItOpacity.value = 1;
      final relative =
          '/pin_post_it_test_${DateTime.now().microsecondsSinceEpoch}';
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

    testWidgets('post-its: place, write, draw, lift, move, menu, search', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1500, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      final notebook = view.widget.notebook;
      final sheets = view.widget.sheets as SheetsController;
      view.camera.zoomAt(const Offset(750, 0), 0.6);
      await tester.pumpAndSettle();
      Offset at(Offset world) =>
          tester.getTopLeft(find.byType(PinViewport)) +
          view.camera.toScreen(world);
      Rect rectOf(String id) => view.layout.slotOf(id)!.rect;
      PostItStrip strip(String id) => view.layout
          .visibleNotes(view.layout.bounds)
          .firstWhere((strip) => strip.pageId == id);
      List<Attachment> notes() =>
          notebook.outline.attachments['pg_1'] ?? const [];
      Attachment note(String id) =>
          notebook.outline.attachmentOf(id)!.attachment;
      Future<void> drag(
        Offset from,
        Offset step, [
        int steps = 20,
        PointerDeviceKind kind = PointerDeviceKind.mouse,
      ]) async {
        final gesture = await tester.startGesture(from, kind: kind);
        for (var i = 0; i < steps; i++) {
          await gesture.moveBy(step);
          await tester.pump(const Duration(milliseconds: 8));
        }
        await gesture.up();
        await tester.pumpAndSettle();
      }

      Future<void> tool(String tooltip) async {
        final button = find.byTooltip(tooltip);
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      const postIt = 'Post-it: clicca sulla pagina dove metterlo';
      const pen = 'Penna stilografica';

      // A drag with the tool puts nothing; a click does, and writing starts.
      await tool(postIt);
      final page = rectOf('pg_1');
      final place = page.topLeft + const Offset(150, 120);
      await drag(at(place), const Offset(4, 4));
      expect(notes(), isEmpty);
      await tester.tapAt(at(place), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      final a = notes().single.pageId;
      expect(rectOf(a).topCenter.dx, closeTo(place.dx, 0.5));
      expect(strip(a).rect.contains(place), isTrue);
      tester.testTextInput.enterText('Chiedere al **prof**');
      await tester.pumpAndSettle();
      expect(
        notebook.loadedPage(a)!.elements.single,
        isA<MarkdownElement>().having(
          (e) => e.source,
          'source',
          'Chiedere al **prof**',
        ),
      );
      expect(notebook.loadedPage('pg_1')!.elements, isEmpty);

      // A stroke begun on it stays on it, one from the strip does not begin.
      await tool(pen);
      await drag(at(rectOf(a).center), const Offset(8, 1), 30);
      expect(
        notebook.loadedPage(a)!.elements.whereType<StrokeElement>(),
        hasLength(1),
      );
      expect(notebook.loadedPage('pg_1')!.elements, isEmpty);

      // Dragging the strip moves it: one undo step.
      final before = rectOf(a);
      await drag(at(strip(a).rect.center), const Offset(6, 5));
      final moved = rectOf(a);
      expect(moved.left, greaterThan(before.left + 20));
      expect(moved.top, greaterThan(before.top + 20));
      expect(note(a).x, closeTo(moved.left - page.left, 0.01));
      expect(notebook.loadedPage('pg_1')!.elements, isEmpty);
      notebook.undo();
      await tester.pumpAndSettle();
      expect(rectOf(a), before);
      notebook.redo();
      await tester.pumpAndSettle();
      expect(rectOf(a), moved);

      // A click lifts it: what is below can be drawn on.
      await tester.tapAt(at(strip(a).rect.center));
      await tester.pumpAndSettle();
      expect(view.layout.slotOf(a), isNull);
      expect(find.text('prof'), findsNothing);
      await drag(at(moved.center), const Offset(3, 1));
      expect(notebook.loadedPage('pg_1')!.elements, hasLength(1));
      await shot(tester, 'sollevato');
      await tester.tapAt(at(strip(a).rect.center));
      await tester.pumpAndSettle();
      expect(rectOf(a), moved);

      // The menu.
      Future<void> menu(String id, Finder choice) async {
        await tester.tapAt(
          at(strip(id).rect.center),
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        await tester.tap(choice);
        await tester.pumpAndSettle();
      }

      await menu(a, find.text('Ruota la striscia'));
      expect(note(a).stick, StickSide.right);
      expect(strip(a).rect.right, moved.right);
      await menu(a, find.byTooltip('Azzurro').last);
      expect(
        notebook.loadedPage(a)!.background,
        const PatternBackground(color: 0xffb3e5fc),
      );
      await menu(a, find.text('30%'));
      expect(note(a).opacity, 0.7);
      await menu(a, find.text('Grande'));
      expect(notebook.pageSize(a), const PageSize(250, 220));

      // The corner, and the next one looks the same.
      await drag(
        at(rectOf(a).bottomRight - const Offset(3, 3)),
        const Offset(-4, -2),
      );
      final size = notebook.pageSize(a);
      expect(size.width, lessThan(250));
      await tool(postIt);
      final second = rectOf(a).topLeft + const Offset(-20, 90);
      await tester.tapAt(at(second), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      final b = notes().last.pageId;
      expect(b, isNot(a));
      expect(notebook.pageSize(b), size);
      expect(note(b).opacity, 0.7);
      await tool(pen);
      expect(rectOf(b).overlaps(rectOf(a)), isTrue);

      // Under another one: neither the strip nor the corner can be grabbed.
      await shot(tester, 'due');
      await menu(a, find.text('Porta davanti'));
      expect(notes().last.pageId, a);
      final both = rectOf(a).intersect(rectOf(b));
      expect(view.layout.nearest(both.center)!.pageId, a);

      // A post-it is not put on a post-it.
      await tool(postIt);
      await tester.tapAt(at(rectOf(a).center), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(notes(), hasLength(2));
      expect(find.textContaining('solo alle pagine'), findsOneWidget);

      // A search lowers a lifted one.
      sheets.setLifted(a, lifted: true);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Cerca (Ctrl+F)'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'chiedere');
      await settle(tester, () => !sheets.isLifted(a));
      await tester.pumpAndSettle();
      expect(view.layout.slotOf(a), isNotNull);

      // Thumbnails show them.
      await tester.tap(find.byTooltip('Barra laterale'));
      await tester.pumpAndSettle();
      if (find.byType(PagesPanel).evaluate().isEmpty) {
        await tester.tap(find.text('Pagine'));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(ValueKey(('postit', a))), findsOneWidget);
      await shot(tester, 'miniature');

      await menu(a, find.text('Elimina il post-it'));
      expect(notes().single.pageId, b);
      expect(tester.takeException(), isNull);
      notebook.undo();
      await tester.pumpAndSettle();
      expect(notes(), hasLength(2));

      // Reopened: as they were, and none lifted.
      sheets.setLifted(b, lifted: true);
      final saved = notebook.outline.toJson();
      await close(tester);
      await open(tester);
      final again = tester.state<PinViewportState>(find.byType(PinViewport));
      expect(again.widget.notebook.outline.toJson(), saved);
      expect(again.layout.slotOf(a), isNotNull);
      expect(again.layout.slotOf(b), isNotNull);
      await close(tester);
    });
  });
}
