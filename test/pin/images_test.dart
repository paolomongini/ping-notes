import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/editor/lasso_overlay.dart';
import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/images/image_clipboard.dart';
import 'package:ping_notes/pin/images/image_preparation.dart';
import 'package:ping_notes/pin/images/insert_images.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/sheets/post_it.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

import '../utils/test_mock_channel_handlers.dart';

img.Image _picture(int width, int height, {int alpha = 255}) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  img.fill(image, color: img.ColorRgba8(200, 80, 30, alpha));
  return image;
}

Uint8List _png(int width, int height, {int alpha = 255}) =>
    img.encodePng(_picture(width, height, alpha: alpha));

/// What another app copied, without the system's clipboard.
class _FakeClipboard extends ImageClipboard {
  Uint8List? image;

  @override
  void markObjects() => image = null;

  @override
  Future<Uint8List?> readImage() async => image;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  group('an image made ready', () {
    test('a small one stays as it is', () async {
      for (final (bytes, extension) in [
        (_png(40, 20), 'png'),
        (img.encodeJpg(_picture(40, 20)), 'jpg'),
      ]) {
        final image = (await prepareImage(bytes))!;
        expect(image.bytes, bytes);
        expect(image.extension, extension);
        expect(image.size, const Size(40, 20));
      }
    });

    test('a big photo gets fewer pixels', () async {
      final image = (await prepareImage(img.encodeJpg(_picture(4000, 1000))))!;
      expect(image.extension, 'jpg');
      expect(image.size, const Size(3000, 750));
      final stored = img.decodeJpg(image.bytes)!;
      expect((stored.width, stored.height), (3000, 750));
      final color = stored.getPixel(1500, 300);
      expect(color.r, closeTo(200, 6));
      expect(color.b, closeTo(30, 6));
    });

    test('what is transparent stays so', () async {
      final image = (await prepareImage(_png(3200, 320, alpha: 100)))!;
      expect(image.extension, 'png');
      expect(img.decodePng(image.bytes)!.getPixel(9, 9).a, closeTo(100, 2));
    });

    test('other formats become PNG', () async {
      for (final bytes in [
        img.encodeTiff(_picture(40, 20)),
        img.encodeBmp(_picture(40, 20)),
      ]) {
        final image = (await prepareImage(bytes))!;
        expect(image.extension, 'png');
        expect(image.size, const Size(40, 20));
      }
    });

    test('drawings (SVG), and what is not an image', () async {
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 30 60">'
          '<rect width="30" height="60"/></svg>';
      final image = (await prepareImage(utf8.encode(svg)))!;
      expect((image.extension, image.size), ('svg', const Size(30, 60)));
      expect(await prepareImage(Uint8List(0)), isNull);
      expect(await prepareImage(utf8.encode('just text')), isNull);
      expect(await prepareImage(utf8.encode('<svg broken')), isNull);
      expect(await prepareImage(_png(40, 20).sublist(0, 30)), isNull);
    });

    test('it goes on the page whole, in its proportions', () {
      const page = Size(600, 800);
      for (final center in const [Offset.zero, Offset(900, 900)]) {
        final rect = placeImage(const Size(4000, 1000), page, center);
        expect(rect.width, closeTo(480, 0.01));
        expect(rect.height, closeTo(120, 0.01));
        expect((Offset.zero & page).expandToInclude(rect), Offset.zero & page);
      }
    });
  });

