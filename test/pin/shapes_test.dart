import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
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
import 'package:ping_notes/pin/editor/ink_controller.dart';
import 'package:ping_notes/pin/editor/shapes.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_render.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

import '../utils/test_mock_channel_handlers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  test('freehand strokes become the shape they look like', () {
    final random = Random(1);
    Offset wobble(double size) =>
        Offset(random.nextDouble() - 0.5, random.nextDouble() - 0.5) * size;
    // Quick strokes: few points, corners off by some points.
    List<Offset> closed(List<Offset> corners) {
      final start = random.nextInt(corners.length);
      final turned = [
        for (var i = 0; i <= corners.length; i++)
          corners[(i + start) % corners.length] + wobble(8),
      ];
      return [
        for (var i = 0; i + 1 < turned.length; i++)
          for (var k = 0; k < 6; k++)
            Offset.lerp(turned[i], turned[i + 1], k / 6)! + wobble(1.5),
        turned.last,
      ];
    }

    List<Offset> round(double width, double height, [double turn = 1]) => [
      for (var i = 0; i <= 20; i++)
        Offset(
              cos(2 * pi * turn * i / 20) * width / 2,
              sin(2 * pi * turn * i / 20) * height / 2,
            ) +
            wobble(2),
    ];

    for (var i = 0; i < 50; i++) {
      final width = 50 + random.nextDouble() * 150;
      expect(
        DrawnShape.recognize(
          closed([
            Offset.zero,
            Offset(width, 0),
            Offset(width, 70),
            const Offset(0, 70),
          ]),
        )?.shape,
        isA<RectShape>(),
      );
      expect(
        DrawnShape.recognize(
          closed([
            Offset(width / 2, 0),
            Offset(width, 90),
            const Offset(0, 90),
          ]),
        )?.line,
        hasLength(4),
      );
      expect(DrawnShape.recognize(round(80, 72))?.shape, isA<CircleShape>());
      final oval = DrawnShape.recognize(round(160, 80))!;
      expect(oval.shape, isNull);
      expect(oval.line, hasLength(49));
      // An open curve stays as drawn.
      expect(DrawnShape.recognize(round(80, 80, 0.7)), isNull);
    }
    // Ending exactly where it began, and flat ones around a line of text.
    const corners = [
      Offset.zero,
      Offset(200, 0),
      Offset(200, 25),
      Offset(0, 25),
    ];
    expect(
      DrawnShape.recognize([...corners, Offset.zero])?.shape,
      isA<RectShape>(),
    );
    expect(
      DrawnShape.recognize([...corners, const Offset(-6, 1)])?.shape,
      isA<RectShape>(),
    );
    final star = [
      for (var i = 0; i < 5; i++)
        Offset.fromDirection(-pi / 2 + i * 4 * pi / 5, 50),
    ];
    expect(
      DrawnShape.recognize([...star, star.first])?.line,
      hasLength(greaterThan(5)),
    );
    // Nor do strokes without length crash.
    expect(DrawnShape.recognize(const []), isNull);
    expect(DrawnShape.recognize(const [Offset(5, 5), Offset(5, 5)]), isNull);
  });

  test('shapes keep their corners when zoomed out', () async {
    for (final kind in [ShapeKind.triangle, ShapeKind.arrow]) {
      final shape = DrawnShape.between(
        kind,
        const Offset(20, 30),
        const Offset(170, 175),
        penSize: 3,
      );
      final recorder = ui.PictureRecorder();
      InkPainter(
        strokes: [
          StrokeElement(
            id: 's',
            tool: 'ShapePen',
            color: 0xff000000,
            size: 3,
            pressure: false,
            pen: const {'smoothing': 0, 'streamline': 0},
            points: Float32List.fromList([
              for (final p in shape.points) ...[p.dx, p.dy, double.nan],
            ]),
          ),
        ],
        pageWidth: 200,
        scale: 0.5,
      ).paint(Canvas(recorder), const Size(200, 200));
      final image = await recorder.endRecording().toImage(200, 200);
      final pixels = (await image.toByteData())!;
      for (final corner in shape.line) {
        final at = (corner.dy.floor() * 200 + corner.dx.floor()) * 4;
        expect(
          pixels.getUint8(at + 3),
          greaterThan(80),
          reason: '$kind at $corner',
        );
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
          '/pin_shapes_test_${DateTime.now().microsecondsSinceEpoch}';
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
                elements: const [],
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

    testWidgets('shapes: drag, recognize, erase, cancel, undo', (tester) async {
      tester.view.physicalSize = const Size(1500, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      final notebook = view.widget.notebook;
      List<StrokeElement> strokes() => notebook
          .loadedPage('pg_1')!
          .elements
          .whereType<StrokeElement>()
          .toList();
      Offset at(Offset point) =>
          tester.getTopLeft(find.byType(PinViewport)) +
          view.camera.toScreen(
            view.layout.slotOf('pg_1')!.rect.topLeft + point,
          );
      Future<TestGesture> draw(List<Offset> points) async {
        final gesture = await tester.startGesture(
          at(points.first),
          kind: PointerDeviceKind.stylus,
        );
        for (var i = 1; i < points.length; i++) {
          for (var k = 1; k <= 8; k++) {
            await gesture.moveTo(
              at(Offset.lerp(points[i - 1], points[i], k / 8)!),
            );
            await tester.pump(const Duration(milliseconds: 8));
          }
        }
        return gesture;
      }

      Future<void> drawn(List<Offset> points) async {
        await (await draw(points)).up();
        await tester.pumpAndSettle();
      }

      Future<void> pick(String tooltip) async {
        await tester.ensureVisible(find.byTooltip(tooltip));
        await tester.tap(find.byTooltip(tooltip));
        await tester.pumpAndSettle();
      }

      Future<void> shape(String label) async {
        await pick('Which shape');
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      // Under the pens; off at first.
      expect(find.byTooltip('Which shape'), findsNothing);
      await tester.longPress(
        find.byTooltip('Ballpoint pen (hold or right-click for others)'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Shapes'));
      await tester.pumpAndSettle();

      // Ready-made shapes, from corner to corner.
      await shape('Rectangle');
      await drawn(const [Offset(200, 140), Offset(60, 60)]);
      final rect = (strokes().single.shape! as RectShape).rect;
      for (final (value, expected) in [
        (rect.x, 60),
        (rect.y, 60),
        (rect.width, 140),
        (rect.height!, 80),
      ]) {
        expect(value, closeTo(expected, 0.5));
      }
      await shape('Circle');
      await drawn(const [Offset(240, 60), Offset(320, 100)]);
      final circle = strokes().last.shape! as CircleShape;
      expect(circle.cx, closeTo(280, 0.5));
      expect(circle.cy, closeTo(100, 0.5));
      expect(circle.radius, closeTo(40, 0.5));
      await shape('Line');
      await drawn(const [Offset(360, 60), Offset(520, 65)]);
      final line = strokes().last;
      expect(line.shape, isNull);
      expect(
        line.points[1],
        line.points[line.points.length - 2],
        reason: 'an almost level line becomes level',
      );
      await shape('Arrow');
      await drawn(const [Offset(360, 140), Offset(520, 90)]);
      await shape('Triangle');
      await drawn(const [Offset(60, 170), Offset(180, 260)]);
      expect(strokes(), hasLength(5));

      // A click draws nothing, nor does a drag the system cancels.
      await tester.tapAt(at(const Offset(300, 300)));
      final gesture = await draw(const [Offset(250, 300), Offset(300, 400)]);
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(strokes(), hasLength(5));

      // By hand: it becomes what it looks like; a scribble stays.
      await shape('Freehand');
      await drawn([
        for (var i = 0; i <= 24; i++)
          const Offset(280, 220) +
              Offset.fromDirection(2 * pi * i / 24, 38 + (i % 3).toDouble()),
      ]);
      expect(strokes().last.shape, isA<CircleShape>());
      await drawn(const [
        Offset(360, 180),
        Offset(362, 250),
        Offset(500, 252),
        Offset(498, 181),
        Offset(361, 180),
      ]);
      expect(strokes().last.shape, isA<RectShape>());
      await drawn(const [Offset(60, 300), Offset(62, 302)]);
      expect(strokes().last.shape, isNull);
      expect(strokes(), hasLength(8));

      // While drawing by hand, the shape shows after a moment.
      final preview = await draw([
        for (var i = 0; i <= 24; i++)
          const Offset(420, 285) +
              Offset.fromDirection(2 * pi * i / 24, 22 + (i % 4).toDouble()),
      ]);
      await tester.pump(const Duration(seconds: 1));
      final live = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((paint) => paint.painter)
          .whereType<LiveInkPainter>()
          .single
          .live;
      expect(live.value!.shape!.shape, isA<CircleShape>());
      await shot(tester, 'forme');
      await preview.cancel();
      await tester.pumpAndSettle();
      expect(live.value, isNull);
      expect(strokes(), hasLength(8));

      // One undo each, and the pen keeps its own color.
      expect(notebook.undo(), isTrue);
      expect(strokes(), hasLength(7));
      expect(strokes().every((s) => s.tool == 'ballpointPen'), isTrue);

      // The eraser takes a shape by its border, not from inside.
      await pick('Eraser');
      await drawn(const [Offset(120, 100), Offset(140, 105)]);
      expect(strokes(), hasLength(7));
      await drawn(const [Offset(113, 50), Offset(113, 70)]);
      expect(strokes(), hasLength(6));
      expect(strokes().first.shape, isA<CircleShape>());

      // Saved and read back.
      final saved = [for (final s in strokes()) s.toJson()];
      await close(tester);
      await open(tester);
      final again = tester
          .state<PinViewportState>(find.byType(PinViewport))
          .widget
          .notebook
          .loadedPage('pg_1')!
          .elements;
      expect([for (final e in again) e.toJson()], saved);
      await close(tester);
    });
  });
}
