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
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/sheets/sheets_controller.dart';
import 'package:ping_notes/pin/sidebar/pages_panel.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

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
    expect(off.left, page.right - 7, reason: 'the strip touches the page');
    expect(off.top, page.top - 7);
    expect(layout.nearest(off.centerRight - const Offset(1, 0))!.pageId, 'off');
    expect(layout.bounds.contains(off.bottomRight), isTrue);
    expect(layout.slotOf('up'), isNull);
    expect(layout.visible(page).map((s) => s.pageId), [
      'p1',
      'low',
      'high',
      'off',
    ]);
    expect(layout.visibleNotes(page), hasLength(4));
    for (final side in StickSide.values) {
      final strip = PostItStrip.stickyPart(const Size(100, 80), side);
      expect(
        (Offset.zero & const Size(100, 80)).expandToInclude(strip).size,
        const Size(100, 80),
      );
      expect(strip.shortestSide, PostItStrip.width);
    }
  });

  test('post-its on post-its and on sheets, wherever the file puts them', () {
    final random = Random(5);
    for (var i = 0; i < 500; i++) {
      final sizes = {
        'p': const PageSize(500, 700),
        's': const PageSize(250, 300),
        for (var n = 0; n < 6; n++)
          'n$n': PageSize(
            70 + random.nextDouble() * 180,
            50 + random.nextDouble() * 250,
          ),
      };
      final attachments = {
        'p': [const Attachment(pageId: 's')],
      };
      final motherOf = <String, String>{};
      for (var n = 0; n < 6; n++) {
        final over = ['p', 's', for (var m = 0; m < n; m++) 'n$m'];
        final mother = motherOf['n$n'] = over[random.nextInt(over.length)];
        (attachments[mother] ??= []).add(
          Attachment(
            pageId: 'n$n',
            kind: Attachment.postIt,
            x: random.nextDouble() * 1200 - 600,
            y: random.nextDouble() * 1200 - 600,
          ),
        );
      }
      final layout = ContinuousLayout(
        [(id: 'p', size: sizes['p']!)],
        attachments: attachments,
        sizeOf: (id) => sizes[id]!,
        isOpen: (_) => true,
      );
      final order = [for (final s in layout.visible(layout.bounds)) s.pageId];
      for (final MapEntry(key: id, value: mother) in motherOf.entries) {
        final note = layout.slotOf(id)!.rect;
        final below = layout.slotOf(mother)!.rect;
        final sticky = PostItStrip.stickyPart(
          note.size,
          StickSide.top,
        ).shift(note.topLeft);
        expect(sticky.intersect(below).shortestSide, greaterThan(6.9));
        expect(layout.bounds.expandToInclude(note), layout.bounds);
        expect(
          layout.visible(note.center & const Size(1, 1)).map((s) => s.pageId),
          contains(id),
        );
        final top = layout.nearest(note.center)!.pageId;
        expect(order.indexOf(top), greaterThanOrEqualTo(order.indexOf(id)));
        expect(order.indexOf(id), greaterThan(order.indexOf(mother)));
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
      stows.pinPostItWidth.value = 170;
      stows.pinPostItHeight.value = 150;
      stows.pinPostItColor.value = 0xfffff176;
      stows.pinPostItOpacity.value = 1;
      final relative =
          '/pin_post_it_test_${DateTime.now().microsecondsSinceEpoch}';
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

      const postIt = 'Post-it: click where to put it';
      const pen = 'Ballpoint pen (hold or right-click for others)';

      // A drag with the tool puts nothing; a click does, and writing starts.
      await tool(postIt);
      final page = rectOf('pg_1');
      final place = page.topLeft + const Offset(150, 120);
      await drag(at(place), const Offset(4, 4));
      expect(notes(), isEmpty);
      await tester.tapAt(at(place), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      // Placing it and starting to write are one undo step.
      notebook.undo();
      await tester.pumpAndSettle();
      expect(notes(), isEmpty);
      await tool(postIt);
      // A double click does not lift what it has just placed.
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(at(place), kind: PointerDeviceKind.mouse);
        await tester.pump(const Duration(milliseconds: 80));
      }
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      final a = notes().single.pageId;
      expect(sheets.isLifted(a), isFalse);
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

      // The strip with the Write tool, then a pen: its first stroke is drawn.
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(
          at(strip(a).rect.center),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
      }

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

      // A cancelled drag puts it back.
      final cancelled = await tester.startGesture(
        at(strip(a).rect.center),
        kind: PointerDeviceKind.touch,
      );
      for (var i = 0; i < 10; i++) {
        await cancelled.moveBy(const Offset(10, 10));
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(rectOf(a), isNot(moved));
      await cancelled.cancel();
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

      await menu(a, find.text('Turn the strip'));
      expect(note(a).stick, StickSide.right);
      expect(strip(a).rect.right, moved.right);
      await menu(a, find.byTooltip('Light blue').last);
      expect(
        notebook.loadedPage(a)!.background,
        const PatternBackground(color: 0xffb3e5fc),
      );
      await menu(a, find.text('30%'));
      expect(note(a).opacity, 0.7);
      await menu(a, find.text('Large'));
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
      await menu(a, find.text('Bring to front'));
      expect(notes().last.pageId, a);
      final both = rectOf(a).intersect(rectOf(b));
      expect(view.layout.nearest(both.center)!.pageId, a);

      // One on another: it goes where that one goes, and is lifted with it.
      Future<String> stickOn(String mother, Offset place) async {
        await tool(postIt);
        await tester.tapAt(at(place), kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        await tool(pen);
        return notebook.outline.attachments[mother]!.last.pageId;
      }

      final onA = rectOf(a).topLeft + const Offset(140, 120);
      final c = await stickOn(a, onA);
      expect(strip(c).rect.contains(onA), isTrue);
      expect(notes(), hasLength(2));
      expect(rectOf(c).bottom, greaterThan(rectOf(a).bottom), reason: 'out');
      expect(view.layout.nearest(rectOf(c).center)!.pageId, c);
      await shot(tester, 'uno_sull_altro');
      final cBefore = rectOf(c), aBefore = rectOf(a);
      await drag(
        at(rectOf(a).centerRight - const Offset(5, 60)),
        const Offset(2, -2),
      );
      final shift = rectOf(a).topLeft - aBefore.topLeft;
      expect(shift.dx, greaterThan(5));
      expect(
        (rectOf(c).topLeft - cBefore.topLeft - shift).distance,
        lessThan(0.01),
      );
      // Let go on the page, it is the page's.
      await drag(at(strip(c).rect.center), const Offset(-30, 0));
      expect(notebook.outline.attachmentOf(c)!.mother, isNot(a));
      // Let go on a post-it, it is that one's: the pointer decides.
      final grabbed = at(strip(c).rect.topRight + const Offset(-20, 6));
      final onto = at(rectOf(a).topLeft + const Offset(30, 60));
      await drag(grabbed, (onto - grabbed) / 20);
      expect(notebook.outline.attachmentOf(c)!.mother, a);
      expect(rectOf(c).left, lessThan(rectOf(a).left - 100));
      // Half out of the page: it stays where it is left.
      final edge = at(Offset(page.right - 5, page.top + 60));
      final from = at(strip(c).rect.topLeft + const Offset(20, 6));
      await drag(from, (edge - from) / 20);
      expect(notebook.outline.attachmentOf(c)!.mother, 'pg_1');
      expect(rectOf(c).right, greaterThan(page.right + 100));
      expect(
        view.layout.nearest(rectOf(c).centerRight - const Offset(9, 0))!.pageId,
        c,
      );
      await shot(tester, 'fuori');
      expect(view.layout.bounds.right, greaterThan(view.layout.fitted.right));
      expect(view.layout.fitted.width, view.layout.column.width);
      notebook.undo();
      await tester.pumpAndSettle();
      expect(notebook.outline.attachmentOf(c)!.mother, a);
      await tester.tapAt(at(rectOf(a).centerRight - const Offset(5, 60)));
      await tester.pumpAndSettle();
      expect(view.layout.slotOf(a), isNull);
      expect(view.layout.slotOf(c), isNull);
      sheets.setLifted(a, lifted: false);
      await tester.pumpAndSettle();
      expect(view.layout.slotOf(c), isNotNull);

      // And on a sheet at the side, whose edges it does not pass.
      final side = addBlankSheet(notebook, 'pg_1', SheetSide.right)!;
      sheets.setOpen(side, open: true);
      await tester.pumpAndSettle();
      final d = await stickOn(side, rectOf(side).topLeft + const Offset(8, 60));
      expect(rectOf(d).left, lessThan(rectOf(side).left));
      expect(notebook.outline.attachmentOf(d)!.mother, side);
      await shot(tester, 'su_foglietto');
      // From the sheet to the page and back, also when let go outside of
      // both, just past the sheet's edge.
      Future<void> letGo(Offset world) async {
        final from = at(strip(d).rect.center);
        await drag(from, (at(world) - from) / 20);
      }

      await letGo(rectOf('pg_1').topLeft + const Offset(200, 30));
      expect(notebook.outline.attachmentOf(d)!.mother, 'pg_1');
      await letGo(rectOf(side).topRight + const Offset(6, 40));
      expect(notebook.outline.attachmentOf(d)!.mother, side);
      expect(strip(d).rect.overlaps(rectOf(side)), isTrue);
      sheets.setOpen(side, open: false);
      await tester.pumpAndSettle();
      expect(view.layout.slotOf(d), isNull);

      // A search lowers a lifted one.
      sheets.setLifted(a, lifted: true);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Search (Ctrl+F)'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'chiedere');
      await settle(tester, () => !sheets.isLifted(a));
      await tester.pumpAndSettle();
      expect(view.layout.slotOf(a), isNotNull);

      // Thumbnails show them.
      await tester.tap(find.byTooltip('Sidebar'));
      await tester.pumpAndSettle();
      if (find.byType(PagesPanel).evaluate().isEmpty) {
        await tester.tap(find.text('Pages'));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(ValueKey(('postit', a))), findsOneWidget);
      await shot(tester, 'miniature');

      await menu(a, find.text('Delete the post-it'));
      expect(notes().map((n) => n.pageId), [b, side]);
      expect(notebook.outline.containsPage(c), isFalse);
      expect(tester.takeException(), isNull);
      notebook.undo();
      await tester.pumpAndSettle();
      expect(notes(), hasLength(3));
      expect(notebook.outline.containsPage(c), isTrue);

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