  group('the notebook screen', () {
    late Directory folder;
    late String relative;
    late _FakeClipboard clipboard;

    setUpAll(() async {
      await FileManager.init(shouldWatchRootDirectory: false);
      await stows.recentFiles.waitUntilRead();
    });

    setUp(() async {
      ImageClipboard.instance = clipboard = _FakeClipboard();
      addTearDown(() => ImageClipboard.instance = ImageClipboard());
      stows.pinSidebarOpen.value = false;
      stows.pinViewPositions.value = '{}';
      relative = '/pin_images_test_${DateTime.now().microsecondsSinceEpoch}';
      folder = Directory('${FileManager.documentsDirectory}$relative')
        ..createSync(recursive: true);
      for (final title in ['One', 'Two']) {
        await createNotebook(
          parent: folder,
          title: title,
          build: (_) async => (
            pages: [
              PageData(
                id: 'pg_$title',
                size: PageSize.a4Portrait,
                elements: const [],
              ),
            ],
            settings: <String, Object?>{},
          ),
        );
      }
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

    PinViewportState view(WidgetTester tester) =>
        tester.state<PinViewportState>(find.byType(PinViewport));

    List<ImageElement> images(WidgetTester tester, String page) => [
      ...?view(tester).widget.notebook
          .loadedPage(page)
          ?.elements
          .whereType<ImageElement>(),
    ];

    Future<void> open(WidgetTester tester, String title) async {
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(title),
          home: PinNotebookScreen(path: '$relative/$title.ping'),
        ),
      );
      await settle(
        tester,
        () => find.byType(PinViewport).evaluate().isNotEmpty,
      );
      await settle(
        tester,
        () => view(tester).widget.notebook.loadedPage('pg_$title') != null,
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

    Future<void> control(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    testWidgets('images pasted, and the hand moves and resizes them', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester, 'One');
      final notebook = view(tester).widget.notebook;
      Offset at(String page, Offset point) =>
          tester.getTopLeft(find.byType(PinViewport)) +
          view(tester).camera
              .toScreen(view(tester).layout.slotOf(page)!.rect.topLeft + point);
      Rect rect([String page = 'pg_One', int i = 0]) =>
          images(tester, page)[i].boundsWith(0);

      // Nothing to paste says so; then an image of another app.
      await control(tester, LogicalKeyboardKey.keyV);
      expect(find.textContaining('Nothing to paste'), findsOneWidget);
      clipboard.image = _png(200, 100);
      await control(tester, LogicalKeyboardKey.keyV);
      await settle(tester, () => images(tester, 'pg_One').isNotEmpty);
      await tester.pumpAndSettle();
      expect(rect().size, const Size(100, 50));
      expect(find.byTooltip('Duplicate'), findsOneWidget, reason: 'picked');
      final asset = images(tester, 'pg_One').single.asset;
      expect(
        File('${folder.path}/One.ping/assets/$asset').readAsBytesSync(),
        _png(200, 100),
      );
      final lasso = tester.widget<LassoMenu>(find.byType(LassoMenu)).lasso;
      final origin = view(tester).camera.origin;

      Future<void> drag(
        Offset from,
        Offset by, {
        PointerDeviceKind kind = PointerDeviceKind.touch,
      }) async {
        final gesture = await tester.startGesture(from, kind: kind);
        for (var i = 1; i <= 8; i++) {
          await gesture.moveTo(from + by * (i / 8));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pumpAndSettle();
      }

      // A finger, the pen and the mouse move it; the page stays still.
      final scale = view(tester).camera.scale;
      for (final kind in const [
        PointerDeviceKind.touch,
        PointerDeviceKind.stylus,
        PointerDeviceKind.mouse,
      ]) {
        final before = rect();
        await drag(
          at('pg_One', before.center),
          const Offset(20, 30),
          kind: kind,
        );
        final moved = rect().topLeft - before.topLeft;
        expect((moved - const Offset(20, 30) / scale).distance, lessThan(0.5));
        expect(view(tester).camera.origin, origin, reason: '$kind');
      }

      // A corner resizes it, in proportion; the opposite one stays.
      final before = rect();
      await drag(
        at('pg_One', before.topLeft) - const Offset(10, 10),
        Offset(-50 * scale, 0),
      );
      expect(rect().width, closeTo(150, 0.5));
      expect(rect().height, closeTo(75, 0.5));
      expect((rect().bottomRight - before.bottomRight).distance, lessThan(0.1));

      // A second finger zooms, and what the first did is undone.
      final placed = rect();
      final first = await tester.startGesture(at('pg_One', placed.center));
      await first.moveBy(const Offset(30, 0));
      await tester.pump();
      expect(lasso.live, isNotNull);
      final second = await tester.startGesture(
        at('pg_One', placed.center) + const Offset(0, 200),
        pointer: 77,
      );
      for (var i = 0; i < 6; i++) {
        await second.moveBy(const Offset(0, 20));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await first.up();
      await second.up();
      await tester.pumpAndSettle();
      expect(rect(), placed);
      expect(view(tester).camera.scale, greaterThan(scale));
      await tester.tap(find.byTooltip('Fit to width'));
      await tester.pumpAndSettle();

      // Elsewhere the hand scrolls; a tap lets go, and picks again.
      final top = view(tester).camera.origin;
      await drag(at('pg_One', const Offset(100, 400)), const Offset(0, 60));
      expect(view(tester).camera.origin, isNot(top));
      await tester.tapAt(at('pg_One', const Offset(60, 300)));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      expect(lasso.selection, isNull);
      await tester.tapAt(at('pg_One', placed.center));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      expect(lasso.selection!.ids, hasLength(1));

      // A finger held on it: its menu. Held on the page: paste and paper.
      await tester.longPressAt(at('pg_One', placed.center));
      await tester.pumpAndSettle();
      for (final entry in ['Copy', 'Cut', 'Delete', 'Paste', 'Paper…']) {
        expect(find.text(entry), findsOneWidget, reason: entry);
      }
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      const free = Offset(450, 400);
      await tester.longPressAt(at('pg_One', free));
      await tester.pumpAndSettle();
      expect(find.text('Copy'), findsNothing);
      expect(find.text('Attach a sheet on the right'), findsOneWidget);
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(images(tester, 'pg_One'), hasLength(2));
      expect((rect('pg_One', 1).center - free).distance, lessThan(0.5));

      // The right button of the mouse does the same.
      await tester.tapAt(
        at('pg_One', free),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(images(tester, 'pg_One'), hasLength(1));

      // On a post-it, over its own menu; adding it is one undo step.
      final note = addPostItAt(notebook, 'pg_One', const Offset(400, 300));
      await tester.pumpAndSettle();
      clipboard.image = _png(900, 300);
      await tester.longPressAt(at(note, const Offset(60, 70)));
      await tester.pumpAndSettle();
      expect(find.text('Turn the strip'), findsOneWidget);
      await tester.tap(find.text('Paste'));
      await settle(tester, () => images(tester, note).isNotEmpty);
      await tester.pumpAndSettle();
      final paper = notebook.pageSize(note);
      expect(rect(note).width, lessThan(paper.width));
      notebook.undo();
      await tester.pumpAndSettle();
      expect(images(tester, note), isEmpty);

      // With a pen in hand, a finger held still is the palm: no menu.
      await tester.tap(
        find.byTooltip('Ballpoint pen (hold or right-click for others)'),
      );
      await tester.pumpAndSettle();
      await tester.longPressAt(at('pg_One', const Offset(100, 300)));
      await tester.pumpAndSettle();
      expect(find.text('Paste'), findsNothing);

      // What is not an image is refused, and nothing changes.
      clipboard.image = utf8.encode('not an image');
      await control(tester, LogicalKeyboardKey.keyV);
      await settle(
        tester,
        () => find.text('This image cannot be read.').evaluate().isNotEmpty,
      );
      expect(images(tester, 'pg_One'), hasLength(1));

      // Another notebook gets its own copy of the file.
      await tester.tap(find.byTooltip('Hand: move objects, scroll'));
      await tester.pumpAndSettle();
      await tester.tapAt(at('pg_One', placed.center));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      await control(tester, LogicalKeyboardKey.keyC);
      final saved = images(tester, 'pg_One').single.toJson();
      await close(tester);
      await open(tester, 'Two');
      await control(tester, LogicalKeyboardKey.keyV);
      await settle(tester, () => images(tester, 'pg_Two').isNotEmpty);
      expect(images(tester, 'pg_Two').single.asset, asset);
      expect(
        File('${folder.path}/Two.ping/assets/$asset').existsSync(),
        isTrue,
      );
      await close(tester);

      await open(tester, 'One');
      expect(images(tester, 'pg_One').single.toJson(), saved);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });
}
