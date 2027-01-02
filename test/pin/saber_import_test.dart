import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/components/canvas/image/editor_image.dart';
import 'package:ping_notes/data/editor/editor_core_info.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/tools/stroke_properties.dart';
import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/import/saber_import.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';

import '../utils/test_mock_channel_handlers.dart';

const a4Scale = 595.2756 / 1000;

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('pin_import_test_'));
  tearDown(() => temp.deleteSync(recursive: true));

  group('SaberConverter', () {
    final pdfBytes = '%PDF-1.7 finto'.codeUnits;
    final pngBytes = [0x89, 0x50, 0x4e, 0x47, 1, 2, 3];

    Map<String, Object?> pdfBackground(int page) => {
      'id': page,
      'e': '.pdf',
      'a': 0,
      'pdfi': page,
      'x': 0,
      'y': 0,
      'w': 1000,
      'h': 1294,
      'nw': 612.0,
      'nh': 792.0,
    };

    final note = <String, Object?>{
      'v': 19,
      'p': 'lined',
      'b': 0xfffff8e1,
      'l': 40,
      'lt': 3,
      'z': [
        {
          'w': 1000.0,
          'h': 1294.0,
          'b': pdfBackground(0),
          's': [
            {
              'p': [
                [100.0, 200.0, 0.25],
                [110.0, 210.0],
              ],
              'ty': 'Highlighter',
              'pe': false,
              'c': 0x80ffff00,
              's': 20.0,
              't': 0.0,
            },
          ],
        },
        {'w': 1000.0, 'h': 1294.0, 'b': pdfBackground(1)},
        {
          'w': 1000.0,
          'h': 1400.0,
          'i': [
            {
              'id': 3,
              'e': '.png',
              'a': 1,
              'x': 100.0,
              'y': 200.0,
              'w': 300.0,
              'h': 150.0,
              'sx': 10.0,
              'v': false,
            },
          ],
          'q': [
            {'insert': 'Ciao '},
            {
              'insert': 'mondo',
              'attributes': {'bold': true, 'color': '#ff0000'},
            },
            {'insert': '\n'},
          ],
          's': [
            {'shape': 'circle', 'cx': 500.0, 'cy': 600.0, 'r': 50.0, 'c': 1},
            {
              'shape': 'rect',
              'rl': 10.0,
              'rt': 20.0,
              'rw': 30.0,
              'rh': 40.0,
              'c': 2,
            },
            {'shape': 'star', 'c': 3},
          ],
        },
        {
          'w': 1000.0,
          'h': 1400.0,
          'b': {
            'id': 4,
            'e': '.png',
            'a': 1,
            'x': 0,
            'y': 0,
            'w': 1000,
            'h': 1400,
          },
        },
      ],
    };

    late NotebookDirectory staging;
    late SaberConverter converter;
    late List<PageData> pages;

    setUp(() async {
      staging = await NotebookDirectory.prepare(
        Directory(p.join(temp.path, 'x.ping')),
      );
      converter = SaberConverter(
        notebook: staging,
        assetBytes: (i) async => [pdfBytes, pngBytes][i],
      );
      pages = await converter.convert(note);
    });

    test('PDF pages get the PDF size and share one stored PDF', () {
      expect(pages[0].size.width, 612);
      expect(pages[0].size.height, closeTo(792, 0.1));
      final bg0 = pages[0].background as PdfBackground;
      final bg1 = pages[1].background as PdfBackground;
      expect((bg0.page, bg1.page), (0, 1));
      expect(bg0.asset, bg1.asset);
      expect(staging.assetFile(bg0.asset).readAsBytesSync(), pdfBytes);
      expect(staging.assetsDir.listSync(), hasLength(2)); // pdf + png
    });

    test('strokes are scaled with their page and keep pen settings', () {
      final stroke = pages[0].elements.single as StrokeElement;
      const scale = 612 / 1000;
      expect(stroke.tool, 'Highlighter');
      expect(stroke.color, 0x80ffff00);
      expect(stroke.pressure, isFalse);
      expect(stroke.size, closeTo(20 * scale, 1e-9));
      expect(stroke.pen['thinning'], 0.0);
      expect(stroke.pen['streamline'], 0.5);
      expect(stroke.points.sublist(0, 3), [
        closeTo(100 * scale, 1e-4),
        closeTo(200 * scale, 1e-4),
        0.25,
      ]);
      expect(stroke.points[5].isNaN, isTrue, reason: 'no pressure recorded');
    });

    test('normal pages map 1000 units to the width of an A4 sheet', () {
      expect(pages[2].size.width, closeTo(595.2756, 1e-9));
      expect(pages[2].size.height, closeTo(1400 * a4Scale, 1e-9));
      final background = pages[2].background as PatternBackground;
      expect(background.pattern, 'lined');
      expect(background.color, 0xfffff8e1);
    });

    test('shapes stay shapes; unknown shapes are skipped and reported', () {
      final strokes = pages[2].elements.whereType<StrokeElement>().toList();
      expect(strokes, hasLength(2));
      final circle = strokes[0].shape! as CircleShape;
      expect(circle.radius, closeTo(50 * a4Scale, 1e-9));
      expect(strokes[0].tool, 'ShapePen');
      final rect = (strokes[1].shape! as RectShape).rect;
      expect(rect.width, closeTo(30 * a4Scale, 1e-9));
      expect(converter.report.skippedStrokes, 1);
    });

    test('images keep position, asset and Saber-only details', () {
      final image = pages[2].elements.whereType<ImageElement>().single;
      expect(image.rect.x, closeTo(100 * a4Scale, 1e-9));
      expect(staging.assetFile(image.asset).readAsBytesSync(), pngBytes);
      expect(image.toJson()['saber'], {'sx': 10.0, 'invertible': false});
      expect(converter.report.croppedImages, 1);
    });

    test('typed text becomes a flow Markdown block, losses reported', () {
      final text = pages[2].elements.whereType<MarkdownElement>().single;
      expect(text.layout, MarkdownLayout.flow);
      expect(text.source, 'Ciao **mondo**\n');
      expect(converter.report.lostTextFormatting, {'color'});
    });

    test('a non-PDF background image becomes an image element', () {
      final image = pages[3].elements.single as ImageElement;
      expect(image.rect.width, closeTo(1000 * a4Scale, 1e-9));
      expect(converter.report.backgroundImages, 1);
    });

    test('a source rectangle covering the whole image is not a crop', () async {
      final other = SaberConverter(
        notebook: staging,
        assetBytes: (i) async => pngBytes,
      );
      await other.convert({
        'z': [
          {
            'i': [
              {
                'e': '.png',
                'a': 0,
                'x': 0.0,
                'y': 0.0,
                'w': 10.0,
                'h': 10.0,
                'sw': 640.0,
                'sh': 480.0,
                'nw': 640.0,
                'nh': 480.0,
              },
            ],
          },
        ],
      });
      expect(other.report.croppedImages, 0);
      expect(other.report.isLossless, isTrue);
    });

    test('report and settings', () {
      final report = converter.report;
      expect(
        (report.pages, report.pdfPages, report.strokes, report.images),
        (4, 2, 3, 2),
      );
      expect(report.isLossless, isFalse);
      expect(converter.settings(note), {
        'lineHeight': closeTo(40 * a4Scale, 1e-9),
        'paper': {'pattern': 'lined', 'color': null},
        'text': {'size': 11, 'squaresPerLine': 0},
        'lineThickness': closeTo(3 * a4Scale, 1e-9),
      });
    });
  });

  group('import of Saber sample files', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    BackgroundIsolateBinaryMessenger.ensureInitialized(
      ServicesBinding.rootIsolateToken!,
    );
    setupMockPathProvider();
    FlavorConfig.setup();
    setUpAll(() async {
      await FileManager.init();
      StrokeOptionsExtension.setDefaults();
      FileManager.shouldUseRawFilePath = true;
      EditorImage.shouldLoadOutImmediately = true;
    });

    Future<EditorCoreInfo> load(String file) {
      final path = 'test/sbn_examples/$file';
      final withoutExtension = path.substring(0, path.lastIndexOf('.'));
      return file.endsWith('.sbn2')
          ? EditorCoreInfo.loadFromFileContents(
              bsonBytes: File(path).readAsBytesSync(),
              path: withoutExtension,
              onlyFirstPage: false,
            )
          : EditorCoreInfo.loadFromFileContents(
              jsonString: File(path).readAsStringSync(),
              path: withoutExtension,
              onlyFirstPage: false,
            );
    }

    final samples =
        Directory('test/sbn_examples')
            .listSync()
            .map((e) => p.basename(e.path))
            .where((name) => name.endsWith('.sbn') || name.endsWith('.sbn2'))
            .toList()
          ..sort();

    test('there are samples of every supported version', () {
      expect(samples, hasLength(greaterThanOrEqualTo(10)));
    });

    for (final sample in samples) {
      test(sample, () async {
        final originalBytes = File('test/sbn_examples/$sample')
            .readAsBytesSync();
        final note = await load(sample);

        final (directory, report) = await importSaberNote(
          note: note,
          title: sample,
          parent: temp,
        );
        expect(
          report.isLossless,
          isTrue,
          reason:
              'lost text formatting: ${report.lostTextFormatting}, '
              'cropped: ${report.croppedImages}, '
              'background images: ${report.backgroundImages}, '
              'skipped strokes: ${report.skippedStrokes}',
        );

        final store = NotebookStore();
        final handle = await store.open(directory.root);
        final notebook = handle.notebook;
        final ids = notebook.outline.pageIds.toList();
        expect(ids, hasLength(note.pages.length));

        for (final (index, saberPage) in note.pages.indexed) {
          final page = await notebook.page(ids[index]);
          final strokes = page.elements.whereType<StrokeElement>().toList();
          expect(strokes, hasLength(saberPage.strokes.length));
          for (final (i, stroke) in strokes.indexed) {
            final saberStroke = saberPage.strokes[i];
            expect(stroke.color, saberStroke.color.toARGB32());
            expect(stroke.tool, saberStroke.toolId.id);
            if (stroke.shape == null) {
              expect(stroke.pointCount, saberStroke.points.length);
              final first = saberStroke.points.first;
              final scale = page.size.width / saberPage.size.width;
              expect(stroke.points[0], closeTo(first.x * scale, 1e-3));
              expect(stroke.points[1], closeTo(first.y * scale, 1e-3));
            }
          }

          final images = page.elements.whereType<ImageElement>().toList();
          expect(images, hasLength(saberPage.images.length));
          for (final image in images) {
            expect(directory.assetFile(image.asset).existsSync(), isTrue);
          }

          final hasText = !saberPage.quill.controller.document.isEmpty();
          expect(
            page.elements.whereType<MarkdownElement>(),
            hasLength(hasText ? 1 : 0),
          );
        }

        await handle.close();
        expect(
          File('test/sbn_examples/$sample').readAsBytesSync(),
          originalBytes,
          reason: 'the original note must not change',
        );
      });
    }

    test('importing the same note twice makes a second notebook', () async {
      final note = await load('v19_pens.sbn2');
      final (first, _) = await importSaberNote(
        note: note,
        title: 'Penne',
        parent: temp,
      );
      final (second, _) = await importSaberNote(
        note: note,
        title: 'Penne',
        parent: temp,
      );
      expect(p.basename(first.root.path), 'Penne.ping');
      expect(p.basename(second.root.path), 'Penne (2).ping');
    });

    test('titles that are not valid folder names still import', () async {
      final note = await load('v19_pens.sbn2');
      final (notebook, _) = await importSaberNote(
        note: note,
        title: 'Fisica 1/2: onde?',
        parent: temp,
      );
      expect(notebook.root.parent.path, temp.path);
      expect(p.basename(notebook.root.path), 'Fisica 1_2_ onde_.ping');
      expect((await notebook.readManifest()).title, 'Fisica 1/2: onde?');
    });

    test('a failed import leaves no folder behind', () async {
      // The asset file is missing, so reading it fails mid-import.
      final copy = File(p.join(temp.path, 'note.sbn2'));
      File('test/sbn_examples/v19_separate_assets.sbn2').copySync(copy.path);
      final note = await EditorCoreInfo.loadFromFileContents(
        bsonBytes: copy.readAsBytesSync(),
        path: p.join(temp.path, 'note'),
        onlyFirstPage: false,
      );
      final out = Directory(p.join(temp.path, 'out'))..createSync();

      await expectLater(
        importSaberNote(note: note, title: 'Rotto', parent: out),
        throwsA(anything),
      );
      expect(out.listSync(), isEmpty);
    });
  });

  test('safeFolderName', () {
    expect(safeFolderName('Analisi 2'), 'Analisi 2');
    expect(safeFolderName(r'a/b\c:d*e?f"g<h>i|j'), 'a_b_c_d_e_f_g_h_i_j');
    expect(safeFolderName('  fine.  '), 'fine');
    expect(safeFolderName('...'), 'Notebook');
    expect(safeFolderName('CON'), 'CON_');
    expect(safeFolderName('nul.txt'), 'nul.txt_');
    final long = safeFolderName('è' * 300);
    expect(utf8.encode(long).length, lessThanOrEqualTo(200));
  });
}
