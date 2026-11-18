import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/app/notebook_screen.dart';
import 'package:saber/pin/app/pin_app.dart';
import 'package:saber/pin/editor/text_selection_controller.dart';
import 'package:saber/pin/editor/text_selection_overlay.dart';
import 'package:saber/pin/import/new_notebook.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/text/page_text.dart';
import 'package:saber/pin/viewport/page_layout.dart';
import 'package:saber/pin/viewport/pin_page_view.dart';
import 'package:saber/pin/viewport/viewport_camera.dart';

import '../utils/test_mock_channel_handlers.dart';

/// The whole notebook screen, as the app shows it: catches layout errors that
/// tests of single parts miss (an empty screen in release builds).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  late Directory folder;
  late String relativeFolder;

  setUpAll(() async {
    await FileManager.init(shouldWatchRootDirectory: false);
    await stows.recentFiles.waitUntilRead();
  });

  setUp(() async {
    relativeFolder =
        '/pin_screen_test_${DateTime.now().microsecondsSinceEpoch}';
    folder = Directory('${FileManager.documentsDirectory}$relativeFolder')
      ..createSync(recursive: true);
    await createNotebook(
      parent: folder,
      title: 'Quaderno',
      build: (_) async => (
        pages: [
          for (var i = 0; i < 2; i++)
            PageData(id: PinId.generate('pg'), size: PageSize.a4Portrait),
        ],
        settings: <String, Object?>{},
      ),
    );
  });

  tearDown(() => folder.deleteSync(recursive: true));

  testWidgets('opens a notebook and shows its pages and tools', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: PinNotebookScreen(path: '$relativeFolder/Quaderno.pin'),
      ),
    );
    // Opening reads files: let real I/O run, then build.
    for (
      var i = 0;
      i < 20 && find.byType(PinPageView).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
    expect(find.byType(PinPageView), findsWidgets);

    // The Text tool on a page without a PDF: a drag explains why nothing
    // is selected, and nothing breaks.
    await tester.tap(find.byTooltip('Testo: seleziona e copia dal PDF'));
    await tester.pump();
    final gesture = await tester.startGesture(
      const Offset(500, 300),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(const Offset(600, 320));
    await gesture.up();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('non c\'è testo'), findsOneWidget);

    // Close: saves in the background.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => pinNotebookStore.flushAll());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the selection menu sits in a stack and lets taps through', (
    tester,
  ) async {
    var behindTaps = 0;
    var copies = 0;
    final camera = ViewportCamera()
      ..configure(const Size(800, 600), const Rect.fromLTWH(0, 0, 800, 2000));
    final text = PageText('Ciao', [
      for (var i = 0; i < 4; i++) Rect.fromLTWH(100.0 + i * 10, 200, 10, 12),
    ]);
    final selection = ValueNotifier<PdfTextSelection?>(
      PdfTextSelection(
        slot: const PageSlot(
          index: 0,
          pageId: 'pg',
          rect: Rect.fromLTWH(0, 0, 595, 842),
        ),
        source: const PdfBackground(asset: 'a.pdf', page: 0),
        text: text,
        start: 0,
        end: 4,
      ),
    );
    addTearDown(selection.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => behindTaps++,
              ),
            ),
            TextSelectionMenu(
              selection: selection,
              camera: camera,
              onCopy: () => copies++,
            ),
          ],
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Copia'));
    expect(copies, 1);
    await tester.tapAt(const Offset(700, 500));
    expect(behindTaps, 1);

    selection.value = null;
    await tester.pump();
    expect(find.text('Copia'), findsNothing);
  });
}
