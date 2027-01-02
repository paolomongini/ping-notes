import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/import/pdf_import.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_cache.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_grid.dart';

Future<ui.Image> blankImage(int w, int h) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
      .drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint());
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  return image;
}

TileKey key(int tx, {int level = 0, int page = 0}) =>
    (asset: 'a.pdf', page: page, level: level, tx: tx, ty: 0);

(TileKey, ui.Rect, ui.Size) request(TileKey k) =>
    (k, const ui.Rect.fromLTWH(0, 0, 4, 4), const ui.Size(4, 4));

void main() {
  group('TileLevel', () {
    test('levels are steps of √2 and cover the requested resolution', () {
      for (final ppp in [0.05, 0.3, 1, 1.4, 1.5, 2, 3, 7.9, 20]) {
        final level = TileLevel.forPixelsPerPoint(ppp.toDouble());
        expect(
          TileLevel.pixelsPerPoint(level),
          greaterThanOrEqualTo(ppp - 1e-9),
        );
        expect(TileLevel.pixelsPerPoint(level - 1), lessThan(ppp));
      }
      expect(TileLevel.forPixelsPerPoint(1), 0);
      expect(TileLevel.forPixelsPerPoint(2), 2);
    });

    test('the base level fits the whole page in one tile', () {
      for (final size in [
        PageSize.a4Portrait,
        PageSize.slide16x9,
        const PageSize(3000, 200),
      ]) {
        final grid = TileGrid(size, TileLevel.baseFor(size));
        expect((grid.columns, grid.rows), (1, 1));
        expect(
          max(grid.fullWidth, grid.fullHeight),
          greaterThan(tileSizePx / 2),
        );
      }
    });
  });

  group('TileGrid', () {
    final grid = TileGrid(PageSize.a4Portrait, 4); // 4 px per point

    test('tiles cover the page exactly', () {
      expect(grid.columns, (595.2756 * 4 / tileSizePx).ceil());
      expect(grid.rows, (841.8898 * 4 / tileSizePx).ceil());
      final last = grid.pixelRect(grid.columns - 1, grid.rows - 1);
      expect(last.right, grid.fullWidth.ceilToDouble());
      expect(last.bottom, grid.fullHeight.ceilToDouble());
      expect(grid.pointRect(1, 0).left, closeTo(tileSizePx / 4, 1e-9));
    });

    test('covering returns exactly the tiles touching the area', () {
      final random = Random(7);
      for (var i = 0; i < 200; i++) {
        final area = ui.Rect.fromLTWH(
          random.nextDouble() * 700 - 50,
          random.nextDouble() * 900 - 50,
          random.nextDouble() * 300,
          random.nextDouble() * 300,
        );
        final expected = {
          for (var ty = 0; ty < grid.rows; ty++)
            for (var tx = 0; tx < grid.columns; tx++)
              if (grid.pointRect(tx, ty).overlaps(area)) (tx, ty),
        };
        expect(grid.covering(area).toSet(), expected);
      }
      expect(grid.covering(ui.Rect.zero), isEmpty);
    });
  });

  group('TileCache', () {
    test('renders wanted tiles, a few at a time, without duplicates', () async {
      final started = <TileKey>[];
      final pending = <TileKey, Completer<ui.Image?>>{};
      final cache = TileCache(
        concurrency: 2,
        rasterize: (k, _, _, _) {
          started.add(k);
          return (pending[k] = Completer()).future;
        },
      );
      addTearDown(cache.dispose);
      var notified = 0;
      cache.addListener(() => notified++);

      final owner = Object();
      cache.want(owner, [request(key(0)), request(key(1)), request(key(2))]);
      cache.want(owner, [request(key(0)), request(key(1)), request(key(2))]);
      expect(started, [key(0), key(1)]);

      pending[key(0)]!.complete(await blankImage(4, 4));
      await pumpEventQueue();
      expect(cache.contains(key(0)), isTrue);
      expect(started, [key(0), key(1), key(2)]);
      expect(notified, 1);
    });

    test('tiles nobody wants any more are cancelled and not stored', () async {
      final jobs = <TileKey, TileJob>{};
      final pending = <TileKey, Completer<ui.Image?>>{};
      final cache = TileCache(
        rasterize: (k, _, _, job) {
          jobs[k] = job;
          return (pending[k] = Completer()).future;
        },
      );
      addTearDown(cache.dispose);
      final owner = Object();
      cache.want(owner, [request(key(0))]);
      var cancelledCallback = false;
      jobs[key(0)]!.onCancel = () => cancelledCallback = true;

      cache.release(owner);
      expect(jobs[key(0)]!.cancelled, isTrue);
      expect(cancelledCallback, isTrue);
      pending[key(0)]!.complete(await blankImage(4, 4));
      await pumpEventQueue();
      expect(cache.contains(key(0)), isFalse);
    });

    test('a tile another view still wants is not cancelled', () async {
      final jobs = <TileKey, TileJob>{};
      final cache = TileCache(
        rasterize: (k, _, _, job) {
          jobs[k] = job;
          return Completer<ui.Image?>().future;
        },
      );
      addTearDown(cache.dispose);
      final a = Object();
      final b = Object();
      cache.want(a, [request(key(0))]);
      cache.want(b, [request(key(0))]);
      cache.release(a);
      expect(jobs[key(0)]!.cancelled, isFalse);
    });

    test('least recently used tiles go first beyond the budget', () async {
      final cache = TileCache(
        budgetBytes: 3 * 16 * 16 * 4,
        rasterize: (_, _, _, _) => blankImage(16, 16),
      );
      addTearDown(cache.dispose);
      final owner = Object();
      for (var i = 0; i < 3; i++) {
        cache.want(owner, [request(key(i))]);
        await pumpEventQueue();
      }
      expect(cache.length, 3);
      cache.get(key(0)); // touch: now most recently used
      cache.want(owner, [request(key(3))]);
      await pumpEventQueue();
      expect(cache.keys.toSet(), {key(0), key(2), key(3)});
      expect(cache.bytes, lessThanOrEqualTo(3 * 16 * 16 * 4));
    });

    test('a failed tile does not stop the others and is not retried', () async {
      var attempts = 0;
      final cache = TileCache(
        concurrency: 1,
        rasterize: (k, _, _, _) async {
          if (k == key(0)) {
            attempts++;
            throw StateError('broken page');
          }
          return blankImage(4, 4);
        },
      );
      addTearDown(cache.dispose);
      final owner = Object();
      cache.want(owner, [request(key(0)), request(key(1))]);
      await pumpEventQueue();
      cache.want(owner, [request(key(0)), request(key(1))]);
      await pumpEventQueue();
      expect(cache.contains(key(1)), isTrue);
      expect(attempts, 1);
    });
  });

  group('importPdf', () {
    late Directory temp;
    setUp(() => temp = Directory.systemTemp.createTempSync('pin_pdf_test_'));
    tearDown(() => temp.deleteSync(recursive: true));

    test('one page per PDF page, at its size, PDF stored once', () async {
      final pdf = File(p.join(temp.path, 'Dispense fisica.pdf'))
        ..writeAsStringSync('%PDF-1.7 finto');
      final notebook = await importPdf(
        pdf: pdf,
        parent: temp,
        readSizes: (_) async => [
          PageSize.a4Portrait,
          PageSize.a4Landscape,
          PageSize.letterPortrait,
        ],
      );
      expect(p.basename(notebook.root.path), 'Dispense fisica.ping');

      final handle = await NotebookStore().open(notebook.root);
      final nb = handle.notebook;
      expect(nb.outline.title, 'Dispense fisica');
      final ids = nb.outline.pageIds.toList();
      expect(ids, hasLength(3));
      expect(nb.pageSize(ids[1]), PageSize.a4Landscape);
      final assets = <String>{};
      for (final (index, id) in ids.indexed) {
        final background = (await nb.page(id)).background as PdfBackground;
        expect(background.page, index);
        assets.add(background.asset);
      }
      expect(assets, hasLength(1));
      expect(
        notebook.assetFile(assets.single).readAsStringSync(),
        '%PDF-1.7 finto',
      );
      await handle.close();
      expect(pdf.existsSync(), isTrue);
    });

    test('a PDF without pages is refused and leaves nothing', () async {
      final pdf = File(p.join(temp.path, 'vuoto.pdf'))..writeAsStringSync('x');
      await expectLater(
        importPdf(pdf: pdf, parent: temp, readSizes: (_) async => []),
        throwsFormatException,
      );
      expect(temp.listSync().map((e) => p.basename(e.path)), ['vuoto.pdf']);
    });
  });

  test('a tile that renders to nothing is not retried', () async {
    var attempts = 0;
    final cache = TileCache(
      rasterize: (_, _, _, _) async {
        attempts++;
        return null; // e.g. a page beyond the end of the PDF
      },
    );
    addTearDown(cache.dispose);
    final owner = Object();
    cache.want(owner, [request(key(0))]);
    await pumpEventQueue();
    cache.want(owner, [request(key(0))]);
    await pumpEventQueue();
    expect(attempts, 1);
  });
}
