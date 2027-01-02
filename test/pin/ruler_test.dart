import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/paper/paper.dart';
import 'package:ping_notes/pin/ruler/guide.dart';
import 'package:ping_notes/pin/ruler/ruler_controller.dart';
import 'package:ping_notes/pin/ruler/ruler_view.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

import '../utils/test_mock_channel_handlers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  test('a line covers all the way the pen went, always on the guide', () {
    final guide = LineGuide(const Offset(10, 20), const Offset(1, 0));
    expect(guide.extend(const Offset(50, 33)), [const Offset(50, 20)]);
    guide.extend(const Offset(150, 7));
    final line = guide.extend(const Offset(90, 20));
    expect(line.first, const Offset(50, 20));
    expect(line.last, const Offset(150, 20));
    expect(line.every((p) => p.dy == 20), isTrue);
    expect(guide.measure(), '3.5 cm');
    expect(guide.measure(square: 20), '3.5 cm  ·  5 s');
    expect(guide.measure(square: 100), '3.5 cm  ·  1 s');
  });

  test('arcs: on the circle, past the half turn, whole at the end', () {
    Offset on(double degrees, [double r = 100]) =>
        Offset.fromDirection(degrees * pi / 180, r);
    final guide = ArcGuide(Offset.zero, 50)..extend(on(1)); // as if from 0
    for (var at = 10.0; at <= 89; at += 5) {
      guide.extend(on(at));
    }
    var arc = guide.extend(on(89));
    expect(guide.degrees, 90);
    expect((arc.first - const Offset(50, 0)).distance, lessThan(1e-6));
    expect((arc.last - const Offset(0, 50)).distance, lessThan(1e-6));
    for (var at = 90.0; at <= 217; at += 8) {
      arc = guide.extend(on(at, 80));
    }
    expect(guide.measure(), '${guide.degrees.round()}°');
    expect(guide.degrees, closeTo(210, 2.1));
    expect(arc.every((p) => (p.distance - 50).abs() < 1e-6), isTrue);
    for (var at = 220.0; at <= 800; at += 8) {
      arc = guide.extend(on(at));
    }
    expect(guide.degrees, 360);
    expect((arc.first - arc.last).distance, lessThan(1e-6));
    // At the center there is no direction: nothing changes.
    expect(guide.extend(const Offset(0.1, 0)), arc);

    // The other way round.
    final back = ArcGuide(Offset.zero, 50)..extend(on(0));
    final short = back.extend(on(-44));
    expect(back.degrees, 45);
    expect((short.first - on(-45, 50)).distance, lessThan(1e-6));
  });

  group('following the paper', () {
    late ViewportCamera camera;
    late RulerController ruler;
    PaperLines? paper;

    setUp(() {
      camera = ViewportCamera()
        ..configure(
          const Size(1000, 800),
          const Rect.fromLTWH(0, 0, 1000, 5000),
        );
      paper = (corner: const Offset(3, 5), step: 20.0, columns: true);
      ruler = RulerController(camera: camera, linesAt: (_) => paper)
        ..show(RulerKind.ruler)
        ..setSnaps(snaps: true);
    });
    tearDown(() {
      ruler
        ..setSnaps(snaps: false)
        ..dispose();
      camera.dispose();
    });

    void turnTo(int angle) {
      for (var i = 0; i < 180 && ruler.angle != angle; i++) {
        ruler.wheel(camera.toScreen(ruler.ruler.center), -100);
      }
      expect(ruler.angle, angle);
    }

    /// How far the two lines are from the nearest line of the paper, along
    /// the way across the ruler.
    List<double> off(double step) {
      final place = ruler.ruler;
      return [
        for (final side in [place.above, place.below])
          () {
            final away =
                place.center + place.across * side - const Offset(3, 5);
            final at =
                (away.dx * place.across.dx + away.dy * place.across.dy) / step;
            return (at - at.round()).abs();
          }(),
      ];
    }

    test('both edges beside a line, flat, upright and at 45 degrees', () {
      for (final zoom in [1.0, 1.7]) {
        camera.zoomAt(const Offset(500, 400), zoom);
        for (final (angle, step) in [
          (0, 20.0),
          (45, 20 / sqrt2),
          (90, 20.0),
          (135, 20 / sqrt2),
        ]) {
          turnTo(angle);
          for (final distance in off(step)) {
            expect(distance, lessThan(1e-6), reason: '$angle at $zoom');
          }
          final place = ruler.ruler;
          // The line is not under the ruler.
          expect(place.below, greaterThan(place.halfWidth));
        }
        turnTo(20);
        expect(ruler.ruler.halfWidth * camera.scale, closeTo(36, 1e-6));
      }
    });

    test('at 30 and 60 degrees both lines go through crossings', () {
      for (final zoom in [0.4, 1.0, 1.7]) {
        camera.zoomAt(const Offset(500, 400), zoom / camera.scale);
        for (final angle in [30, 60, 120, 150]) {
          turnTo(angle);
          final place = ruler.ruler;
          expect(place.crossings, hasLength(2));
          for (final (i, side) in [place.above, place.below].indexed) {
            final at = (place.crossings[i] - const Offset(3, 5)) / 20;
            expect(at.dx, closeTo(at.dx.round(), 1e-6));
            expect(at.dy, closeTo(at.dy.round(), 1e-6));
            final away = place.crossings[i] - place.center;
            expect(
              away.dx * place.across.dx + away.dy * place.across.dy,
              closeTo(side, 1e-6),
              reason: '$angle at $zoom',
            );
          }
          expect(place.halfWidth * camera.scale, closeTo(36, 14));
          // Once there it stays.
          ruler
            ..dragStart(touch: true)
            ..dragEnd();
          expect((ruler.ruler.center - place.center).distance, lessThan(1e-6));
        }
      }
    });

    test('the wheel stops at easy angles, and is precise when slow', () {
      var now = Duration.zero;
      double turn(int notches, int milliseconds) {
        for (var i = 0; i < notches; i++) {
          now += Duration(milliseconds: milliseconds);
          ruler.wheel(camera.toScreen(ruler.ruler.center), -53, time: now);
        }
        return ruler.angle;
      }

      for (final snaps in [false, true]) {
        ruler
          ..setSnaps(snaps: snaps)
          ..setMeasure(20);
        now += const Duration(seconds: 1);
        // Quick: to 30, where a few notches more change nothing.
        expect(turn(5, 40), 30);
        expect(turn(3, 40), 30);
        expect(turn(20, 40), greaterThan(30));
        // Slow: every degree, also just beside an easy one.
        ruler.setMeasure(44);
        expect(turn(1, 500), 45);
        expect(turn(1, 500), 46);
        // Neither: a degree each, but 60 is still easy to hit.
        ruler.setMeasure(55);
        expect(turn(5, 150), 60);
        expect(turn(4, 150), 60);
        expect(turn(1, 150), 61);
        // Round past the end.
        ruler.setMeasure(178);
        now += const Duration(seconds: 1);
        expect(turn(4, 40), 0);
      }
    });

    test('the measure is out of the way of the pen', () {
      // In the ruler, along it, never upside down.
      for (final angle in [0.0, 30.0, 90.0, 91.0, 135.0, 179.0]) {
        ruler.setMeasure(angle);
        final place = ruler.measurePlace!, body = ruler.ruler;
        expect(cos(place.turn), greaterThan(-1e-6), reason: '$angle');
        expect(
          (sin(place.turn) * body.along.dx - cos(place.turn) * body.along.dy)
              .abs(),
          lessThan(1e-6),
        );
        expect(place.size.height, lessThan(body.halfWidth * 2 * camera.scale));
      }

      // In the protractor, off its center; outside if there is no room.
      ruler
        ..setSnaps(snaps: false)
        ..show(RulerKind.protractor);
      for (final radius in [0.5, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 9.0]) {
        ruler.setMeasure(radius);
        final box = ruler.measurePlace!.bounds;
        final center = camera.toScreen(ruler.protractor.center);
        final edge = ruler.protractor.radius * camera.scale;
        final corners = [
          box.topLeft,
          box.topRight,
          box.bottomLeft,
          box.bottomRight,
        ].map((corner) => (corner - center).distance);
        expect(box.inflate(10).contains(center), isFalse);
        final isInside = corners.every((distance) => distance < edge - 20);
        final nearest = Offset(
          center.dx.clamp(box.left, box.right),
          center.dy.clamp(box.top, box.bottom),
        );
        final isOutside = (nearest - center).distance > edge + 28;
        expect(isInside || isOutside, isTrue, reason: '$radius cm');
        expect(isInside, radius >= 5, reason: '$radius cm');
      }
    });

    test('outside, the measure is on the side away from the middle', () {
      ruler
        ..setSnaps(snaps: false)
        ..show(RulerKind.protractor)
        ..setMeasure(1);
      final view = Offset.zero & camera.viewSize;
      void moveTo(Offset screen) => ruler
        ..dragStart(touch: false)
        ..drag(
          focal: Offset.zero,
          by: screen - camera.toScreen(ruler.protractor.center),
          rotation: 0,
          zoom: 1,
        )
        ..dragEnd();
      for (final (at, right, down) in [
        (const Offset(700, 200), 1, -1),
        (const Offset(300, 200), -1, -1),
        (const Offset(300, 600), -1, 1),
        (const Offset(700, 600), 1, 1),
      ]) {
        moveTo(at);
        final away = ruler.measurePlace!.center - at;
        expect(away.dx.sign, right, reason: '$at');
        expect(away.dy.sign, down, reason: '$at');
      }
      // In the corners and along the sides there is less room.
      for (final at in [
        const Offset(990, 10),
        const Offset(5, 795),
        const Offset(990, 400),
        const Offset(500, 5),
        const Offset(500, 400),
      ]) {
        moveTo(at);
        final box = ruler.measurePlace!.bounds;
        expect(view.expandToInclude(box), view, reason: '$at');
      }
    });

    test('a typed measure is exact, until it is turned or resized', () {
      Offset middle() => camera.toScreen(ruler.ruler.center);
      ruler.setMeasure(22.5);
      expect(ruler.measureText, ['22.5°']);
      ruler.wheel(middle(), -100);
      expect(ruler.angle, 23);
      ruler.setMeasure(210);
      expect(ruler.angle, 30);
      ruler.setMeasure(179.999);
      expect(ruler.angle, 0);

      ruler
        ..show(RulerKind.protractor)
        ..setMeasure(3.25);
      expect(ruler.protractor.radius, closeTo(3.25 * 72 / 2.54, 1e-9));
      expect(ruler.measureText, ['r 3.25 cm', '4.6 s']);
      // Moved it is still so, and on a crossing.
      ruler
        ..dragStart(touch: true)
        ..drag(
          focal: Offset.zero,
          by: const Offset(33, 0),
          rotation: 0,
          zoom: 1,
        )
        ..dragEnd();
      expect(ruler.measure, closeTo(3.25, 1e-9));
      expect((ruler.protractor.center.dx - 3) % 20, closeTo(0, 1e-9));
      ruler.wheel(camera.toScreen(ruler.protractor.center), -100);
      expect(ruler.protractor.radius % 20, closeTo(0, 1e-9));
    });

    test('on ruled paper only when flat; on blank paper never', () {
      paper = (corner: const Offset(0, 5), step: 20.0, columns: false);
      expect(off(20), everyElement(lessThan(1e-6)));
      turnTo(90);
      expect(ruler.ruler.halfWidth * camera.scale, closeTo(36, 1e-6));
      paper = null;
      turnTo(0);
      expect(ruler.ruler.halfWidth * camera.scale, closeTo(36, 1e-6));
    });

    test('the protractor: on a crossing, as wide as whole squares', () {
      ruler.show(RulerKind.protractor);
      final (:center, :radius) = ruler.protractor;
      expect((center.dx - 3) % 20, closeTo(0, 1e-9));
      expect((center.dy - 5) % 20, closeTo(0, 1e-9));
      expect(radius % 20, 0);
      ruler.wheel(camera.toScreen(center), -100);
      expect(ruler.protractor.radius, radius + 20);
      for (var i = 0; i < 100; i++) {
        ruler.wheel(camera.toScreen(center), 100);
      }
      expect(ruler.protractor.radius, 20, reason: 'never nothing');
    });

    test('moved, it follows the fingers; let go, it goes to its place', () {
      void drag(Offset by, {double degrees = 0, double zoom = 1}) => ruler.drag(
        focal: const Offset(500, 400),
        by: by,
        rotation: -degrees * pi / 180,
        zoom: zoom,
      );
      ruler.dragStart(touch: true);
      final start = ruler.shownRuler.center;
      for (var i = 1; i <= 7; i++) {
        drag(const Offset(0, 1));
        expect(ruler.shownRuler.center.dy, closeTo(start.dy + i, 1e-9));
        expect(off(20), everyElement(lessThan(1e-6)));
        expect(ruler.isLoose, isTrue);
      }
      // A second finger comes and goes: nothing jumps.
      final before = ruler.shownRuler.center;
      ruler.dragStart(touch: true);
      expect(ruler.shownRuler.center, before);
      drag(Offset.zero, degrees: 44);
      expect(ruler.shownRuler.along.direction, closeTo(-44 * pi / 180, 1e-9));
      expect(ruler.angle, 45);
      final to = ruler.ruler;
      ruler.dragEnd();
      expect(ruler.isLoose, isFalse);
      expect((ruler.shownRuler.center - to.center).distance, lessThan(1e-6));
      expect(off(20 / sqrt2), everyElement(lessThan(1e-6)));

      ruler
        ..show(RulerKind.protractor)
        ..dragStart(touch: true);
      final radius = ruler.shownProtractor.radius;
      drag(const Offset(3, 2), zoom: 1.01);
      expect(ruler.shownProtractor.radius, closeTo(radius * 1.01, 1e-9));
      expect(ruler.protractor.radius, radius);

      // The pen draws on the dashes, also while a finger holds it.
      final guide =
          ruler.startGuide(ruler.shownProtractor.center + Offset(radius, 0))!
              as ArcGuide;
      expect(guide.center, ruler.protractor.center);
      expect(ruler.shownProtractor, ruler.protractor);
      ruler
        ..endGuide()
        ..dragEnd();

      // On blank paper there is no place to go to.
      paper = null;
      ruler.dragStart(touch: true);
      drag(const Offset(5, 5));
      expect(ruler.isLoose, isFalse);
      ruler.dragEnd();
    });

    test('fingers: easy angles, and the others one by one', () {
      ruler.setSnaps(snaps: false);
      void turn(double degrees) => ruler
        ..dragStart(touch: true)
        ..drag(
          focal: const Offset(500, 400),
          by: Offset.zero,
          rotation: -degrees * pi / 180,
          zoom: 1,
        )
        ..dragEnd();
      turn(44);
      expect(ruler.angle, 45);
      turn(-3);
      expect(ruler.angle, 42);
      turn(-43);
      expect(ruler.angle, 0);
      turn(-20);
      expect(ruler.angle, 160);
    });
  });

  group('the notebook screen', () {
    late Directory folder;
    late String path;
    final boundary = GlobalKey();

    setUpAll(() async {
      await FileManager.init(shouldWatchRootDirectory: false);
      await stows.recentFiles.waitUntilRead();
    });

    setUp(() async {
      stows.pinSidebarOpen.value = false;
      stows.pinViewPositions.value = '{}';
      stows.pinRulerSnaps.value = false;
      final relative =
          '/pin_ruler_test_${DateTime.now().microsecondsSinceEpoch}';
      folder = Directory('${FileManager.documentsDirectory}$relative')
        ..createSync(recursive: true);
      path = '$relative/Quaderno.ping';
      await createNotebook(
        parent: folder,
        title: 'Quaderno',
        build: (_) async => (
          pages: [
            PageData(
              id: 'pg_1',
              size: PageSize.a4Portrait,
              background: const PatternBackground(pattern: 'grid'),
            ),
          ],
          settings: <String, Object?>{},
        ),
      );
    });

    tearDown(() {
      stows.pinRulerSnaps.value = false;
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

    testWidgets('the ruler and the protractor guide the pen', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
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
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      final notebook = view.widget.notebook;
      await settle(tester, () => notebook.loadedPage('pg_1') != null);
      await tester.pump();
      final ruler = tester
          .widget<RulerGestures>(find.byType(RulerGestures))
          .ruler;
      final lines = PaperPainter.of(
        notebook.loadedPage('pg_1')!.background,
        page: PageSize.a4Portrait,
        settings: notebook.outline.settings,
      )!.lines!;
      final camera = view.camera;
      Offset global(Offset world) =>
          tester.getTopLeft(find.byType(PinViewport)) + camera.toScreen(world);
      List<Offset> lastLine() {
        final points =
            (notebook.loadedPage('pg_1')!.elements.last as StrokeElement)
                .points;
        return [
          for (var i = 0; i < points.length; i += 3)
            Offset(points[i], points[i + 1]),
        ];
      }

      Future<TestGesture> draw(
        List<Offset> path, {
        PointerDeviceKind kind = PointerDeviceKind.stylus,
      }) async {
        final pen = await tester.startGesture(global(path.first), kind: kind);
        for (final to in path.skip(1)) {
          await pen.moveTo(global(to));
          await tester.pump(const Duration(milliseconds: 16));
        }
        return pen;
      }

      int count() => notebook.loadedPage('pg_1')!.elements.length;
      Finder button(String name) =>
          find.byTooltip('$name (hold or right-click for others)');

      // Held, the button offers the protractor and the paper's lines.
      await tester.longPress(button('Ruler'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Snap to the paper'));
      await tester.pumpAndSettle();
      await tester.tap(button('Ruler'));
      await tester.pumpAndSettle();
      expect(ruler.shown, RulerKind.ruler);

      // A pen beside the lower edge draws on the line of the squares, as
      // crooked as the hand is.
      final corner = view.layout.slotOf('pg_1')!.rect.topLeft;
      var place = ruler.ruler;
      final edge = place.center + place.across * place.below;
      var pen = await draw([
        edge + const Offset(-80, 6),
        edge + const Offset(0, -2),
        edge + const Offset(90, 9),
      ]);
      await shot(tester, 'ruler');
      await pen.up();
      await tester.pumpAndSettle();
      expect(count(), 1);
      for (final point in lastLine()) {
        final row = (point.dy - lines.corner.dy) / lines.step;
        expect(row, closeTo(row.round(), 1e-4));
      }
      expect(lastLine().last.dx - lastLine().first.dx, closeTo(170, 0.1));
      // A cancelled one leaves nothing.
      pen = await draw([edge, edge + const Offset(50, 0)]);
      await pen.cancel();
      await tester.pumpAndSettle();
      expect(count(), 1);
      expect(ruler.guide, isNull);

      // One finger moves it, two turn it; the page stays still.
      final origin = camera.origin;
      final finger = await tester.startGesture(global(place.center));
      await finger.moveBy(const Offset(0, 100));
      await tester.pump();
      expect(ruler.ruler.center.dy, greaterThan(place.center.dy));
      final other = await tester.startGesture(
        global(ruler.ruler.center) + const Offset(150, 0),
        pointer: 9,
      );
      for (var i = 0; i < 15; i++) {
        await other.moveBy(const Offset(-4, -10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await shot(tester, 'ruler_dragged');
      await finger.up();
      await other.up();
      await tester.pumpAndSettle();
      expect(ruler.angle, inInclusiveRange(40, 75));
      expect(camera.origin, origin);

      // The wheel: one degree at a time, and the page does not scroll.
      final mouse = TestPointer(20, PointerDeviceKind.mouse);
      final before = ruler.angle;
      await tester.sendEventToBinding(mouse.hover(global(ruler.ruler.center)));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 53)));
      await tester.pump();
      expect(ruler.angle, before - 1);
      expect(camera.origin, origin);
      // With Ctrl it still zooms.
      final (scale, angle) = (camera.scale, ruler.angle);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -53)));
      await tester.pump();
      expect(camera.scale, greaterThan(scale));
      expect(ruler.angle, angle);
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 53)));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      // A tap on the angle, also of the pen: it is typed.
      Future<void> type(
        String value, {
        PointerDeviceKind kind = PointerDeviceKind.touch,
      }) async {
        final at =
            tester.getTopLeft(find.byType(PinViewport)) +
            ruler.measurePlace!.center;
        // A double click opens it once.
        await tester.tapAt(at, kind: kind);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tapAt(at, kind: kind);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), value);
        await tester.pump();
        await shot(tester, 'typed');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNothing);
      }

      final drawn = count();
      await type('12,5', kind: PointerDeviceKind.stylus);
      expect(ruler.angle, 12.5);
      await type('30');
      expect(ruler.angle, 30);
      expect(count(), drawn, reason: 'the pen did not draw');
      await shot(tester, 'ruler_30');
      await type('90');
      pen = await draw([
        ruler.ruler.center + ruler.ruler.across * ruler.ruler.below,
        ruler.ruler.center +
            ruler.ruler.across * ruler.ruler.below +
            const Offset(0, 90),
      ]);
      await shot(tester, 'ruler_90');
      await pen.cancel();
      await tester.pumpAndSettle();
      await type('30');

      // Far from it the pen is free.
      place = ruler.ruler;
      pen = await draw([
        place.center + place.across * 120,
        place.center + place.across * 120 + const Offset(30, 30),
        place.center + place.across * 120 + const Offset(60, 0),
      ]);
      expect(ruler.guide, isNull);
      await pen.up();
      await tester.pumpAndSettle();

      // The protractor: an arc of a quarter, around a crossing.
      await tester.longPress(button('Ruler'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Protractor'));
      await tester.pumpAndSettle();
      final (:center, :radius) = ruler.protractor;
      pen = await draw([
        for (var at = 0; at <= 90; at += 6)
          center + Offset.fromDirection(-at * pi / 180, radius + 4),
      ], kind: PointerDeviceKind.mouse);
      expect(ruler.guide!.measure(), '90°');
      await shot(tester, 'protractor');
      await pen.up();
      await tester.pumpAndSettle();
      for (final point in lastLine()) {
        expect((point + corner - center).distance, closeTo(radius, 1e-3));
      }
      for (final end in [lastLine().first, lastLine().last]) {
        final at = (end - lines.corner) / lines.step;
        expect(at.dx, closeTo(at.dx.round(), 1e-4));
        expect(at.dy, closeTo(at.dy.round(), 1e-4));
      }
      notebook.undo();
      await tester.pumpAndSettle();
      expect(count(), 2);

      // Resized: the dashes are whole squares.
      final one = await tester.startGesture(
        global(center) - const Offset(60, 0),
        pointer: 31,
      );
      final two = await tester.startGesture(
        global(center) + const Offset(60, 0),
        pointer: 32,
      );
      for (var i = 0; i < 9; i++) {
        await two.moveBy(const Offset(4, 1));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(ruler.isLoose, isTrue);
      await shot(tester, 'protractor_dragged');
      await one.up();
      await two.up();
      await tester.pumpAndSettle();
      expect(ruler.isLoose, isFalse);
      expect(ruler.shownProtractor.radius, greaterThan(radius));

      // With the snap on it is asked in squares.
      await type('4', kind: PointerDeviceKind.mouse);
      expect(ruler.protractor.radius, closeTo(4 * lines.step, 1e-6));
      await shot(tester, 'protractor_small');
      await tester.tapAt(
        tester.getTopLeft(find.byType(PinViewport)) +
            ruler.measurePlace!.center,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('cm'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '3');
      await tester.tap(find.byTooltip('Done'));
      await tester.pumpAndSettle();
      expect(ruler.measure, closeTo(3, 1e-9));

      // Put away, the pen is free again.
      await tester.tap(button('Protractor'));
      await tester.pumpAndSettle();
      expect(ruler.shown, isNull);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      var saved = false;
      unawaited(pinNotebookStore.flushAll().whenComplete(() => saved = true));
      await settle(tester, () => saved);
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
