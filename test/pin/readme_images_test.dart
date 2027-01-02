// Draws the pictures of the README from the real notebook screen, with a
// made-up notebook:
//   PIN_README_IMAGES=docs/images ./dev.sh test test/pin/readme_images_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:ping_notes/components/theming/ping_theme.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/editor/shapes.dart';
import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/import/pdf_import.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/paper/paper.dart';
import 'package:ping_notes/pin/paper/paper_dialog.dart';
import 'package:ping_notes/pin/ruler/ruler_controller.dart';
import 'package:ping_notes/pin/ruler/ruler_view.dart';
import 'package:ping_notes/pin/sidebar/notebook_sidebar.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/zoom_window/zoom_window_view.dart';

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

/// How far the stylus goes to write [word].
double _width(String word, {double height = 18}) =>
    ((_words[word]! as Map)['width']! as num) * height;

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
# Harmonic motion

A mass on a spring **oscillates** around its resting position.

> [!definition] Hooke's law
> The force of the spring is opposite to the displacement: $F = -k\,x$

## Equation of motion

$$m\,\frac{d^2x}{dt^2} = -k\,x \quad\Rightarrow\quad x(t) = A\cos(\omega t + \varphi)$$

> [!theorem] Period
> It does not depend on the amplitude: $T = 2\pi\sqrt{m/k}$

- [x] Derive the equation
- [ ] Exercises 12 and 15








## Graph'''),
      // The highlighter, over the first line.
      _ink(
        _side(const Offset(136, 92), const Offset(176, 92)),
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
      ..._written('ideal', const Offset(228, 566)),
      ..._written('damped', const Offset(172, 742), color: 0xffdc2626),
    ],
  ),
];

/// A cell, to be covered by [_labels].
PageData _cell(String image) => PageData(
  id: 'pg_2',
  size: PageSize.a4Portrait,
  elements: [
    _text(
      '''
# The animal cell

The main parts, seen under the microscope and **drawn again**.''',
      const PinRect(80, 44, 435, null),
    ),
    ImageElement(
      id: PinId.element(),
      asset: image,
      rect: const PinRect(80, 142, 435, 320),
    ),
    _text('''
> [!note] Review
> The names are on the see-through post-it: lift it and try to recall them.

## From DNA to protein''', const PinRect(80, 482, 435, null)),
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
    ..._written('Protein', const Offset(430, 646)),
  ],
);

/// The names of the parts, on a see-through post-it over the cell.
PageData _labels() => PageData(
  id: 'pg_labels',
  size: const PageSize(435, 328),
  background: const PatternBackground(color: 0xfffff176),
  elements: [
    ..._written('Membrane', const Offset(14, 62)),
    _arrow(const Offset(62, 70), const Offset(106, 92)),
    ..._written('Mitochondrion', const Offset(306, 58)),
    _arrow(const Offset(368, 68), const Offset(312, 108)),
    ..._written('Nucleus', const Offset(12, 150)),
    _arrow(const Offset(84, 146), const Offset(178, 154)),
    ..._written('Nucleolus', const Offset(350, 176)),
    _arrow(const Offset(346, 168), const Offset(258, 150)),
    ..._written('Ribosomes', const Offset(14, 292)),
    _arrow(const Offset(66, 274), const Offset(152, 242)),
    ..._written('Cytoplasm', const Offset(330, 304)),
    _arrow(const Offset(326, 296), const Offset(234, 258)),
  ],
);

