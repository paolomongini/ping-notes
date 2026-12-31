// Draws the pictures of the README from the real notebook screen, with a
// made-up notebook:
//   PIN_README_IMAGES=docs/images ./dev.sh test test/pin/readme_images_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/theming/saber_theme.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/app/notebook_screen.dart';
import 'package:saber/pin/app/pin_app.dart';
import 'package:saber/pin/editor/shapes.dart';
import 'package:saber/pin/elements/image/image_element.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/stroke/stroke_element.dart';
import 'package:saber/pin/import/new_notebook.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

import '../utils/test_mock_channel_handlers.dart';

final _folder = Platform.environment['PIN_README_IMAGES'];

StrokeElement _ink(
  List<Offset> line, {
  int color = 0xff1d4ed8,
  double size = 1.8,
  String tool = 'fountainPen',
  StrokeShape? shape,
}) => StrokeElement(
  id: PinId.element(),
  tool: tool,
  color: color,
  size: size,
  pressure: false,
  shape: shape,
  // Shapes keep their corners.
  pen: tool == 'ShapePen' ? const {'smoothing': 0, 'streamline': 0} : const {},
  points: Float32List.fromList([
    for (final point in line) ...[point.dx, point.dy, double.nan],
  ]),
);

List<Offset> _curve(int count, Offset Function(double t) at) => [
  for (var i = 0; i <= count; i++) at(i / count),
];

List<Offset> _side(Offset a, Offset b) =>
    _curve(20, (t) => Offset.lerp(a, b, t)!);

StrokeElement _shape(
  ShapeKind kind,
  Offset a,
  Offset b, {
  int color = 0xff222222,
  double size = 1.5,
}) {
  final shape = DrawnShape.between(kind, a, b, penSize: size);
  return _ink(
    shape.points,
    color: color,
    size: size,
    tool: 'ShapePen',
    shape: shape.shape,
  );
}

StrokeElement _arrow(Offset a, Offset b, {int color = 0xff222222}) =>
    _shape(ShapeKind.arrow, a, b, color: color);

final _words = jsonDecode(
  File('test/pin/fixtures/readme/words.json').readAsStringSync(),
) as Map<String, Object?>;

/// [word] written by hand, on a line that starts at [at].
List<StrokeElement> _written(
  String word,
  Offset at, {
  double height = 18,
  int color = 0xff1e3a8a,
}) => [
  for (final stroke in (_words[word]! as Map)['strokes']! as List)
    _ink(
      [
        for (final point in stroke as List)
          at +
              Offset((point as List)[0] as double, point[1] as double) * height,
      ],
      color: color,
      size: 1.4,
      tool: 'ballpointPen',
    ),
];

MarkdownElement _text(String source, [PinRect? rect, double? size]) =>
    MarkdownElement(
      id: PinId.element(),
      layout: rect == null ? MarkdownLayout.flow : MarkdownLayout.free,
      source: source,
      rect: rect,
      fontSize: size,
    );

final _pages = [
  PageData(
    id: 'pg_1',
    size: PageSize.a4Portrait,
    elements: [
      _text(r'''
# Moto armonico

Un corpo attaccato a una molla **oscilla** attorno alla posizione di riposo.

> [!definizione] Legge di Hooke
> La forza della molla è opposta allo spostamento: $F = -k\,x$

## Equazione del moto

$$m\,\frac{d^2x}{dt^2} = -k\,x \quad\Rightarrow\quad x(t) = A\cos(\omega t + \varphi)$$

> [!teorema] Periodo
> Non dipende dall'ampiezza: $T = 2\pi\sqrt{m/k}$

- [x] Ricavare l'equazione
- [ ] Esercizi 12 e 15

## Grafico'''),
      // The highlighter, over the first line.
      _ink(
        _side(const Offset(214, 107), const Offset(242, 107)),
        color: 0x64ffd600,
        size: 13,
        tool: 'Highlighter',
      ),
      _arrow(const Offset(80, 640), const Offset(400, 640)),
      _arrow(const Offset(80, 725), const Offset(80, 545)),
      _ink(
        _curve(160, (t) => Offset(80 + 290 * t, 640 - 58 * cos(t * 4.5 * pi))),
        size: 2.4,
      ),
      _ink(
        _curve(
          160,
          (t) => Offset(
            80 + 290 * t,
            640 - 58 * exp(-1.6 * t) * cos(t * 4.5 * pi),
          ),
        ),
        color: 0xffdc2626,
        size: 2,
      ),
      _text(r'$x$', const PinRect(88, 540, 30, null)),
      _text(r'$t$', const PinRect(394, 646, 30, null)),
      ..._written('ideale', const Offset(228, 566)),
      ..._written('smorzato', const Offset(172, 742), color: 0xffdc2626),
    ],
  ),
];

