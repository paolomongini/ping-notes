import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/components/canvas/_circle_stroke.dart';
import 'package:ping_notes/components/canvas/_rectangle_stroke.dart';
import 'package:ping_notes/components/canvas/image/editor_image.dart';
import 'package:ping_notes/data/editor/editor_core_info.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/tools/stroke_properties.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_render.dart';
import 'package:ping_notes/pin/import/saber_import.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

import '../utils/test_mock_channel_handlers.dart';

Rect bounds(List<Offset> points) {
  var left = double.infinity, top = double.infinity;
  var right = -double.infinity, bottom = -double.infinity;
  for (final point in points) {
    if (point.dx < left) left = point.dx;
    if (point.dy < top) top = point.dy;
    if (point.dx > right) right = point.dx;
    if (point.dy > bottom) bottom = point.dy;
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  BackgroundIsolateBinaryMessenger.ensureInitialized(
    ServicesBinding.rootIsolateToken!,
  );
  setupMockPathProvider();
  FlavorConfig.setup();

  late Directory temp;
  setUpAll(() async {
    await FileManager.init(shouldWatchRootDirectory: false);
    StrokeOptionsExtension.setDefaults();
    FileManager.shouldUseRawFilePath = true;
    EditorImage.shouldLoadOutImmediately = true;
  });
  setUp(() => temp = Directory.systemTemp.createTempSync('pin_ink_test_'));
  tearDown(() => temp.deleteSync(recursive: true));

  for (final sample in [
    'v19_pens.sbn2',
    'v19_shape_strokes.sbn2',
    'v18_highlighter.sbn2',
    'v18_pencil.sbn2',
    'v17_squiggles.sbn2',
  ]) {
    test('$sample: Pin draws the same ink as Saber', () async {
      final path = 'test/sbn_examples/$sample';
      final note = await EditorCoreInfo.loadFromFileContents(
        bsonBytes: File(path).readAsBytesSync(),
        path: path.substring(0, path.lastIndexOf('.')),
        onlyFirstPage: false,
      );
      final (json, assets) = note.toJson();
      final converter = SaberConverter(
        notebook: await NotebookDirectory.prepare(
          Directory(p.join(temp.path, 'x.ping')),
        ),
        assetBytes: assets.getBytes,
      );
      final pages = await converter.convert(json);

      // Saber strokes as loaded fresh (not mutated by the conversion).
      final original = await EditorCoreInfo.loadFromFileContents(
        bsonBytes: File(path).readAsBytesSync(),
        path: path.substring(0, path.lastIndexOf('.')),
        onlyFirstPage: false,
      );

      var compared = 0;
      for (final (index, page) in pages.indexed) {
        final scale = page.size.width / original.pages[index].size.width;
        final pinStrokes = page.elements.whereType<StrokeElement>().toList();
        final saberStrokes = original.pages[index].strokes;
        expect(pinStrokes, hasLength(saberStrokes.length));

        for (final (i, element) in pinStrokes.indexed) {
          final saber = saberStrokes[i];
          final pin = StrokeRender.penStroke(element);
          expect(identical(pin, StrokeRender.penStroke(element)), isTrue);
          expect(pin.toolId, saber.toolId);
          expect(pin.color, saber.color);
          expect(pin.options.size, closeTo(saber.options.size * scale, 1e-6));

          if (saber is CircleStroke) {
            final circle = pin as CircleStroke;
            expect(circle.radius, closeTo(saber.radius * scale, 1e-6));
          } else if (saber is RectangleStroke) {
            final rect = (pin as RectangleStroke).rect;
            expect(rect.width, closeTo(saber.rect.width * scale, 1e-6));
          } else {
            final expected = bounds(saber.highQualityPolygon);
            final actual = bounds(pin.highQualityPolygon);
            // Same shape, scaled; float32 storage allows a hair of error.
            final tolerance = 0.02 * expected.longestSide * scale + 0.5;
            expect(actual.left, closeTo(expected.left * scale, tolerance));
            expect(actual.top, closeTo(expected.top * scale, tolerance));
            expect(actual.right, closeTo(expected.right * scale, tolerance));
            expect(actual.bottom, closeTo(expected.bottom * scale, tolerance));
          }
          compared++;
        }

        // Painting the page must not throw, with or without shaders.
        final recorder = ui.PictureRecorder();
        InkPainter(
          strokes: pinStrokes,
          pageWidth: page.size.width,
          scale: 1,
        ).paint(ui.Canvas(recorder), Size(page.size.width, page.size.height));
        recorder.endRecording().dispose();
      }
      expect(compared, greaterThan(0));
    });
  }
}