PageData _sheet() => PageData(
  id: 'pg_sheet',
  size: const PageSize(230, 300),
  elements: [
    _text('**Spring and mass**', const PinRect(14, 12, 180, null)),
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

TextMarkElement _mark(
  String text,
  Rect rect, {
  TextMarkStyle style = TextMarkStyle.highlight,
  int color = 0x64ffd600,
}) => TextMarkElement(
  id: PinId.element(),
  style: style,
  color: color,
  rects: [rect],
  text: text,
);

/// The highlighter moved by hand from [a] to [b].
StrokeElement _swash(
  Offset a,
  Offset b, {
  int color = 0x64ffd600,
  double size = 15,
}) => _ink(
  _curve(
    40,
    (t) =>
        Offset.lerp(a, b, t)! +
        Offset(0, 1.6 * sin(t * 7) - 1.2 * sin(t * 17 + 1)),
  ),
  color: color,
  size: size,
  tool: 'Highlighter',
);

/// The lecture notes of waves.pdf, with what a student adds to them.
List<PageData> _lecture(String pdf) => [
  PageData(
    id: 'pg_w1',
    size: PageSize.a4Portrait,
    background: PdfBackground(asset: pdf, page: 0),
    elements: [
      _mark('wavelength', const Rect.fromLTRB(293, 193, 352, 207)),
      _mark(
        'amplitude',
        const Rect.fromLTRB(61, 209, 114, 223),
        color: 0x6400c853,
      ),
      _mark(
        'period',
        const Rect.fromLTRB(134, 420, 170, 434),
        style: TextMarkStyle.underline,
        color: 0xffdc2626,
      ),
      // The formula, a part of the figure and the handwriting.
      _swash(const Offset(208, 402), const Offset(386, 399), size: 28),
      _swash(const Offset(263, 230), const Offset(403, 229), color: 0x64f06292),
      _swash(
        const Offset(388, 61),
        Offset(396 + _width('energy, not matter', height: 17), 58),
        color: 0x6400c853,
      ),
      ..._written('crest', const Offset(140, 246), color: 0xffdc2626),
      _arrow(const Offset(134, 243), const Offset(126, 250), color: 0xffdc2626),
      ..._written('trough', const Offset(104, 324), color: 0xffdc2626),
      _arrow(const Offset(162, 319), const Offset(182, 320), color: 0xffdc2626),
      ..._written('energy, not matter', const Offset(392, 66), height: 17),
    ],
  ),
  for (var page = 1; page < 3; page++)
    PageData(
      id: 'pg_w${page + 1}',
      size: PageSize.a4Portrait,
      background: PdfBackground(asset: pdf, page: page),
    ),
];

/// A blank page put between those of the lecture.
final _examples = PageData(
  id: 'pg_examples',
  size: PageSize.a4Portrait,
  elements: [
    ..._written('My examples', const Offset(70, 100), height: 32),
    for (final (y, label, waves, color) in const [
      (210.0, 'loose rope: slow', 5, 0xff1d4ed8),
      (400.0, 'tight rope: fast', 2, 0xffdc2626),
    ]) ...[
      ..._written(label, Offset(70, y - 50), height: 22, color: color),
      _ink(
        _curve(
          160,
          (t) => Offset(70 + 440 * t, y + 30 - 34 * sin(t * waves * 2 * pi)),
        ),
        color: color,
        size: 2.4,
      ),
    ],
  ],
);

/// A page drawn by hand: a block on an inclined plane.
final _drawing = PageData(
  id: 'pg_draw',
  size: PageSize.a4Portrait,
  elements: [
    ..._written('Inclined plane', const Offset(70, 92), height: 30),
    _shape(
      ShapeKind.line,
      const Offset(90, 360),
      const Offset(470, 360),
      size: 2.4,
    ),
    _shape(
      ShapeKind.line,
      const Offset(90, 360),
      const Offset(470, 170),
      size: 2.4,
    ),
    _shape(
      ShapeKind.line,
      const Offset(470, 170),
      const Offset(470, 360),
      size: 2.4,
    ),
    // The block, turned like the plane.
    for (final (a, b) in const [
      (Offset(240, 285), Offset(311.6, 249.2)),
      (Offset(311.6, 249.2), Offset(284.7, 195.5)),
      (Offset(284.7, 195.5), Offset(213.2, 231.3)),
      (Offset(213.2, 231.3), Offset(240, 285)),
    ])
      _ink([a, b], size: 2.6, tool: 'ShapePen'),
    _arrow(const Offset(262, 240), const Offset(262, 335), color: 0xffc2410c),
    ..._written('mg', const Offset(272, 336), color: 0xffc2410c),
    _arrow(const Offset(262, 240), const Offset(219, 154), color: 0xff7c3aed),
    ..._written('N', const Offset(196, 160), color: 0xff7c3aed),
    _arrow(const Offset(313, 215), const Offset(385, 179), color: 0xff0f766e),
    ..._written('friction', const Offset(338, 168), color: 0xff0f766e),
    _ink(
      _curve(
        30,
        (t) =>
            const Offset(90, 360) +
            Offset(cos(-0.4636 * t), sin(-0.4636 * t)) * 58,
      ),
      color: 0xffdc2626,
    ),
    _text(r'$\alpha$', const PinRect(154, 334, 30, null), 14),
  ],
);

/// A page to cover with post-its.
final _project = PageData(
  id: 'pg_project',
  size: PageSize.a4Portrait,
  elements: [
    _text(r'''
# A wave machine

Skewers and tape on a table: push one end and watch the wave travel.

## What we need

- [x] 40 wooden skewers
- [x] 4 m of wide tape
- [ ] Two stands

## Measures

| Skewers | Tension | Speed |
|---|---|---|
| plain | low | 0.4 m/s |
| plain | high | 0.9 m/s |
| with weights | high | 0.5 m/s |

> [!warning] Careful
> Measure the speed on the *first* pass, before the wave comes back.'''),
  ],
);

PageData _note(
  String id,
  double width,
  double height,
  int color,
  List<PinElement> elements,
) => PageData(
  id: id,
  size: PageSize(width, height),
  background: PatternBackground(color: color),
  elements: elements,
);

PageData _paper(
  String id,
  double width,
  double height,
  List<PinElement> elements,
) => PageData(id: id, size: PageSize(width, height), elements: elements);

/// A stylus with its tip at [tip], over a picture where someone writes.
class _StylusPainter extends CustomPainter {
  const new(this.tip);

  final Offset tip;

  @override
  void paint(Canvas canvas, Size size) {
    const length = 200.0, half = 8.0, cone = 27.0;
    Path body(double grow) => Path()
      ..moveTo(0, 0)
      ..lineTo(cone, -half - grow)
      ..lineTo(length, -half - grow)
      ..arcToPoint(
        Offset(length, half + grow),
        radius: const Radius.circular(half),
      )
      ..lineTo(cone, half + grow)
      ..close();
    canvas
      ..save()
      ..translate(tip.dx, tip.dy)
      ..save()
      ..rotate(-0.74)
      ..drawPath(
        body(1),
        Paint()
          ..color = const Color(0x40000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      )
      ..restore()
      ..rotate(-0.85)
      ..drawPath(
        body(0),
        Paint()
          ..shader = ui.Gradient.linear(
            const Offset(0, -half),
            const Offset(0, half),
            const [Color(0xffffffff), Color(0xfff3f4f6), Color(0xffc3c8d0)],
            const [0, 0.55, 1],
          ),
      )
      ..drawPath(
        body(0),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0xff8b929d),
      )
      ..drawLine(
        const Offset(cone, -half),
        const Offset(cone, half),
        Paint()..color = const Color(0xffa3aab5),
      )
      ..drawPath(
        Path()
          ..moveTo(0, 0)
          ..lineTo(9, -half / 3)
          ..lineTo(9, half / 3)
          ..close(),
        Paint()..color = const Color(0xff374151),
      )
      ..drawRect(
        const Rect.fromLTRB(length - 34, -half, length - 29, half),
        Paint()..color = const Color(0xffffc107),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_StylusPainter old) => old.tip != tip;
}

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
      final mono = FontLoader('FiraMono')
        ..addFont(
          rootBundle.load('assets/google_fonts/Fira_Mono/FiraMono-Regular.ttf'),
        );
      await mono.load();
      Pdfrx.pdfiumModulePath = p.absolute(
        'build/linux/x64/debug/bundle/lib/libpdfium.so',
      );
      await pdfrxInitialize();
    });

    setUp(() async {
      stows.pinSidebarOpen.value = true;
      stows.pinSidebarPages.value = false;
      stows.pinViewPositions.value = '{}';
      final relative = '/pin_readme_${DateTime.now().microsecondsSinceEpoch}';
      folder = Directory('${FileManager.documentsDirectory}$relative')
        ..createSync(recursive: true);
      path = '$relative/Science notes.ping';
      await createNotebook(
        parent: folder,
        title: 'Science notes',
        build: (staging) async {
          Future<String> asset(String name) => staging.putAsset(
            File('test/pin/fixtures/readme/$name').readAsBytesSync(),
            p.extension(name).substring(1),
          );
          return (
            pages: [
              ..._pages,
              ..._lecture(await asset('waves.pdf')),
              _drawing,
              _project,
              _cell(await asset('cell.png')),
            ],
            settings: <String, Object?>{},
          );
        },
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

    /// Where the stylus is, on the screen.
    final stylus = ValueNotifier<Offset?>(null);

    Future<void> open(WidgetTester tester, String path) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: PingTheme.createThemeFromSeed(
              const Color(0xffffc107),
              Brightness.light,
              TargetPlatform.linux,
            ),
            home: PinNotebookScreen(path: path),
            builder: (context, child) => Stack(
              children: [
                child!,
                Positioned.fill(
                  child: IgnorePointer(
                    child: ValueListenableBuilder(
                      valueListenable: stylus,
                      builder: (context, tip, _) => tip == null
                          ? const SizedBox()
                          : CustomPaint(painter: _StylusPainter(tip)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await settle(
        tester,
        () => find.byType(PinViewport).evaluate().isNotEmpty,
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

    /// Lets files, assets and PDF tiles arrive.
    Future<void> rest(WidgetTester tester) async {
      for (var i = 0; i < 25; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
    }

    Future<void> shot(WidgetTester tester, String name, {Rect? crop}) async {
      await rest(tester);
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await (render.debugLayer! as OffsetLayer).toImage(
          crop ?? Offset.zero & render.size,
          pixelRatio: 1.6,
        );
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$_folder/$name.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(png!.buffer.asUint8List());
      });
      stylus.value = null;
    }

    /// The point [at] of [page], on the screen.
    Offset onScreen(PinViewportState view, String page, Offset at) =>
        (view.context.findRenderObject()! as RenderBox).localToGlobal(
          view.camera.toScreen(view.layout.slotOf(page)!.rect.topLeft + at),
        );

    /// Puts the point [corner] of [page] in the corner of the view.
    Future<void> lookAt(
      WidgetTester tester,
      PinViewportState view,
      String page,
      double zoom,
      Offset corner,
    ) async {
      await tester.pumpAndSettle();
      final slot = view.layout.slotOf(page)!.rect;
      view.camera
        ..zoomAt(Offset.zero, zoom / view.camera.scale)
        ..panByScreen(-view.camera.toScreen(slot.topLeft + corner));
      await tester.pumpAndSettle();
    }

    Future<void> pick(WidgetTester tester, String label) async {
      await tester.tap(find.byTooltip(label));
      await tester.pumpAndSettle();
    }

    testWidgets('all', (tester) async {
      addTearDown(tester.view.reset);
      void screen(double width, double height) {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = Size(width, height) * 2;
      }

      screen(1360, 940);
      await open(tester, path);
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      final notebook = view.widget.notebook;
      final sheets = view.widget.sheets!;
      await settle(tester, () => notebook.loadedPage('pg_1') != null);
      await tester.runAsync(() async {
        for (final id in notebook.outline.pageIds) {
          await notebook.page(id);
        }
      });

      Offset at(String page, double x, double y) =>
          onScreen(view, page, Offset(x, y));
      Future<void> look(String page, double zoom, Offset corner) =>
          lookAt(tester, view, page, zoom, corner);
      Future<void> tool(String label) => pick(tester, label);

      Future<void> sidebar({required bool open}) async {
        if (find.byType(NotebookSidebar).evaluate().isNotEmpty != open) {
          await tester.tap(find.byTooltip('Sidebar'));
          await tester.pumpAndSettle();
        }
      }

      for (final (id, page, y, title, level) in const [
        ('bm_1', 'pg_1', 0.0, 'Physics', 0),
        ('bm_2', 'pg_1', 1.0, 'Oscillations', 1),
        ('bm_3', 'pg_w1', 0.0, 'Lecture 3', 1),
        ('bm_4', 'pg_w2', 0.0, 'On the exam', 2),
        ('bm_5', 'pg_draw', 0.0, 'Exercises', 1),
        ('bm_6', 'pg_2', 0.0, 'Biology', 0),
      ]) {
        notebook.addBookmark(
          Bookmark(id: id, pageId: page, title: title, y: y, level: level),
        );
      }

      // ---- The notebook ----
      notebook
        ..addSheet('pg_1', SheetSide.right, _sheet())
        ..addPostIt(
          'pg_1',
          _note('pg_note', 150, 110, 0xfffff176, [
            _text('**Exam:** remember the *units*!'),
          ]),
          x: 420,
          y: 560,
        );
      await tester.loadAssets();
      sheets.setOpen('pg_sheet', open: true);
      await look('pg_1', 1.08, const Offset(-20, 0));
      await tester.loadAssets();
      stylus.value = at('pg_1', 172 + _width('damped'), 742);
      await shot(tester, 'notebook');

      // ---- The outline, with two priorities ----
      Rect panel() =>
          tester.getRect(find.byType(NotebookSidebar)).topLeft &
          const Size(282, 620);
      await settle(
        tester,
        () => find.text('2 Superposition').evaluate().isNotEmpty,
      );
      await shot(tester, 'outline-bookmarks', crop: panel());
      stows.pinOutlineOrder.value = 'pdf,headings,bookmarks';
      await sidebar(open: false);
      await sidebar(open: true);
      await shot(tester, 'outline-pdf', crop: panel());
      stows.pinOutlineOrder.value = 'bookmarks,pdf,headings';

      // ---- Post-its ----
      notebook
        ..addPostIt(
          'pg_project',
          _note('n_yellow', 150, 104, 0xfffff176, [
            ..._written('do this first', const Offset(14, 56)),
            _arrow(const Offset(60, 72), const Offset(18, 94)),
          ]),
          x: 330,
          y: 150,
        )
        ..addPostIt(
          'pg_project',
          _note('n_pink', 160, 120, 0xfff8bbd0, [
            _text(
              r'''
**Ask**

Does $v = \sqrt{F/\mu}$ hold for skewers too?''',
              const PinRect(34, 10, 118, null),
            ),
          ]),
          x: 500,
          y: 60,
          stick: StickSide.left,
        )
        ..addPostIt(
          'pg_project',
          _note('n_green', 170, 130, 0xffc8e6c9, [
            _text('**Next time**\n\n- film it\n- count the frames'),
          ]),
          x: 566,
          y: 262,
        )
        ..addPostIt(
          'n_green',
          _note('n_blue', 104, 62, 0xffb3e5fc, [
            ..._written('buy a rope', const Offset(8, 44), height: 15),
          ]),
          x: 96,
          y: 84,
        )
        ..addPostIt(
          'pg_project',
          _note('n_orange', 480, 64, 0xffffcc80, const []),
          x: 34,
          y: 342,
          opacity: 0.4,
          stick: StickSide.left,
        );
      await sidebar(open: false);
      screen(1000, 700);
      await look('pg_project', 1.22, const Offset(-50, 40));
      stylus.value = at('n_blue', 8 + _width('buy a rope', height: 15), 44);
      await shot(tester, 'postits');

      // ---- Pages ----
      screen(1000, 700);
      await sidebar(open: true);
      await tester.tap(find.text('Pages'));
      notebook.insertPages([
        _examples,
      ], Position(notebook.outline.chapters.single.id, 2));
      stows.pinPageThumbnailSize.value = 120;
      await look('pg_examples', 0.95, const Offset(-20, 60));
      await rest(tester);
      stylus.value = at('pg_examples', 510, 430);
      await shot(tester, 'pages');
      await sidebar(open: false);

      // ---- A PDF, and the same one very close ----
      screen(900, 640);
      await look('pg_w1', 1.4, const Offset(-22, 44));
      stylus.value = at('pg_w1', 394, 398);
      await shot(tester, 'pdf');
      await look('pg_w1', 10, const Offset(288, 184));
      await shot(tester, 'pdf-zoom');

      // ---- Sheets at the side ----
      notebook
        ..addSheet(
          'pg_w2',
          SheetSide.right,
          _paper('s_example', 250, 330, [
            _text(r'''
## Worked example

Two speakers play $f = 680\,\text{Hz}$.

$$\lambda = \frac{v}{f} = \frac{340}{680} = 0.5\,\text{m}$$

> [!example] Where is it silent?
> Where $\Delta r = 0.25\,\text{m}$''', const PinRect(14, 8, 222, null)),
            ..._written(
              'on the exam!',
              const Offset(64, 300),
              color: 0xffdc2626,
            ),
          ]),
        )
        ..addSheet(
          'pg_w2',
          SheetSide.right,
          _paper('s_questions', 250, 220, [_text('## Questions')]),
        )
        ..addSheet(
          's_example',
          SheetSide.right,
          _paper('s_sketch', 190, 200, [
            _text('**Sketch**', const PinRect(12, 8, 150, null)),
            for (final y in const [60.0, 150.0]) ...[
              _shape(
                ShapeKind.rectangle,
                Offset(16, y - 12),
                Offset(40, y + 12),
                color: 0xff1d4ed8,
              ),
              _arrow(Offset(46, y), const Offset(148, 105)),
            ],
            _shape(
              ShapeKind.circle,
              const Offset(150, 96),
              const Offset(168, 114),
              color: 0xffdc2626,
            ),
          ]),
        )
        ..addSheet(
          'pg_w2',
          SheetSide.left,
          _paper('s_words', 200, 300, [_text('## New words')]),
        );
      sheets
        ..setOpen('s_example', open: true)
        ..setOpen('s_sketch', open: true);
      screen(1240, 760);
      await look('pg_w2', 1.06, const Offset(-44, -8));
      stylus.value = at('s_example', 70 + _width('on the exam!'), 300);
      await shot(tester, 'sheets');

      // ---- Drawing, and the lasso ----
      screen(900, 620);
      await tool('Lasso: circle to select');
      await look('pg_draw', 1.5, const Offset(0, 40));
      final around = [
        for (var i = 0; i <= 40; i++)
          at(
            'pg_draw',
            352 + 62 * cos(i / 40 * 2 * pi),
            184 + 46 * sin(i / 40 * 2 * pi),
          ),
      ];
      final lasso = await tester.startGesture(
        around.first,
        kind: PointerDeviceKind.mouse,
      );
      for (final point in around) {
        await lasso.moveTo(point);
        await tester.pump(const Duration(milliseconds: 8));
      }
      await lasso.up();
      await shot(tester, 'drawing');

      // ---- Writing in Markdown ----
      await tool('Write: Markdown text (hold or right-click for others)');
      screen(900, 640);
      await look('pg_1', 1.3, const Offset(-20, 60));
      final click = await tester.startGesture(
        tester.getCenter(find.textContaining('It does not depend').first),
        kind: PointerDeviceKind.mouse,
      );
      await click.up();
      await tester.pump(const Duration(milliseconds: 400));
      await shot(tester, 'markdown');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      // ---- Search ----
      await tool('Ballpoint pen (hold or right-click for others)');
      stows.pinSearchRegex.value = true;
      screen(900, 560);
      await look('pg_w1', 1.3, const Offset(-20, 60));
      await tester.tap(find.byTooltip('Search (Ctrl+F)'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, r'wave(length)?s?');
      await rest(tester);
      await shot(tester, 'search');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      stows.pinSearchRegex.value = false;

      // ---- The same page with its post-it down and lifted ----
      screen(750, 980);
      notebook.addPostIt('pg_2', _labels(), x: 80, y: 134, opacity: 0.35);
      await look('pg_2', 1.18, const Offset(-20, 0));
      stylus.value = at('pg_labels', 350 + _width('Nucleolus'), 176);
      await shot(tester, 'postit-down');
      sheets.setLifted('pg_labels', lifted: true);
      await shot(tester, 'postit-lifted');
      await close(tester);
    }, timeout: const Timeout(Duration(minutes: 1)));

    testWidgets('a PDF just imported', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(2000, 1300);
      addTearDown(tester.view.reset);
      await tester.runAsync(
        () => importPdf(
          pdf: File('test/pin/fixtures/readme/waves.pdf'),
          parent: folder,
          title: 'Waves',
        ),
      );
      await open(tester, p.join(p.dirname(path), 'Waves.ping'));
      await tester.loadAssets();
      await settle(
        tester,
        () => find.text('2 Superposition').evaluate().isNotEmpty,
      );
      await shot(tester, 'pdf-import');
      await close(tester);
    });
    testWidgets('paper, ruler, images and zoom window', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1000, 680) * 2;
      addTearDown(tester.view.reset);
      stows.pinSidebarOpen.value = false;
      final squares = usualPaper(.grid);
      await tester.runAsync(
        () => createNotebook(
          parent: folder,
          title: 'My notes',
          build: (staging) async {
            final cell = await staging.putAsset(
              File('test/pin/fixtures/readme/cell.png').readAsBytesSync(),
              'png',
            );
            PageData page(
              String id,
              PageBackground paper, [
              List<PinElement> elements = const [],
            ]) => PageData(
              id: id,
              size: PageSize.a4Portrait,
              background: paper,
              elements: elements,
            );
            return (
              pages: [
                page('pg_squares', squares, [
                  _text(r'''
# Right triangles

The two sides next to the right angle are the **legs**, and the
longest one is the **hypotenuse**.

> [!theorem] Pythagoras
> The sides of a right triangle satisfy $a^2 + b^2 = c^2$'''),
                ]),
                page('pg_ruler', squares),
                page('pg_arc', squares),
                page('pg_zoom', usualPaper(.lined)),
                page('pg_image', const PatternBackground(), [
                  _text('''
# Cells

An animal cell, copied from the book and pasted on the page.'''),
                  ImageElement(
                    id: PinId.element(),
                    asset: cell,
                    rect: const PinRect(60, 165, 290, 213.3),
                  ),
                  ..._written('from the book', const Offset(385, 250)),
                  _arrow(const Offset(420, 262), const Offset(362, 290)),
                ]),
              ],
              settings: <String, Object?>{},
            );
          },
        ),
      );
      await open(tester, p.join(p.dirname(path), 'My notes.ping'));
      final view = tester.state<PinViewportState>(find.byType(PinViewport));
      final notebook = view.widget.notebook;
      await settle(tester, () => notebook.loadedPage('pg_squares') != null);
      await tester.runAsync(() async {
        for (final id in notebook.outline.pageIds) {
          await notebook.page(id);
        }
      });
      await tester.loadAssets();
      final ruler = tester
          .widget<RulerGestures>(find.byType(RulerGestures))
          .ruler;
      void add(String id, List<PinElement> elements) {
        final page = notebook.loadedPage(id)!;
        notebook.updatePages([
          page.copyWith(elements: [...page.elements, ...elements]),
        ]);
      }

      /// The crossing in [column] and [row] of the paper of [page].
      Offset crossing(String page, int column, int row) {
        final corner = view.layout.slotOf(page)!.rect.topLeft;
        final lines = ruler.linesAt(corner + const Offset(200, 200))!;
        return lines.corner -
            corner +
            Offset(column.toDouble(), row.toDouble()) * lines.step;
      }

      // ---- Squares, with the text and a drawing on them ----
      Offset on(int column, int row) => crossing('pg_squares', column, row);
      final [a, b, c] = [on(6, 23), on(18, 23), on(6, 14)];
      add('pg_squares', [
        for (final (from, to) in [(a, b), (b, c), (c, a)])
          _ink([from, to], size: 2.2, tool: 'ShapePen'),
        _ink(
          [on(6, 22), on(7, 22), on(7, 23)],
          color: 0xffdc2626,
          tool: 'ShapePen',
        ),
        ..._written('leg', a + const Offset(75, 22), height: 20),
        ..._written('leg', on(2, 19), height: 20),
        ..._written('hypotenuse', on(13, 17), height: 20, color: 0xffdc2626),
      ]);
      await lookAt(tester, view, 'pg_squares', 1.5, const Offset(-20, 24));
      stylus.value = onScreen(
        view,
        'pg_squares',
        on(13, 17) + Offset(_width('hypotenuse', height: 20), 0),
      );
      await shot(tester, 'paper');

      unawaited(
        chooseNotebookPaper(
          tester.element(find.byType(PinViewport)),
          notebook,
          onMessage: (_) {},
        ),
      );
      await tester.pumpAndSettle();
      await shot(
        tester,
        'paper-choice',
        crop: tester
            .getRect(
              find
                  .descendant(
                    of: find.byType(Dialog),
                    matching: find.byType(Material),
                  )
                  .first,
            )
            .inflate(12),
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // ---- The pens, and the shapes ----
      await tester.longPress(
        find.byTooltip('Ballpoint pen (hold or right-click for others)'),
      );
      await tester.pumpAndSettle();
      await shot(tester, 'pens', crop: const Rect.fromLTRB(0, 420, 420, 680));
      await tester.tapAt(const Offset(700, 200));
      await tester.pumpAndSettle();

      // ---- The ruler and the protractor, while the pen follows them ----
      Future<void> draw(String name, List<Offset> line) async {
        final pen = await tester.startGesture(
          line.first,
          kind: PointerDeviceKind.stylus,
        );
        for (final point in line.skip(1)) {
          await pen.moveTo(point);
          await tester.pump(const Duration(milliseconds: 8));
        }
        stylus.value = line.last;
        await shot(tester, name);
        await pen.up();
        await tester.pumpAndSettle();
      }

      await lookAt(tester, view, 'pg_ruler', 1.5, const Offset(-20, 24));
      final [left, right] = [
        crossing('pg_ruler', 10, 21),
        crossing('pg_ruler', 28, 21),
      ];
      add('pg_ruler', [
        _ink([left, right], size: 2.2, tool: 'ShapePen'),
      ]);
      Offset screen(Offset world) =>
          (view.context.findRenderObject()! as RenderBox).localToGlobal(
            view.camera.toScreen(world),
          );
      ruler
        ..setSnaps(snaps: true)
        ..show(RulerKind.ruler)
        ..setMeasure(30);
      // Its upper line goes through the left end of the other one.
      final start = view.layout.slotOf('pg_ruler')!.rect.topLeft + left;
      final place = ruler.ruler;
      ruler
        ..dragStart(touch: false)
        ..drag(
          focal: Offset.zero,
          by:
              (start - place.across * place.above - place.center) *
              view.camera.scale,
          rotation: 0,
          zoom: 1,
        )
        ..dragEnd();
      await tester.pumpAndSettle();
      await draw('ruler', [
        for (var i = 0; i <= 20; i++)
          screen(start + ruler.ruler.along * (180.0 * i / 20)),
      ]);

      await lookAt(tester, view, 'pg_arc', 1.5, const Offset(-20, 24));
      final middle = crossing('pg_arc', 17, 14);
      ruler
        ..show(RulerKind.protractor)
        ..setMeasure(5)
        ..wheel(view.camera.toScreen(ruler.protractor.center), -1);
      final away =
          view.layout.slotOf('pg_arc')!.rect.topLeft +
          middle -
          ruler.protractor.center;
      ruler
        ..dragStart(touch: false)
        ..drag(
          focal: Offset.zero,
          by: away * view.camera.scale,
          rotation: 0,
          zoom: 1,
        )
        ..dragEnd();
      await tester.pumpAndSettle();
      final (:center, :radius) = ruler.protractor;
      await draw('protractor', [
        for (var i = 0; i <= 30; i++)
          screen(
            center + Offset.fromDirection(-i / 30 * 2 * pi / 3, radius + 2),
          ),
      ]);
      ruler.hide();

      // ---- An image, with the hand ----
      await lookAt(tester, view, 'pg_image', 1.5, const Offset(-20, 24));
      await pick(tester, 'Hand: move objects, scroll');
      await tester.tapAt(
        onScreen(view, 'pg_image', const Offset(200, 250)),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 500));
      await shot(tester, 'image');

      // ---- The zoom window ----
      await pick(tester, 'Ballpoint pen (hold or right-click for others)');
      tester.view.physicalSize = const Size(1000, 860) * 2;
      await tester.pumpAndSettle();
      await lookAt(tester, view, 'pg_zoom', 1, const Offset(-200, 0));
      Offset line(int row) => crossing('pg_zoom', 0, row) + const Offset(70, 0);
      add('pg_zoom', [
        ..._written('Light', line(3), height: 22, color: 0xffdc2626),
        ..._written('it is a wave too', line(5), height: 14),
        ..._written('it travels in a vacuum', line(6), height: 14),
        ..._written('300 000 km every second', line(7), height: 14),
      ]);
      await pick(tester, 'Zoom window: write large, see the whole page');
      final window = tester
          .widget<ZoomWindowPanel>(find.byType(ZoomWindowPanel))
          .window;
      final written = view.layout.slotOf('pg_zoom')!.rect.topLeft + line(7);
      window.moveBy(written + const Offset(78, 4) - window.box.center);
      await tester.pumpAndSettle();
      final panel = tester.getRect(
        find.descendant(
          of: find.byType(ZoomWindowPanel),
          matching: find.byType(PinViewport),
        ),
      );
      final tip =
          written +
          Offset(_width('300 000 km every second', height: 14), 0) -
          window.box.topLeft;
      stylus.value = panel.topLeft + tip * (panel.width / window.box.width);
      await shot(tester, 'zoom-window');
      await close(tester);
    }, timeout: const Timeout(Duration(minutes: 1)));
  }, skip: _folder == null ? 'set PIN_README_IMAGES to draw them' : null);
}