/// A cell, to be covered by [_labels].
PageData _cell(String image) => PageData(
  id: 'pg_2',
  size: PageSize.a4Portrait,
  elements: [
    _text('''
# La cellula animale

Le parti principali, viste al microscopio e **ridisegnate**.'''),
    ImageElement(
      id: PinId.element(),
      asset: image,
      rect: const PinRect(80, 142, 435, 320),
    ),
    _text('''
> [!nota] Ripasso
> I nomi stanno sul post-it trasparente: sollevalo e prova a ricordarli.

## Dal DNA alla proteina''', const PinRect(80, 482, 435, null)),
    _shape(
      ShapeKind.rectangle,
      const Offset(85, 615),
      const Offset(175, 665),
      color: 0xff7c3aed,
      size: 2.2,
    ),
    ..._written('DNA', const Offset(108, 647), height: 20),
    _arrow(const Offset(185, 640), const Offset(245, 640)),
    _shape(
      ShapeKind.circle,
      const Offset(255, 602),
      const Offset(331, 678),
      color: 0xff0f766e,
      size: 2.2,
    ),
    ..._written('RNA', const Offset(273, 647), height: 20),
    _arrow(const Offset(341, 640), const Offset(401, 640)),
    _shape(
      ShapeKind.rectangle,
      const Offset(411, 615),
      const Offset(515, 665),
      color: 0xffc2410c,
      size: 2.2,
    ),
    ..._written('Proteina', const Offset(424, 646)),
  ],
);

/// The names of the parts, on a see-through post-it over the cell.
PageData _labels() => PageData(
  id: 'pg_labels',
  size: const PageSize(435, 328),
  background: const PatternBackground(color: 0xfffff176),
  elements: [
    ..._written('Membrana', const Offset(14, 62)),
    _arrow(const Offset(62, 70), const Offset(106, 92)),
    ..._written('Mitocondrio', const Offset(322, 58)),
    _arrow(const Offset(368, 68), const Offset(312, 108)),
    ..._written('Nucleo', const Offset(12, 150)),
    _arrow(const Offset(76, 146), const Offset(178, 154)),
    ..._written('Nucleolo', const Offset(360, 176)),
    _arrow(const Offset(356, 168), const Offset(258, 150)),
    ..._written('Ribosomi', const Offset(14, 292)),
    _arrow(const Offset(66, 274), const Offset(152, 242)),
    ..._written('Citoplasma', const Offset(330, 304)),
    _arrow(const Offset(326, 296), const Offset(234, 258)),
  ],
);

