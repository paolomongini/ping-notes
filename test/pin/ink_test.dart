import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/pin/editor/ink_controller.dart';
import 'package:saber/pin/editor/pin_tools.dart';
import 'package:saber/pin/elements/stroke/stroke_element.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';
import 'package:saber/pin/viewport/viewport_camera.dart';

void main() {
  FlavorConfig.setup();

  late OpenNotebook notebook;
  late PinToolState tools;
  late InkController ink;
  late ViewportCamera camera;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    notebook = OpenNotebook(
      outline: NotebookOutline(
        id: 'nb',
        title: 't',
        chapters: [
          Chapter(id: 'ch', title: 't', items: [const PageRef('pg_1')]),
        ],
      ),
      loadPage: (id) async => PageData(id: id, size: PageSize.a4Portrait),
      knownPageSizes: {'pg_1': PageSize.a4Portrait},
    );
    await notebook.page('pg_1');
    tools = PinToolState();
    ink = InkController(notebook: notebook, tools: tools);
    camera = ViewportCamera();
    addTearDown(() {
      ink.dispose();
      tools.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: PinViewport(notebook: notebook, camera: camera, input: ink),
      ),
    );
  }

  List<StrokeElement> strokes() =>
      notebook.loadedPage('pg_1')!.elements.whereType<StrokeElement>().toList();

  /// A drag through the middle of the page with [kind] and [buttons].
  Future<void> drag(
    WidgetTester tester, {
    PointerDeviceKind kind = PointerDeviceKind.stylus,
    int buttons = kPrimaryButton,
    double pressure = 0.5,
    Offset from = const Offset(300, 400),
    Offset to = const Offset(500, 450),
  }) async {
    final gesture = await tester.startGesture(
      from,
      kind: kind,
      buttons: buttons,
    );
    for (var i = 1; i <= 10; i++) {
      await gesture.moveTo(Offset.lerp(from, to, i / 10)!);
    }
    await gesture.up();
    // Let double-tap timers and scroll inertia finish.
    await tester.pumpAndSettle();
  }

  testWidgets('a pen stroke becomes one element, in page points', (
    tester,
  ) async {
    await pump(tester);
    await drag(tester);
    final added = strokes();
    expect(added, hasLength(1));
    final stroke = added.single;
    expect(stroke.tool, 'ballpointPen');
    expect(stroke.pointCount, greaterThanOrEqualTo(10));
    // The first point is where the pen went down, converted to the page.
    final world = camera.toWorld(const Offset(300, 400));
    expect(stroke.points[0], closeTo(world.dx - 24, 1)); // layout padding
    expect(ink.live.value, isNull, reason: 'live stroke cleared on lift');

    expect(notebook.undo(), isTrue);
    expect(strokes(), isEmpty, reason: 'one stroke = one undo');
  });

  testWidgets('pen color and size go into the stroke', (tester) async {
    await pump(tester);
    tools.color = const Color(0xffb91c1c);
    tools.size = 10;
    await drag(tester);
    final stroke = strokes().single;
    expect(stroke.color, 0xffb91c1c);
    expect(stroke.size, closeTo(10 * saberUnitsToPoints, 1e-9));
  });

  testWidgets('fingers scroll and never draw', (tester) async {
    await pump(tester);
    camera.zoomAt(const Offset(400, 600), 2);
    final before = camera.origin;
    await drag(tester, kind: PointerDeviceKind.touch);
    expect(strokes(), isEmpty);
    expect(camera.origin, isNot(before));
  });

  testWidgets('with the hand tool the pen scrolls', (tester) async {
    await pump(tester);
    camera.zoomAt(const Offset(400, 600), 2);
    tools.select(PinTool.hand);
    await tester.pump();
    final before = camera.origin;
    await drag(tester);
    expect(strokes(), isEmpty);
    expect(camera.origin, isNot(before));
  });

  testWidgets('a right-click drag with the mouse does nothing', (tester) async {
    await pump(tester);
    await drag(
      tester,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    expect(strokes(), isEmpty);
  });

  testWidgets('the eraser removes what it touches, in one undo', (
    tester,
  ) async {
    await pump(tester);
    await drag(
      tester,
      from: const Offset(300, 300),
      to: const Offset(500, 300),
    );
    await drag(
      tester,
      from: const Offset(300, 500),
      to: const Offset(500, 500),
    );
    expect(strokes(), hasLength(2));

    tools.select(PinTool.eraser);
    await drag(
      tester,
      from: const Offset(400, 250),
      to: const Offset(400, 550),
    );
    expect(strokes(), isEmpty);
    expect(ink.hidden.value, isEmpty);

    notebook.undo();
    expect(strokes(), hasLength(2), reason: 'one eraser pass = one undo');
  });

  testWidgets('the back of the pen and its side button erase', (tester) async {
    await pump(tester);
    await drag(
      tester,
      from: const Offset(300, 300),
      to: const Offset(500, 300),
    );
    await drag(
      tester,
      from: const Offset(300, 500),
      to: const Offset(500, 500),
    );

    await drag(
      tester,
      kind: PointerDeviceKind.invertedStylus,
      from: const Offset(400, 250),
      to: const Offset(400, 350),
    );
    expect(strokes(), hasLength(1));

    await drag(
      tester,
      buttons: kPrimaryButton | kPrimaryStylusButton,
      from: const Offset(400, 450),
      to: const Offset(400, 550),
    );
    expect(strokes(), isEmpty);
    expect(tools.tool, PinTool.ballpointPen, reason: 'tool unchanged');
  });

  testWidgets('a read-only notebook takes no ink', (tester) async {
    await pump(tester);
    final readOnly = OpenNotebook(
      outline: notebook.outline,
      loadPage: (id) async => PageData(id: id, size: PageSize.a4Portrait),
      readOnly: true,
    );
    final roInk = InkController(notebook: readOnly, tools: tools);
    addTearDown(roInk.dispose);
    expect(
      roInk.accepts(const PointerDownEvent(kind: PointerDeviceKind.stylus)),
      isFalse,
    );
  });

  testWidgets('a stroke the system cancels is not saved', (tester) async {
    await pump(tester);
    final gesture = await tester.startGesture(
      const Offset(300, 400),
      kind: PointerDeviceKind.stylus,
    );
    for (var i = 1; i <= 5; i++) {
      await gesture.moveTo(Offset(300 + i * 20, 400));
    }
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(strokes(), isEmpty);
    expect(ink.live.value, isNull);
  });
}
