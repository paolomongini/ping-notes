import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/toolbar/color_bar.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/editor/lasso_controller.dart';
import 'package:ping_notes/pin/editor/lasso_overlay.dart';
import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/placed_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/sheets/post_it.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

import '../utils/test_mock_channel_handlers.dart';

StrokeElement _stroke(
  String id,
  List<Offset> line, {
  int color = 0xff000000,
  StrokeShape? shape,
  Json pen = const {},
}) => StrokeElement(
  id: id,
  tool: 'fountainPen',
  color: color,
  size: 2,
  pen: pen,
  shape: shape,
  points: Float32List.fromList([
    for (final point in line) ...[point.dx, point.dy, double.nan],
  ]),
);

List<Offset> _line(double x, double y) => [
  for (var i = 0; i <= 20; i++) Offset(x + i * 3, y),
];

final _elements = <PinElement>[
  const MarkdownElement(
    id: 'flow',
    layout: MarkdownLayout.flow,
    source: 'testo della pagina',
  ),
  _stroke('s1', _line(100, 100)),
  _stroke('s2', _line(100, 130), color: 0x80ff0000),
  _stroke('far', _line(400, 130)),
  const MarkdownElement(
    id: 'free',
    layout: MarkdownLayout.free,
    source: 'blocco',
    rect: PinRect(100, 150, 60),
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  test('elements moved and resized keep everything else', () {
    const transform = PlacedTransform(
      anchor: Offset(10, 10),
      scale: 2,
      shift: Offset(5, 0),
    );
    const newer = {'fromNewerPin': 1};
    final elements = <PinElement>[
      StrokeElement(
        id: 'a',
        tool: 'Highlighter',
        color: 0x64112233,
        size: 3,
        points: Float32List.fromList([10, 10, 0.5, 20, 30, double.nan]),
        pen: const {'taperStart': -1.0, 'taperEnd': 4.0, 'thinning': 0.5},
        extra: newer,
      ),
      _stroke('b', [], shape: const CircleShape(cx: 20, cy: 20, radius: 5)),
      _stroke('c', [], shape: const RectShape(PinRect(10, 20, 30, 40))),
      const ImageElement(
        id: 'd',
        asset: 'x.png',
        rect: PinRect(10, 20, 30, 40),
        extra: newer,
      ),
      const MarkdownElement(
        id: 'e',
        layout: MarkdownLayout.free,
        source: '**x**',
        rect: PinRect(10, 20, 30),
        extra: newer,
      ),
    ];
    for (final element in elements.cast<PlacedElement>()) {
      final moved = element.transformed(transform) as PlacedElement;
      expect(moved.isPlaced, isTrue);
      expect(moved.id, element.id);
      expect(moved.extra, element.extra);
      final box = transform.applyToRect(element.boundsWith(7));
      final now = moved.boundsWith(14);
      expect((now.topLeft - box.topLeft).distance, lessThan(1e-3));
      expect((now.bottomRight - box.bottomRight).distance, lessThan(1e-3));
      // What is written can be read back.
      expect(standardElements.decode(moved.toJson()).toJson(), moved.toJson());
      expect(moved.toJson().keys, containsAll(element.toJson().keys));
    }
    final stroke = (elements.first as StrokeElement).transformed(transform);
    expect(stroke.size, 6);
    expect(stroke.points[2], 0.5);
    expect(stroke.points[5], isNaN);
    expect(stroke.pen, {'taperStart': -1.0, 'taperEnd': 8.0, 'thinning': 0.5});
    expect(stroke.withColor(0xffabcdef).color, 0x64abcdef);
    final text = (elements.last as MarkdownElement).transformed(transform);
    expect(text.fontSize, 22);
    final free = elements.last as MarkdownElement;
    expect(free.allowedScale(1e6), closeTo(96 / 11, 1e-9));
    expect(free.allowedScale(0.01), closeTo(4 / 11, 1e-9));
    expect(
      (elements.last as MarkdownElement)
          .transformed(const PlacedTransform(scale: 1e6))
          .fontSize,
      MarkdownElement.maxFontSize,
    );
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
          '/pin_lasso_test_${DateTime.now().microsecondsSinceEpoch}';
      folder = Directory('${FileManager.documentsDirectory}$relative')
        ..createSync(recursive: true);
      path = '$relative/Quaderno.ping';
      await createNotebook(
        parent: folder,
        title: 'Quaderno',
        build: (_) async => (
          pages: [
            for (var i = 1; i <= 3; i++)
              PageData(
                id: 'pg_$i',
                size: PageSize.a4Portrait,
                elements: i == 1 ? _elements : const [],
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

    testWidgets('lasso: pick, move, resize, recolor, copy, other page', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1500, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      final notebook = view.widget.notebook;
      view.camera.zoomAt(const Offset(750, 0), 0.6);
      await tester.pumpAndSettle();
      Offset at(String page, double x, double y) =>
          tester.getTopLeft(find.byType(PinViewport)) +
          view.camera.toScreen(
            view.layout.slotOf(page)!.rect.topLeft + Offset(x, y),
          );
      T element<T extends PinElement>(String id, [String page = 'pg_1']) =>
          notebook.loadedPage(page)!.elements.firstWhere((e) => e.id == id)
              as T;
      List<String> ids(String page) => [
        for (final e in notebook.loadedPage(page)?.elements ?? <PinElement>[])
          e.id,
      ];
      Offset start(String id, [String page = 'pg_1']) {
        final points = element<StrokeElement>(id, page).points;
        return Offset(points[0], points[1]);
      }

      final before = notebook.loadedPage('pg_1')!;
      Future<void> path(List<Offset> points, {bool cancel = false}) async {
        final gesture = await tester.startGesture(
          points.first,
          kind: PointerDeviceKind.mouse,
        );
        for (var i = 1; i < points.length; i++) {
          for (var k = 1; k <= 8; k++) {
            await gesture.moveTo(Offset.lerp(points[i - 1], points[i], k / 8)!);
            await tester.pump(const Duration(milliseconds: 8));
          }
        }
        if (cancel) {
          await gesture.cancel();
        } else {
          await gesture.up();
        }
        await tester.pumpAndSettle();
      }

      Future<void> loopAll() => path([
        at('pg_1', 90, 90),
        at('pg_1', 180, 90),
        at('pg_1', 180, 190),
        at('pg_1', 90, 190),
      ]);

      await tester.tap(find.byTooltip('Lasso: circle to select'));
      await tester.pumpAndSettle();

      // A loop picks what is inside: not the page's text, nor what is far.
      await loopAll();
      expect(find.byTooltip('Duplicate'), findsOneWidget);
      await shot(tester, 'lazo');

      // Dragging from inside moves it all: one undo step.
      await path([at('pg_1', 130, 115), at('pg_1', 230, 165)]);
      for (final (id, y) in [('s1', 150.0), ('s2', 180.0)]) {
        expect((start(id) - Offset(200, y)).distance, lessThan(1));
      }
      expect(element<MarkdownElement>('free').rect!.x, closeTo(200, 1));
      expect(start('far'), const Offset(400, 130));
      expect(ids('pg_1'), [for (final e in before.elements) e.id]);
      notebook.undo();
      await tester.pumpAndSettle();
      expect(notebook.loadedPage('pg_1'), same(before));

      // The palm during a drag of the pen neither picks nor lets go.
      final lasso = tester.widget<LassoMenu>(find.byType(LassoMenu)).lasso;
      final drag = await tester.startGesture(
        at('pg_1', 130, 115),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(at('pg_1', 200, 200));
      await tester.pump();
      final picked = lasso.selection;
      lasso
        ..tap('pg_1', const Offset(430, 130), 1)
        ..tap('pg_1', const Offset(300, 600), 1);
      expect(lasso.selection, picked);
      expect(lasso.live, isNotNull);
      await drag.cancel();
      await tester.pumpAndSettle();

      // A click in the box picks what is there, or nothing.
      await tester.tapAt(at('pg_1', 130, 130), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(lasso.selection!.ids, {'s2'});
      await loopAll();
      await tester.tapAt(at('pg_1', 130, 115), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(lasso.selection, isNull);
      await loopAll();

      // A dot can be moved, not only made bigger.
      final dot = LassoController.cornerOf(
        const Rect.fromLTWH(50, 50, 2, 2),
        1,
      );
      expect(dot.contains(const Offset(51, 51)), isFalse);

      // A cancelled drag changes nothing, and nothing stays hidden.
      await path([at('pg_1', 130, 115), at('pg_1', 300, 300)], cancel: true);
      expect(notebook.loadedPage('pg_1'), same(before));
      expect(find.byTooltip('Duplicate'), findsOneWidget);

      // The color: what is transparent stays so. A drag that is let go
      // where it began is not a change.
      final colors = tester.widget<ColorBar>(find.byType(ColorBar));
      colors.setColor(const Color(0xff00ff00));
      await tester.pumpAndSettle();
      expect(element<StrokeElement>('s1').color, 0xff00ff00);
      expect(element<StrokeElement>('s2').color, 0x8000ff00);
      expect(element<StrokeElement>('far').color, 0xff000000);
      notebook.undo();
      await tester.pumpAndSettle();
      expect(notebook.loadedPage('pg_1'), same(before));

      await tester.tap(find.byTooltip('Duplicate'));
      await tester.pumpAndSettle();
      expect(ids('pg_1'), hasLength(8));
      notebook.undo();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Duplicate'), findsNothing, reason: 'gone');

      // A tap picks one; the corner makes it bigger.
      await tester.tapAt(at('pg_1', 130, 100), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await path([at('pg_1', 166, 106), at('pg_1', 228, 106)]);
      final big = element<StrokeElement>('s1');
      expect(big.size, closeTo(4, 0.1));
      expect(big.points[big.points.length - 3], closeTo(222, 2));

      // To the page below, where the pointer is.
      final to = view.layout.slotOf('pg_2')!.rect;
      view.camera.jumpTo(to.top - 200);
      await tester.pumpAndSettle();
      await settle(tester, () => notebook.loadedPage('pg_2') != null);
      notebook.updateElements('pg_1', [
        big.transformed(const PlacedTransform(shift: Offset(0, 700))),
      ]);
      await tester.pumpAndSettle();
      await path([at('pg_1', 150, 800), at('pg_2', 150, 60)]);
      expect(ids('pg_1'), isNot(contains('s1')));
      expect(ids('pg_2'), ['s1']);
      expect(start('s1', 'pg_2').dy, closeTo(60, 2));
      await shot(tester, 'lazo_altra_pagina');

      // Copied, pasted, deleted, with the keyboard.
      Future<void> control(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      await control(LogicalKeyboardKey.keyC);
      await control(LogicalKeyboardKey.keyV);
      expect(ids('pg_2'), hasLength(2));
      expect(ids('pg_2').toSet(), hasLength(2), reason: 'a new id');
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(ids('pg_2'), ['s1']);
      await control(LogicalKeyboardKey.keyZ);
      expect(ids('pg_2'), hasLength(2));

      // Closing the sheet it is on lets go of it: Canc must not delete what
      // is not seen.
      final sheets = view.widget.sheets!;
      final note = addPostItAt(notebook, 'pg_2', const Offset(300, 60));
      notebook.addElements(note, [_stroke('on_note', _line(50, 80))]);
      await tester.pumpAndSettle();
      await tester.tapAt(at(note, 70, 80), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(lasso.selection!.pageId, note);
      await tester.tapAt(at(note, 20, 7), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(sheets.isLifted(note), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      expect(ids(note), ['on_note']);

      // Another tool lets go of it.
      await tester.tapAt(at('pg_2', 150, 60), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Duplicate'), findsOneWidget);
      await tester.tap(
        find.byTooltip('Ballpoint pen (hold or right-click for others)'),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Duplicate'), findsNothing);
      expect(tester.takeException(), isNull);
      expect(LassoController.canPaste, isTrue);

      final saved = [
        for (final e in notebook.loadedPage('pg_2')!.elements) e.toJson(),
      ];
      await close(tester);
      await open(tester);
      final again = tester
          .state<PinViewportState>(find.byType(PinViewport))
          .widget
          .notebook;
      again.page('pg_2').ignore();
      await settle(tester, () => again.loadedPage('pg_2') != null);
      final page = again.loadedPage('pg_2');
      expect([for (final e in page!.elements) e.toJson()], saved);
      await close(tester);
    });
  });
}