PageData _sheet() => PageData(
  id: 'pg_sheet',
  size: const PageSize(230, 300),
  elements: [
    _text('**Molla e massa**', const PinRect(14, 12, 180, null)),
    _ink(
      _side(const Offset(30, 60), const Offset(200, 60)),
      color: 0xff222222,
      size: 3,
    ),
    _ink(
      _curve(150, (t) => Offset(110 + 14 * sin(t * 16 * pi), 60 + 100 * t)),
      color: 0xff222222,
    ),
    _ink(
      const [],
      color: 0xff1d4ed8,
      size: 2.4,
      tool: 'ShapePen',
      shape: const RectShape(PinRect(82, 160, 56, 44)),
    ),
    _text(r'$m$', const PinRect(103, 173, 30, null)),
    _arrow(const Offset(165, 182), const Offset(165, 120), color: 0xffdc2626),
    _arrow(const Offset(165, 190), const Offset(165, 252)),
    _text(r'$-kx$', const PinRect(174, 135, 50, null)),
    _text(r'$mg$', const PinRect(174, 220, 50, null)),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  group('pictures for the README', () {
    late Directory folder;
    late String path;

    setUpAll(() async {
      await FileManager.init(shouldWatchRootDirectory: false);
      await stows.recentFiles.waitUntilRead();
    });

    setUp(() async {
      stows.pinSidebarOpen.value = true;
      stows.pinSidebarPages.value = false;
      stows.pinViewPositions.value = '{}';
      final relative = '/pin_readme_${DateTime.now().microsecondsSinceEpoch}';
      folder = Directory('${FileManager.documentsDirectory}$relative')
        ..createSync(recursive: true);
      path = '$relative/Appunti di scienze.pin';
      await createNotebook(
        parent: folder,
        title: 'Appunti di scienze',
        build: (staging) async => (
          pages: [
            ..._pages,
            _cell(
              await staging.putAsset(
                File('test/pin/fixtures/readme/cell.png').readAsBytesSync(),
                'png',
              ),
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

    Future<void> open(WidgetTester tester, ThemeData theme) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            home: PinNotebookScreen(path: path),
          ),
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

    testWidgets('notebook', (tester) async {
      tester.view.physicalSize = const Size(2720, 1880);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      Future<void> shot(String name) async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await render.toImage(pixelRatio: 1.4);
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          File('$_folder/$name.png')
            ..createSync(recursive: true)
            ..writeAsBytesSync(png!.buffer.asUint8List());
        });
      }

      await open(
        tester,
        SaberTheme.createThemeFromSeed(
          const Color(0xffffc107),
          Brightness.light,
          TargetPlatform.linux,
        ),
      );
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      view.widget.notebook
        ..addSheet('pg_1', SheetSide.right, _sheet())
        ..addPostIt(
          'pg_1',
          PageData(
            id: 'pg_note',
            size: const PageSize(150, 110),
            background: const PatternBackground(color: 0xfffff176),
            elements: [_text('**Esame:** ricordarsi le *unità di misura*!')],
          ),
          x: 420,
          y: 560,
        );
      await tester.loadAssets();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Molla e massa').first);
      await tester.pumpAndSettle();
      final slot = view.layout.slotOf('pg_1')!.rect;
      Future<void> look(double zoom, Offset corner) async {
        view.camera.zoomAt(Offset.zero, zoom / view.camera.scale);
        view.camera.panByScreen(-view.camera.toScreen(slot.topLeft + corner));
        await tester.pumpAndSettle();
      }

      await look(1.08, const Offset(-20, 0));
      await tester.loadAssets();
      await tester.pumpAndSettle();
      await shot('notebook');

      // The same page with its post-it down and lifted.
      await tester.tap(find.byTooltip('Barra laterale'));
      tester.view.physicalSize = const Size(1500, 1960);
      view.widget.notebook.addPostIt(
        'pg_2',
        _labels(),
        x: 80,
        y: 134,
        opacity: 0.35,
      );
      await tester.pumpAndSettle();
      await tester.loadAssets();
      final cell = view.layout.slotOf('pg_2')!.rect;
      view.camera
        ..zoomAt(Offset.zero, 1.18 / view.camera.scale)
        ..panByScreen(
          -view.camera.toScreen(cell.topLeft - const Offset(20, 0)),
        );
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await shot('postit-down');
      view.widget.sheets!.setLifted('pg_labels', lifted: true);
      await tester.pumpAndSettle();
      await shot('postit-lifted');
      await close(tester);
    });
  }, skip: _folder == null ? 'set PIN_README_IMAGES to draw them' : null);
}
