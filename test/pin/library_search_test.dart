import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/search/library_search.dart';
import 'package:ping_notes/pin/search/library_search_screen.dart';
import 'package:ping_notes/pin/search/pdf_text_store.dart';
import 'package:ping_notes/pin/search/text_matcher.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';

import '../utils/test_mock_channel_handlers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  late Directory documents;
  late Directory cache;
  late int extractions;
  late PdfTextStore store;

  /// Every PDF "contains" these pages.
  const pdfPages = [
    'Primo capitolo: la derivata di una funzione.',
    'Teorema di Lagrange: esem\x02pio svolto.',
  ];

  Future<void> notebook(
    String folder,
    String title, {
    String? markdown,
    bool pdf = true,
  }) async {
    final parent = Directory(p.join(documents.path, folder))
      ..createSync(recursive: true);
    await createNotebook(
      parent: parent,
      title: title,
      build: (staging) async {
        if (pdf) {
          File(p.join(staging.assetsDir.path, 'abc.pdf'))
            ..createSync(recursive: true)
            ..writeAsStringSync('%PDF fake');
        }
        return (
          pages: [
            for (var i = 0; i < 2; i++)
              PageData(
                id: PinId.generate('pg'),
                size: PageSize.a4Portrait,
                background: pdf
                    ? PdfBackground(asset: 'abc.pdf', page: i)
                    : const PatternBackground(),
                elements: [
                  if (markdown != null && i == 1)
                    MarkdownElement(
                      id: PinId.element(),
                      layout: MarkdownLayout.flow,
                      source: markdown,
                    ),
                ],
              ),
          ],
          settings: <String, Object?>{},
        );
      },
    );
  }

  setUpAll(() async {
    await FileManager.init(shouldWatchRootDirectory: false);
    await stows.recentFiles.waitUntilRead();
  });

  setUp(() async {
    final name = 'pin_library_search_${DateTime.now().microsecondsSinceEpoch}';
    documents = Directory(p.join(FileManager.documentsDirectory, name))
      ..createSync(recursive: true);
    cache = Directory.systemTemp.createTempSync('pin_text_cache_');
    extractions = 0;
    store = PdfTextStore(
      cache,
      read: (_) async {
        extractions++;
        return pdfPages;
      },
    );
    await notebook('', 'Analisi');
    await notebook(
      'Scuola/Fisica',
      'Meccanica',
      markdown: 'La derivata del moto',
    );
    await notebook('Scuola', 'Senza PDF', pdf: false, markdown: 'niente');
  });

  tearDown(() {
    documents.deleteSync(recursive: true);
    cache.deleteSync(recursive: true);
  });

  Future<List<NotebookResults>> run(
    String query, {
    SearchOptions options = const SearchOptions(),
    String folder = '/',
  }) async {
    final search = LibrarySearch(documents: documents, store: store);
    addTearDown(search.dispose);
    search.search(query, options, folder: folder);
    for (var i = 0; i < 400 && search.running; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(
      search.running,
      isFalse,
      reason:
          'stuck at ${search.done}/${search.total}, results ${search.results.length}',
    );
    return search.results;
  }

  test(
    'finds PDF text and Markdown in every folder, with page numbers',
    () async {
      final results = await run('derivata');
      expect(results.map((r) => r.title), ['Analisi', 'Meccanica']);
      final mechanics = results[1];
      expect(mechanics.path, '/Scuola/Fisica/Meccanica.ping');
      expect(mechanics.hits.map((h) => h.pageNumber), [1, 2]); // PDF, Markdown
      final snippet = mechanics.hits.first.snippet!;
      expect(snippet.match, 'derivata');
      expect(snippet.before, contains('capitolo: la'));
      expect(snippet.after, contains('di una funzione'));
    },
  );

  test('matches on a page are numbered as Ctrl+F orders them', () async {
    final mechanics = (await run('a'))
        .firstWhere((r) => r.title == 'Meccanica');
    for (final page in [1, 2]) {
      final onPage = mechanics.hits.where((h) => h.pageNumber == page);
      expect(onPage.map((h) => h.indexOnPage), [
        for (var i = 0; i < onPage.length; i++) i,
      ]);
    }
  });

  test('sheets are searched after their page, with its number', () async {
    final root = Directory(p.join(documents.path, 'Scuola', 'Senza PDF.ping'));
    final notebooks = NotebookStore();
    final handle = await notebooks.open(root);
    final first = handle.notebook.outline.pageIds.first;
    PageData sheet(String id, String text) => PageData(
      id: id,
      size: const PageSize(200, 200),
      elements: [
        MarkdownElement(
          id: 'el_$id',
          layout: MarkdownLayout.flow,
          source: text,
        ),
      ],
    );
    handle.notebook
      ..addSheet(first, SheetSide.right, sheet('pg_a', 'un corollario'))
      ..addSheet('pg_a', SheetSide.right, sheet('pg_b', 'altro corollario'));
    await handle.close();
    final hits = (await run('corollario')).single.hits;
    expect(hits.map((h) => (h.pageId, h.pageNumber, h.onSheet)), [
      ('pg_a', 1, true),
      ('pg_b', 1, true),
    ]);
    expect((await run('niente')).single.hits.single.onSheet, isFalse);
  });

  test('a folder limits the search to it and its subfolders', () async {
    final results = await run('derivata', folder: '/Scuola');
    expect(results.single.title, 'Meccanica');
  });

  test('titles, hyphenated words and options', () async {
    expect((await run('analisi')).single.hits.first.pageNumber, 0);
    // "esem-pio" across a line break, shown as printed.
    final hit = (await run('esempio')).first.hits.single;
    expect(hit.snippet!.match, 'esempio');
    expect(
      await run('Derivata', options: const SearchOptions(caseSensitive: true)),
      isEmpty,
    );
    final invalid = LibrarySearch(documents: documents, store: store);
    addTearDown(invalid.dispose);
    invalid.search('(', const SearchOptions(regex: true));
    expect(invalid.error, isNotNull);
    expect(invalid.running, isFalse);
  });

  test('each PDF is extracted once, then read from the cache', () async {
    await run('derivata');
    await run('lagrange');
    expect(extractions, 1);
    // A new store (next app start) reads the stored file.
    store = PdfTextStore(cache, read: (_) async => throw StateError('no'));
    expect(await run('lagrange'), hasLength(2));
  });

  test(
    'a damaged cache file is extracted again; a broken PDF is not retried',
    () async {
      await run('derivata');
      for (final file in cache.listSync().whereType<File>()) {
        file.writeAsStringSync('rotto');
      }
      await run('derivata');
      expect(extractions, 2);

      var tries = 0;
      store = PdfTextStore(
        Directory.systemTemp.createTempSync('pin_text_cache_'),
        read: (_) async {
          tries++;
          throw const FileSystemException('broken pdf');
        },
      );
      expect(await run('derivata'), hasLength(1)); // only the Markdown
      await run('derivata');
      expect(tries, 1);
    },
  );

  testWidgets(
    'sidebar with paths and snippets; a click previews the notebook',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final relative = '/${p.basename(documents.path)}';
      await tester.pumpWidget(
        MaterialApp(
          home: LibrarySearchScreen(folder: relative, store: store),
        ),
      );
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'derivata');
      for (
        var i = 0;
        i < 60 && find.text('Meccanica').evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 350));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
      expect(find.text('Meccanica'), findsOneWidget);
      expect(find.textContaining('Scuola › Fisica'), findsOneWidget);
      expect(find.text('p. 2'), findsWidgets);
      expect(find.textContaining('Click a result'), findsOneWidget);

      await tester.tap(find.text('p. 2').first);
      await tester.pump();
      final preview = tester.widget<PinNotebookScreen>(
        find.byType(PinNotebookScreen),
      );
      expect(preview.preview, isTrue);
      expect(preview.initialQuery, 'derivata');
      expect(find.byTooltip('Open full screen'), findsOneWidget);

      // Leave: let the preview close its notebook.
      await tester.pumpWidget(const SizedBox());
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
    },
  );
}
