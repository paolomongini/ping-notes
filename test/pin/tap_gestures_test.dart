import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/settings/settings_dropdown.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/data/sentry/sentry_init.dart';
import 'package:ping_notes/i18n/strings.g.dart';
import 'package:ping_notes/pages/home/settings.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/editor/tap_gestures.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/ruler/ruler_controller.dart';
import 'package:ping_notes/pin/ruler/ruler_view.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

import '../utils/test_mock_channel_handlers.dart';

/// Double taps on the pages, and the settings that say what they do.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();
  disableSentryForTesting();

  late Directory folder;
  late String path;

  setUpAll(() async {
    await FileManager.init(shouldWatchRootDirectory: false);
    await stows.recentFiles.waitUntilRead();
  });

  setUp(() async {
    stows.pinSidebarOpen.value = false;
    stows.pinViewPositions.value = '{}';
    final relative = '/pin_taps_test_${DateTime.now().microsecondsSinceEpoch}';
    folder = Directory('${FileManager.documentsDirectory}$relative')
      ..createSync(recursive: true);
    path = '$relative/Quaderno.ping';
    await createNotebook(
      parent: folder,
      title: 'Quaderno',
      build: (_) async => (
        pages: [PageData(id: 'pg_1', size: PageSize.a4Portrait)],
        settings: <String, Object?>{},
      ),
    );
  });

  tearDown(() {
    stows.pinDoubleTap.value = stows.pinDoubleTap.defaultValue;
    stows.pinTwoFingerDoubleTap.value =
        stows.pinTwoFingerDoubleTap.defaultValue;
    stows.pinTwoFingerTripleTap.value =
        stows.pinTwoFingerTripleTap.defaultValue;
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

  testWidgets('taps of the fingers do what the settings say', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: PinNotebookScreen(path: path)));
    await settle(tester, () => find.byType(PinViewport).evaluate().isNotEmpty);
    final view = tester.state<PinViewportState>(find.byType(PinViewport));
    final notebook = view.widget.notebook;
    await settle(tester, () => notebook.loadedPage('pg_1') != null);
    await tester.pump();
    int count() => notebook.loadedPage('pg_1')!.elements.length;

    Future<void> draw(double y) async {
      final pen = await tester.startGesture(
        Offset(300, y),
        kind: PointerDeviceKind.stylus,
      );
      await pen.moveBy(const Offset(60, 5));
      await pen.moveBy(const Offset(60, 5));
      await pen.up();
      await tester.pump();
    }

    const place = Offset(600, 400);
    Future<void> tap({
      int fingers = 1,
      Offset at = place,
      int times = 2,
      Duration hold = const Duration(milliseconds: 60),
      Duration pause = const Duration(milliseconds: 100),
      Offset slide = Offset.zero,
      bool rest = true,
    }) async {
      for (var i = 0; i < times; i++) {
        final down = [
          for (var n = 0; n < fingers; n++)
            await tester.startGesture(at + Offset(n * 70, n * 10)),
        ];
        await tester.pump(hold);
        for (final finger in down) {
          if (slide != Offset.zero) await finger.moveBy(slide);
          await finger.up();
        }
        await tester.pump(pause);
      }
      if (rest) await tester.pump(const Duration(milliseconds: 400));
    }

    await draw(200);
    await draw(300);
    await tester.pump(const Duration(seconds: 1));
    expect(count(), 2);
    final origin = view.camera.origin, scale = view.camera.scale;

    // Two fingers: twice undoes, three times redoes.
    await tap(fingers: 2);
    expect(count(), 1);
    expect(find.text('Undo'), findsOneWidget, reason: 'it says so');
    await tap(fingers: 2, times: 3);
    expect(count(), 2);
    // A palm that settles twice just before the pen does not undo.
    await tap(fingers: 2, pause: const Duration(milliseconds: 30), rest: false);
    await draw(250);
    await tester.pump(const Duration(seconds: 1));
    expect(count(), 3);
    await tap(fingers: 2);
    expect(count(), 2);
    // One finger: the eraser, until it has erased something.
    Future<void> erase(double y) async {
      final pen = await tester.startGesture(
        Offset(360, y - 15),
        kind: PointerDeviceKind.stylus,
      );
      await pen.moveBy(const Offset(0, 15));
      await pen.moveBy(const Offset(0, 15));
      await pen.up();
      await tester.pump(const Duration(seconds: 1));
    }

    await tap();
    await erase(700);
    expect(count(), 2, reason: 'nothing there: still the eraser');
    await erase(305);
    expect(count(), 1);
    await draw(300);
    await tester.pump(const Duration(seconds: 1));
    expect(count(), 2, reason: 'the pen is back');
    await tap();
    await tap();
    await draw(350);
    await tester.pump(const Duration(seconds: 1));
    expect(count(), 3, reason: 'a second time puts it away');
    await tap(fingers: 2);
    expect(count(), 2);
    stows.pinDoubleTap.value = TapAction.undo;
    // The last line, what was erased, and the first two.
    await tap(times: 8);
    expect(count(), 0, reason: 'four times');
    for (var i = 0; i < 4; i++) {
      await tap(fingers: 2, times: 3);
    }
    expect(count(), 2);

    // None of these is a double tap.
    await tap(times: 1);
    await tap(hold: const Duration(milliseconds: 300));
    await tap(pause: const Duration(milliseconds: 500));
    await tap(slide: const Offset(30, 0));
    await tap(times: 1);
    await tap(fingers: 3);
    expect(count(), 2);
    // Nor the palm: with the pen down, or just lifted.
    final pen = await tester.startGesture(
      const Offset(300, 500),
      kind: PointerDeviceKind.stylus,
    );
    await pen.moveBy(const Offset(50, 0));
    await tap();
    await pen.up();
    expect(count(), 3);
    await tap(hold: const Duration(milliseconds: 20));
    expect(count(), 3);
    // Nor one on the ruler.
    final ruler = tester
        .widget<RulerGestures>(find.byType(RulerGestures))
        .ruler;
    ruler.show(RulerKind.ruler);
    await tester.pump(const Duration(seconds: 1));
    await tap(
      at:
          tester.getTopLeft(find.byType(PinViewport)) +
          view.camera.toScreen(ruler.ruler.center) +
          const Offset(150, 0),
    );
    expect(count(), 3);
    ruler.hide();
    await tester.pump(const Duration(seconds: 1));
    expect((view.camera.origin, view.camera.scale), (origin, scale));

    // As the settings say.
    stows.pinDoubleTap.value = TapAction.nothing;
    await tap();
    expect(count(), 3);
    stows.pinDoubleTap.value = TapAction.redo;
    stows.pinTwoFingerDoubleTap.value = TapAction.undo;
    await tap(fingers: 2);
    expect(count(), 2);
    await tap();
    expect(count(), 3);
    stows.pinDoubleTap.value = TapAction.eraser;
    await tap();
    await tester.pump();
    await erase(205);
    expect(count(), 2);
    await tap();
    await draw(600);
    expect(count(), 3);
    view.camera.zoomAt(place, 3);
    await tester.pump(const Duration(seconds: 1));
    stows.pinDoubleTap.value = TapAction.fitWidth;
    await tap();
    expect(view.camera.scale, closeTo(scale, 1e-6));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    var saved = false;
    unawaited(pinNotebookStore.flushAll().whenComplete(() => saved = true));
    await settle(tester, () => saved);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the settings offer them', (tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(
        child: const MaterialApp(home: Scaffold(body: SettingsPage())),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Gestures in notebooks'), findsOneWidget);
    final choices = find.byType(SettingsDropdown<TapAction>);
    expect(choices, findsNWidgets(3));
    await tester.tap(
      find.descendant(of: choices.first, matching: find.text('Eraser, once')),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Fit the width').last);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(stows.pinDoubleTap.value, TapAction.fitWidth);
    expect(stows.pinTwoFingerDoubleTap.value, TapAction.undo);
    expect(stows.pinTwoFingerTripleTap.value, TapAction.redo);
  });
}
