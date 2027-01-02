import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/data/tools/laser_pointer.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/editor/laser.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

import '../utils/test_mock_channel_handlers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  late Directory folder;
  late String path;

  setUpAll(() async {
    await FileManager.init(shouldWatchRootDirectory: false);
    await stows.recentFiles.waitUntilRead();
  });

  setUp(() async {
    final name = '/pin_laser_test_${DateTime.now().microsecondsSinceEpoch}';
    folder = Directory('${FileManager.documentsDirectory}$name')
      ..createSync(recursive: true);
    path = '$name/Laser.ping';
    await createNotebook(
      parent: folder,
      title: 'Laser',
      build: (_) async => (
        pages: [PageData(id: 'pg_1', size: PageSize.a4Portrait)],
        settings: <String, Object?>{},
      ),
    );
  });

  tearDown(() => folder.deleteSync(recursive: true));

  testWidgets('the laser glows, fades, and writes nothing', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(home: PinNotebookScreen(path: path)),
      ),
    );
    Future<void> settle(bool Function() isDone) async {
      for (var i = 0; i < 60 && !isDone(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(isDone(), isTrue);
    }

    await settle(() => find.byType(PinViewport).evaluate().isNotEmpty);
    final notebook = tester
        .widget<PinViewport>(find.byType(PinViewport))
        .notebook;
    await settle(() => notebook.loadedPage('pg_1') != null);
    await tester.pump();

    await tester.tap(find.byTooltip('Laser pointer'));
    await tester.pumpAndSettle();
    final laser = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((each) => each.painter)
        .whereType<LaserPainter>()
        .single
        .laser;

    Future<Color> pixelAt(Offset at) async => (await tester.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final bytes = (await image.toByteData())!;
      final i = (at.dy.round() * image.width + at.dx.round()) * 4;
      if (Platform.environment['PIN_LASER_IMAGE'] case final file?
          when laser.trails.isNotEmpty) {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File(file).writeAsBytesSync(png!.buffer.asUint8List());
      }
      image.dispose();
      return Color.fromARGB(
        bytes.getUint8(i + 3),
        bytes.getUint8(i),
        bytes.getUint8(i + 1),
        bytes.getUint8(i + 2),
      );
    }))!;

    // Beside the thin white middle there is the red.
    const beside = Offset(500, 304);
    final paper = await pixelAt(beside);

    Future<TestGesture> draw({
      PointerDeviceKind kind = PointerDeviceKind.stylus,
    }) async {
      final pen = await tester.startGesture(const Offset(400, 300), kind: kind);
      for (var i = 1; i <= 20; i++) {
        await pen.moveBy(
          const Offset(10, 0),
          timeStamp: Duration(milliseconds: 10 * i),
        );
      }
      await tester.pump();
      return pen;
    }

    final pen = await draw();
    expect(laser.trails, hasLength(1));
    final lit = await pixelAt(beside);
    expect(lit, isNot(paper));
    expect(lit.r, greaterThan(lit.g + 0.3), reason: 'it is red');

    // It stays as long as it is being drawn.
    await tester.pump(const Duration(seconds: 5));
    expect(laser.trails, hasLength(1));
    await pen.up();
    await tester.pump(const Duration(milliseconds: 1900));
    expect(laser.trails.single.stroke.length, 21);
    await tester.pump(const Duration(milliseconds: 200));
    expect(laser.trails.single.stroke.length, inExclusiveRange(1, 21));
    await tester.pump(const Duration(seconds: 1));
    expect(laser.trails, isEmpty);
    expect(await pixelAt(beside), paper);

    // Nothing of it is in the notebook, nor in what can be undone.
    expect(notebook.loadedPage('pg_1')!.elements, isEmpty);
    expect(notebook.history.canUndo, isFalse);

    // A finger scrolls, and a cancelled press fades too.
    final finger = await draw(kind: PointerDeviceKind.touch);
    expect(laser.trails, isEmpty);
    await finger.up();
    await tester.pumpAndSettle();
    final cancelled = await draw();
    await cancelled.cancel();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 1));
    expect(laser.trails, isEmpty);

    // Closed while drawing: nothing goes on.
    await draw();
    await tester.pumpWidget(const SizedBox());
    expect(LaserPointer.isDrawing, isFalse);
    await tester.runAsync(pinNotebookStore.flushAll);
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });
}
