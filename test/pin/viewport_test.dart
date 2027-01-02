import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

PageSize sizeOf(int i) => switch (i) {
  _ when i % 7 == 6 => PageSize.a4Landscape,
  _ when i % 5 == 4 => PageSize.slide16x9,
  _ => PageSize.a4Portrait,
};

List<({String id, PageSize size})> pages(int n) => [
  for (var i = 0; i < n; i++) (id: 'pg_$i', size: sizeOf(i)),
];

OpenNotebook notebookWith(int n) {
  final ids = [for (var i = 0; i < n; i++) 'pg_$i'];
  return OpenNotebook(
    outline: NotebookOutline(
      id: 'nb',
      title: 't',
      chapters: [
        Chapter(
          id: 'ch',
          title: 't',
          items: [for (final id in ids) PageRef(id)],
        ),
      ],
    ),
    loadPage: (id) async => PageData(id: id, size: PageSize.a4Portrait),
    knownPageSizes: {for (final (i, id) in ids.indexed) id: sizeOf(i)},
  );
}

void main() {
  group('ContinuousLayout', () {
    test('stacks pages with gaps, centered on the widest', () {
      final layout = ContinuousLayout(pages(7), gap: 10, padding: 20);
      final widest = PageSize.slide16x9.width; // page 4 is a slide
      expect(layout.bounds.width, widest + 40);
      final first = layout.slots[0].rect;
      expect(first.top, 20);
      expect(first.center.dx, closeTo(layout.bounds.center.dx, 1e-9));
      for (var i = 1; i < 7; i++) {
        expect(
          layout.slots[i].rect.top,
          closeTo(layout.slots[i - 1].rect.bottom + 10, 1e-9),
        );
      }
      expect(
        layout.bounds.bottom,
        closeTo(layout.slots.last.rect.bottom + 20, 1e-9),
      );
    });

    test('visible pages match a brute-force check', () {
      final layout = ContinuousLayout(pages(500));
      final random = Random(42);
      for (var trial = 0; trial < 200; trial++) {
        final top = random.nextDouble() * layout.bounds.height;
        final rect = Rect.fromLTWH(
          random.nextDouble() * 400 - 100,
          top,
          random.nextDouble() * 900,
          random.nextDouble() * 3000,
        );
        final expected = [
          for (final slot in layout.slots)
            if (slot.rect.overlaps(rect) ||
                (slot.rect.bottom >= rect.top &&
                    slot.rect.top <= rect.bottom &&
                    slot.rect.right >= rect.left &&
                    slot.rect.left <= rect.right))
              slot.index,
        ];
        expect(layout.visible(rect).map((s) => s.index), expected);
      }
    });

    test('nearest page for points in gaps and beside the column', () {
      final layout = ContinuousLayout(pages(3), gap: 100, padding: 0);
      final a = layout.slots[0].rect;
      final b = layout.slots[1].rect;
      expect(layout.nearest(a.center)!.index, 0);
      expect(layout.nearest(Offset(-500, a.center.dy))!.index, 0);
      expect(layout.nearest(Offset(0, a.bottom + 30))!.index, 0);
      expect(layout.nearest(Offset(0, b.top - 30))!.index, 1);
      expect(layout.nearest(const Offset(0, -1000))!.index, 0);
      expect(layout.nearest(const Offset(0, 1e9))!.index, 2);
      expect(ContinuousLayout(const []).nearest(Offset.zero), isNull);
    });

    test('slotOf finds pages by id', () {
      final layout = ContinuousLayout(pages(10));
      expect(layout.slotOf('pg_7')!.index, 7);
      expect(layout.slotOf('pg_nope'), isNull);
    });
  });

  group('ViewportCamera', () {
    ViewportCamera camera({Size view = const Size(800, 600)}) =>
        ViewportCamera()..configure(view, ContinuousLayout(pages(50)).bounds);

    test('starts fitted to the width, at the top', () {
      final c = camera();
      expect(c.visibleWorld.width, closeTo(c.content.width, 1e-6));
      expect(c.origin.dy, c.content.top);
    });

    test('toWorld and toScreen are inverse', () {
      final c = camera()..zoomAt(const Offset(100, 100), 2.5);
      c.panByScreen(const Offset(-30, -400));
      const point = Offset(123, 456);
      final back = c.toScreen(c.toWorld(point));
      expect(back.dx, closeTo(point.dx, 1e-9));
      expect(back.dy, closeTo(point.dy, 1e-9));
    });

    test('zoom keeps the point under the cursor still', () {
      final c = camera()..panByScreen(const Offset(0, -3000));
      const focal = Offset(300, 250);
      final before = c.toWorld(focal);
      c.zoomAt(focal, 3);
      final after = c.toWorld(focal);
      expect(after.dx, closeTo(before.dx, 1e-6));
      expect(after.dy, closeTo(before.dy, 1e-6));
    });

    test('zoom is limited', () {
      final c = camera()..zoomAt(Offset.zero, 1e6);
      expect(c.scale, c.maxScale);
      c.zoomAt(Offset.zero, 1e-9);
      expect(c.scale, c.minScale);
    });

    test('a column narrower than the view stays centered', () {
      final c = camera()..zoomAt(const Offset(10, 10), 0.3);
      expect(c.visibleWorld.center.dx, closeTo(c.content.center.dx, 1e-6));
      c.panByScreen(const Offset(500, 0));
      expect(c.visibleWorld.center.dx, closeTo(c.content.center.dx, 1e-6));
    });

    test('scrolling stops at both ends', () {
      final c = camera()..panByScreen(const Offset(0, 1e7));
      expect(c.origin.dy, c.content.top);
      c.panByScreen(const Offset(0, -1e9));
      expect(c.visibleWorld.bottom, closeTo(c.content.bottom, 1e-6));
    });

    test('notifies listeners on moves', () {
      final c = camera();
      var calls = 0;
      c.addListener(() => calls++);
      c
        ..panByScreen(const Offset(0, -10))
        ..zoomAt(Offset.zero, 2)
        ..fitWidth()
        ..jumpTo(100);
      expect(calls, 4);
    });
  });

  group('PinViewport', () {
    Future<ViewportCamera> pump(WidgetTester tester, OpenNotebook nb) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final camera = ViewportCamera();
      await tester.pumpWidget(
        MaterialApp(
          home: PinViewport(notebook: nb, camera: camera),
        ),
      );
      return camera;
    }

    int builtPages(WidgetTester tester) =>
        tester.widgetList(find.byType(PagePlaceholder)).length;

    testWidgets('with 1000 pages only the visible few are built', (
      tester,
    ) async {
      await pump(tester, notebookWith(1000));
      expect(builtPages(tester), inInclusiveRange(1, 6));
      expect(find.text('1'), findsOneWidget);
    });

    testWidgets('scrolling far builds the pages there, not the first', (
      tester,
    ) async {
      final nb = notebookWith(1000);
      final camera = await pump(tester, nb);
      final layout = ContinuousLayout([
        for (final id in nb.outline.pageIds) (id: id, size: nb.pageSize(id)),
      ]);
      camera.jumpTo(layout.slotOf('pg_499')!.rect.top);
      await tester.pump();
      expect(find.text('500'), findsOneWidget);
      expect(find.text('1'), findsNothing);
      expect(builtPages(tester), inInclusiveRange(1, 6));
    });

    testWidgets('mouse wheel scrolls, ctrl+wheel zooms', (tester) async {
      final camera = await pump(tester, notebookWith(20));
      final startY = camera.origin.dy;
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.hover(const Offset(400, 300)));
      await tester.sendEventToBinding(
        pointer
            .scroll(const Offset(0, 300))
            .copyWith(position: const Offset(400, 300)),
      );
      await tester.pump();
      expect(camera.origin.dy, greaterThan(startY));

      final scale = camera.scale;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendEventToBinding(
        pointer
            .scroll(const Offset(0, -240))
            .copyWith(position: const Offset(400, 300)),
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(camera.scale, closeTo(scale * 2, 1e-6));
    });

    testWidgets('dragging pans and a fling keeps going', (tester) async {
      final camera = await pump(tester, notebookWith(50));
      await tester.fling(find.byType(PinViewport), const Offset(0, -300), 2000);
      final afterDrag = camera.origin.dy;
      expect(afterDrag, greaterThan(0));
      await tester.pumpAndSettle();
      expect(camera.origin.dy, greaterThan(afterDrag));
    });

    testWidgets('inserting a page relays out the column', (tester) async {
      final nb = notebookWith(3);
      await pump(tester, nb);
      nb.insertPages([
        PageData(id: 'pg_new', size: PageSize.slide16x9),
      ], const Position('ch', 0));
      await tester.pump();
      // The new page is first: the old first page is now number 2, and the
      // slide (wider than A4) fits the width, so the A4 pages look smaller.
      expect(find.text('2'), findsOneWidget);
      final first = tester.getRect(
        find.ancestor(
          of: find.text('1'),
          matching: find.byType(PagePlaceholder),
        ),
      );
      final second = tester.getRect(
        find.ancestor(
          of: find.text('2'),
          matching: find.byType(PagePlaceholder),
        ),
      );
      expect(first.width, greaterThan(second.width));
      expect(first.width / first.height, closeTo(960 / 540, 0.01));
    });
  });

  group('page sizes in the manifest', () {
    late Directory temp;
    setUp(() => temp = Directory.systemTemp.createTempSync('pin_vp_test_'));
    tearDown(() => temp.deleteSync(recursive: true));

    test('saved with each page and known without loading it', () async {
      final root = Directory(p.join(temp.path, 'x.ping'));
      await NotebookDirectory.create(root, title: 'x');
      final store = NotebookStore();
      var handle = await store.open(root);
      handle.notebook.insertPages([
        PageData(id: 'pg_slide', size: PageSize.slide16x9),
      ], Position(handle.notebook.outline.chapters.first.id));
      await handle.close();

      final manifest = await NotebookDirectory(root).readManifest();
      expect(manifest.pages['pg_slide']!.size, PageSize.slide16x9);
      expect(manifest.pages.values.every((e) => e.size != null), isTrue);

      handle = await store.open(root);
      expect(handle.notebook.loadedPage('pg_slide'), isNull);
      expect(handle.notebook.pageSize('pg_slide'), PageSize.slide16x9);
      await handle.close();
    });

    test('manifests without sizes fall back to A4 until loaded', () {
      final nb = OpenNotebook(
        outline: NotebookOutline(id: 'nb', title: 't'),
        loadPage: (_) => throw UnimplementedError(),
      );
      expect(nb.pageSize('pg_unknown'), PageSize.a4Portrait);
    });

    test('size round-trips in the page entry', () {
      const entry = PageEntry(file: 'f', size: PageSize.a5Portrait);
      expect(PageEntry.fromJson(entry.toJson()).size, PageSize.a5Portrait);
      expect(PageEntry.fromJson({'file': 'f'}).size, isNull);
    });
  });

  group('layout follows real page sizes', () {
    test('loading a page with an unknown size relays out once', () async {
      final nb = OpenNotebook(
        outline: NotebookOutline(
          id: 'nb',
          title: 't',
          chapters: [
            Chapter(id: 'ch', title: 't', items: [const PageRef('pg')]),
          ],
        ),
        loadPage: (id) async => PageData(id: id, size: PageSize.slide16x9),
      );
      var notified = 0;
      nb.addListener(() => notified++);
      final before = nb.layoutVersion;
      expect(nb.pageSize('pg'), PageSize.a4Portrait);
      await nb.page('pg');
      expect(nb.pageSize('pg'), PageSize.slide16x9);
      expect(nb.layoutVersion, isNot(before));
      expect(notified, 1);
    });

    test('drawing does not relayout, structure changes do', () async {
      final nb = notebookWith(3);
      await nb.page('pg_0');
      final version = nb.layoutVersion;
      nb.updatePage('pg_0', (p) => p.copyWith());
      expect(nb.layoutVersion, version);
      nb.updatePage('pg_0', (p) => p.copyWith(size: PageSize.slide4x3));
      expect(nb.layoutVersion, isNot(version));
      final after = nb.layoutVersion;
      nb.rename('x');
      expect(nb.layoutVersion, isNot(after));
    });
  });

  group('manifest page sizes', () {
    test('a malformed size is ignored and kept as is', () {
      final entry = PageEntry.fromJson({'file': 'f', 'size': 'A4'});
      expect(entry.size, isNull);
      expect(entry.toJson()['size'], 'A4');
      final short = PageEntry.fromJson({
        'file': 'f',
        'size': [595],
      });
      expect(short.size, isNull);
    });

    test('the saver records sizes of pages read, not only edited', () async {
      final temp = Directory.systemTemp.createTempSync('pin_size_backfill_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final root = Directory(p.join(temp.path, 'x.ping'));
      await NotebookDirectory.create(root, title: 'x');
      // Simulate a notebook written before sizes were stored.
      final manifestFile = File(p.join(root.path, 'manifest.json'));
      final json = Manifest.decode(manifestFile.readAsBytesSync()).toJson();
      for (final entry in (json['pages']! as Map).values) {
        (entry as Map).remove('size');
      }
      manifestFile.writeAsBytesSync(Manifest.fromJson(json).encode());

      final store = NotebookStore();
      final handle = await store.open(root);
      final pageId = handle.notebook.outline.pageIds.single;
      await handle.notebook.page(pageId);
      handle.notebook.rename('y'); // any change triggers a save
      await handle.close();
      final saved = Manifest.decode(manifestFile.readAsBytesSync());
      expect(saved.pages[pageId]!.size, PageSize.a4Portrait);
    });
  });
}
