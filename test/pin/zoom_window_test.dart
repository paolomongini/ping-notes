import 'dart:async';
import 'dart:io';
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
import 'package:ping_notes/pin/editor/tap_gestures.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/zoom_window/zoom_window.dart';
import 'package:ping_notes/pin/zoom_window/zoom_window_view.dart';

import '../utils/test_mock_channel_handlers.dart';

/// The zoom window in the real screen: what is written large in it goes
/// small on the page, and it goes on by itself.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  late Directory folder;
  late String path;
  final boundary = GlobalKey();

  setUpAll(() async {
    await FileManager.init(shouldWatchRootDirectory: false);
    await stows.recentFiles.waitUntilRead();
  });

  void resetPreferences() {
    for (final stow in [
      stows.pinZoomWindowWidth,
      stows.pinZoomWindowHeight,
      stows.pinZoomWindowLine,
    ]) {
      stow.value = stow.defaultValue;
    }
    stows.pinZoomWindowAdvances.value = true;
    stows.pinDoubleTap.value = TapAction.eraserOnce;
  }

  setUp(() async {
    resetPreferences();
    stows.pinSidebarOpen.value = false;
    stows.pinViewPositions.value = '{}';
    final relative = '/pin_zoom_test_${DateTime.now().microsecondsSinceEpoch}';
    folder = Directory('${FileManager.documentsDirectory}$relative')
      ..createSync(recursive: true);
    path = '$relative/Quaderno.ping';
    await createNotebook(
      parent: folder,
      title: 'Quaderno',
      build: (_) async => (
        pages: [
          for (final id in ['pg_1', 'pg_2'])
            PageData(
              id: id,
              size: PageSize.a4Portrait,
              background: const PatternBackground(pattern: 'grid'),
            ),
        ],
        settings: <String, Object?>{},
      ),
    );
  });

  tearDown(() {
    resetPreferences();
    folder.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(done(), isTrue);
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

  testWidgets('written large, small on the page, line after line', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(home: PinNotebookScreen(path: path)),
      ),
    );
    await settle(tester, () => find.byType(PinViewport).evaluate().isNotEmpty);
    final pages = tester.state<PinViewportState>(find.byType(PinViewport));
    final notebook = pages.widget.notebook;
    await settle(tester, () => notebook.loadedPage('pg_1') != null);
    await tester.pump();
    List<StrokeElement> ink(String page) =>
        notebook.loadedPage(page)?.elements.cast<StrokeElement>() ?? const [];

    const button = 'Zoom window: write large, see the whole page';
    await tester.ensureVisible(find.byTooltip(button));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(button));
    await tester.pumpAndSettle();
    final window = tester
        .widget<ZoomWindowPanel>(find.byType(ZoomWindowPanel))
        .window;
    final panel = find.descendant(
      of: find.byType(ZoomWindowPanel),
      matching: find.byType(PinViewport),
    );
    expect(window.box.width, closeTo(260, 1e-6));
    final text = window.textOf(pages.layout.slotOf('pg_1')!);
    expect(window.box.left, lessThan(text.left));
    expect(
      pages.camera.visibleWorld.expandToInclude(window.box),
      pages.camera.visibleWorld,
    );

    /// A wave of the pen from [from] to [to], parts of the window's width.
    Future<void> write(double from, double to, {double y = 0.5}) async {
      final area = tester.getRect(panel);
      Offset at(double x) =>
          area.topLeft + Offset(area.width * x, area.height * y);
      final pen = await tester.startGesture(
        at(from),
        kind: PointerDeviceKind.stylus,
      );
      for (var i = 1; i <= 12; i++) {
        await pen.moveTo(
          at(from + (to - from) * i / 12) + Offset(0, i.isOdd ? -30 : 0),
        );
        await tester.pump(const Duration(milliseconds: 8));
      }
      await pen.up();
      await tester.pump();
    }

    // Small on the page, where the box is.
    final first = window.box;
    await write(0.1, 0.5);
    expect(ink('pg_1'), hasLength(1));
    final corner = pages.layout.slotOf('pg_1')!.rect.topLeft;
    final points = ink('pg_1').single.points;
    expect(points[0] + corner.dx, closeTo(first.left + 26, 0.5));
    expect(points[1] + corner.dy, closeTo(first.center.dy, 0.5));
    await tester.pump(const Duration(seconds: 2));
    expect(window.box, first, reason: 'there is still room');
    await shot(tester, 'zoom_window');

    // Near the end it goes on; not while the pen keeps writing.
    await write(0.5, 0.85);
    await tester.pump(const Duration(milliseconds: 200));
    await write(0.86, 0.9);
    expect(window.box, first);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(window.box.top, closeTo(first.top, 1e-6));
    expect(window.box.left, closeTo(first.left + first.width * 0.7, 1));

    // At the end of the line, to the beginning of the next one.
    Future<void> rest() async {
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }

    for (var i = 0; i < 8 && window.box.top < first.top + 1; i++) {
      final end = (text.right - window.box.left) / window.box.width;
      await write(0.6, end.clamp(0.0, 0.95));
      await rest();
    }
    expect(window.box.left, closeTo(first.left, 1e-6));
    final line = window.box.top - first.top;
    expect(line, closeTo(window.line, 1e-6));
    final step = window.linesAt(window.box.center)!.step;
    expect(line / step, closeTo((line / step).round(), 1e-6));
    expect(line, greaterThan(18));

    // Zoomed along a line, the next one begins where this one did.
    final start = window.box;
    await tester.tap(find.byTooltip('Ahead'));
    await rest();
    for (var i = 0; i < 4; i++) {
      await tester.tap(find.byTooltip('Larger'));
      await rest();
    }
    await tester.tap(find.byTooltip('New line'));
    await rest();
    expect(window.box.left, closeTo(start.left, 1e-6));
    for (var i = 0; i < 4; i++) {
      await tester.tap(find.byTooltip('Smaller'));
      await rest();
    }
    // Gone back by hand to correct something, it stays there.
    await write(0.3, 0.7);
    await tester.drag(panel, const Offset(200, 0));
    await rest();
    window.moveBy(const Offset(60, 0));
    await rest();
    await write(0.5, 0.6);
    final corrected = window.box;
    await rest();
    expect(window.box, corrected);

    // A finger on the page says where to write: lines begin there.
    final place = corner + const Offset(300, 200);
    await tester.tapAt(
      tester.getTopLeft(find.byType(PinViewport).first) +
          pages.camera.toScreen(place),
    );
    await rest();
    expect(window.box.contains(place), isTrue);
    final column = window.box;
    await tester.tap(find.byTooltip('Ahead'));
    await rest();
    expect(window.box.left, greaterThan(column.left));
    await tester.tap(find.byTooltip('New line'));
    await rest();
    expect(window.box.left, closeTo(column.left, 1e-6));
    expect(window.box.top, closeTo(column.top + line, 1e-6));

    // By its tab and its corner; a finger in the window scrolls it.
    var before = window.box;
    await tester.drag(
      find.byKey(const ValueKey('zoom window tab')),
      const Offset(-60, 40),
    );
    await rest();
    expect(window.box.left, lessThan(before.left));
    expect(window.box.top, greaterThan(before.top));
    before = window.box;
    await tester.drag(
      find.byKey(const ValueKey('zoom window corner')),
      const Offset(-50, 0),
    );
    await rest();
    expect(window.box.width, lessThan(before.width));
    expect(window.box.topLeft, before.topLeft);
    before = window.box;
    await tester.drag(panel, const Offset(0, -60));
    await rest();
    expect(window.box.top, greaterThan(before.top));
    final strokes = ink('pg_1').length;

    // While the pen writes, a hand on the page or on the tab moves nothing.
    final pen = await tester.startGesture(
      tester.getCenter(panel),
      kind: PointerDeviceKind.stylus,
    );
    final (origin, scale, box) = (
      pages.camera.origin,
      pages.camera.scale,
      window.box,
    );
    for (final at in [
      const Offset(700, 200),
      tester.getCenter(find.byKey(const ValueKey('zoom window tab'))),
      tester.getRect(panel).bottomRight - const Offset(60, 20),
    ]) {
      await tester.dragFrom(at, const Offset(40, 50));
    }
    expect((pages.camera.origin, pages.camera.scale), (origin, scale));
    expect(window.box, box);
    await pen.moveBy(const Offset(30, 0));
    await pen.up();
    await rest();
    expect(ink('pg_1'), hasLength(strokes + 1));

    // Past the last line, the next page; after that, nothing.
    for (var i = 0; i < 60 && ink('pg_2').isEmpty; i++) {
      await tester.tap(find.byTooltip('New line'));
      await rest();
      if (pages.layout.nearest(window.box.center)!.pageId == 'pg_2') {
        await settle(tester, () => notebook.loadedPage('pg_2') != null);
        await write(0.1, 0.3);
      }
    }
    expect(ink('pg_2'), hasLength(1));
    expect(
      pages.camera.visibleWorld.overlaps(window.box),
      isTrue,
      reason: 'the page follows',
    );
    for (var i = 0; i < 60; i++) {
      window.newLine();
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(window.newLine(), isFalse);

    // Off, it stays.
    await tester.tap(find.byTooltip('Goes on by itself: on'));
    await rest();
    before = window.box;
    await write(0.5, 0.95);
    await rest();
    expect(window.box, before);

    // Closed, its size is remembered.
    final width = window.box.width;
    await tester.tap(find.byTooltip('Close the zoom window'));
    await tester.pumpAndSettle();
    expect(find.byType(ZoomWindowPanel), findsNothing);
    expect(stows.pinZoomWindowWidth.value, closeTo(width, 1e-6));
    expect(width, greaterThan(ZoomWindow.narrowest));
    // It fits upright too.
    tester.view.physicalSize = const Size(768, 1024);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip(button));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(button));
    await tester.pumpAndSettle();
    expect(find.byType(ZoomWindowPanel), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    var saved = false;
    unawaited(pinNotebookStore.flushAll().whenComplete(() => saved = true));
    await settle(tester, () => saved);
    await tester.pump(const Duration(seconds: 5));
  });
}
