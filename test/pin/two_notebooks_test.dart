import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/i18n/strings.g.dart';
import 'package:ping_notes/pages/home/browse.dart';
import 'package:ping_notes/pin/app/pin_files.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/merge/two_notebooks.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';

import '../utils/test_mock_channel_handlers.dart';

/// Two notebooks made into one: one after the other, or as two versions.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockFlutterSecureStorage();
  FlavorConfig.setup();

  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('two_notebooks_'));
  tearDown(() => temp.deleteSync(recursive: true));

  PageData page(
    String id,
    String text, {
    PageBackground background = const PatternBackground(),
    List<PinElement> more = const [],
  }) => PageData(
    id: id,
    size: PageSize.a4Portrait,
    background: background,
    elements: [
      MarkdownElement(id: 'el_$id', layout: MarkdownLayout.flow, source: text),
      ...more,
    ],
  );

  Future<NotebookDirectory> make(
    String name,
    List<PageData> pages, {
    List<String>? listed,
    Map<String, List<Attachment>> attachments = const {},
    List<Bookmark> bookmarks = const [],
    Map<String, String> pdfs = const {},
    Json settings = const {},
    Directory? parent,
    int format = Manifest.currentFormat,
  }) async {
    final made = await NotebookDirectory.prepare(
      Directory(p.join((parent ?? temp).path, '$name.ping')),
    );
    for (final MapEntry(key: asset, value: content) in pdfs.entries) {
      await made.assetFile(asset).writeAsString(content);
    }
    final files = {
      for (final page in pages) page.id: await made.writePage(page),
    };
    final manifest = Manifest(
      id: 'nb_$name',
      title: name,
      revision: 7,
      parentRevisionHash: 'abc',
      savedAt: DateTime.utc(2027),
      chapters: [
        Chapter(
          id: 'ch_1',
          title: 'Chapter of $name',
          items: [
            for (final id in listed ?? [for (final page in pages) page.id])
              PageRef(id),
            Chapter(id: 'ch_2', title: 'Empty one'),
          ],
        ),
      ],
      pages: {
        for (final page in pages)
          page.id: PageEntry(file: files[page.id]!, size: page.size),
      },
      attachments: attachments,
      bookmarks: bookmarks,
      settings: settings,
    );
    // A newer format cannot be committed.
    await made.manifestFile.writeAsBytes(
      Manifest.fromJson({...manifest.toJson(), 'format': format}).encode(),
    );
    return made;
  }

  /// Every file with its content, to see that nothing touched it.
  Map<String, String> snapshot(NotebookDirectory notebook) => {
    for (final file in notebook.root.listSync(recursive: true))
      if (file is File) file.path: String.fromCharCodes(file.readAsBytesSync()),
  };

  Future<List<String>> texts(NotebookDirectory notebook) async {
    final manifest = await notebook.readManifest();
    return [
      for (final id in manifest.pageIds)
        (await notebook.readPage(
          id,
          manifest.pages[id]!,
          standardElements,
        )).elements.whereType<MarkdownElement>().map((e) => e.source).join('|'),
    ];
  }

  /// What the app saves as a file has everything.
  Future<void> expectWhole(NotebookDirectory notebook) async {
    final manifest = await notebook.readManifest();
    expect(manifest.problems(), isEmpty);
    final file = File(p.join(temp.path, 'whole.zip'));
    expect((await PingFile.write(notebook, file)).problems, isEmpty);
  }

  Future<PageData> readPage(NotebookDirectory notebook, String id) async =>
      notebook.readPage(
        id,
        (await notebook.readManifest()).pages[id]!,
        standardElements,
      );

  // Real names: files are checked against their content.
  const pdfA =
      '559aead08264d5795d3909718cdd05abd49572e84fe55590eef31a88a08fdffd.pdf';
  const pdfB =
      'df7e70e5021544f4834bbee64a9e3789febc4be81470df629cad6ddb03320a5c.pdf';

  group('join', () {
    test('one after the other, with all that is in them', () async {
      const unknown = {'id': 'el_x', 'type': 'hologram', 'v': 9, 'deep': 3};
      final a = await make(
        'A',
        [
          page(
            'pg_1',
            'a1',
            background: const PdfBackground(asset: pdfA, page: 0),
          ),
          page('pg_2', 'a2'),
          page('pg_3', 'note'),
        ],
        listed: ['pg_1', 'pg_2'],
        attachments: {
          'pg_2': const [
            Attachment(pageId: 'pg_3', kind: Attachment.postIt, x: 5, y: 6),
          ],
        },
        bookmarks: const [Bookmark(id: 'bm_1', pageId: 'pg_2', title: 'Here')],
        pdfs: {pdfA: 'A'},
        settings: {
          'lineHeight': 30,
          PingFile.fileNamesKey: {pdfA: 'one.pdf'},
        },
      );
      final b = await make(
        'B',
        [
          // The same ids as in the other.
          page(
            'pg_1',
            'b1',
            background: const PdfBackground(asset: pdfB, page: 0),
          ),
          page('pg_2', 'b2', more: [standardElements.decode(unknown)]),
        ],
        pdfs: {pdfB: 'B'},
        settings: {
          'lineHeight': 50,
          PingFile.fileNamesKey: {pdfB: 'two.pdf'},
        },
      );
      final before = [snapshot(a), snapshot(b)];

      final made = await joinNotebooks(
        first: a,
        second: b,
        parent: temp,
        title: 'A/B',
      );
      expect(p.basename(made.root.path), 'A_B.ping');
      expect(await texts(made), ['a1', 'a2', 'b1', 'b2']);
      await expectWhole(made);

      final manifest = await made.readManifest();
      expect(manifest.title, 'A/B');
      expect(manifest.id, isNot(anyOf('nb_A', 'nb_B')));
      expect(manifest.chapters.map((c) => c.title), [
        'Chapter of A',
        'Chapter of B',
      ]);
      expect(manifest.chapters.first.items.last, isA<Chapter>());
      expect(
        manifest.pages.keys.toSet().intersection({'pg_1', 'pg_2'}),
        isEmpty,
      );
      final second = manifest.pageIds.elementAt(1);
      final postIt = manifest.attachments[second]!.single;
      expect((postIt.x, postIt.y, postIt.isPostIt), (5, 6, true));
      expect(manifest.bookmarks.single.pageId, second);
      expect(manifest.settings['lineHeight'], 30);
      expect(manifest.settings[PingFile.fileNamesKey], {
        pdfA: 'one.pdf',
        pdfB: 'two.pdf',
      });
      final last = await readPage(made, manifest.pageIds.last);
      final kept = {...last.elements.last.toJson()};
      expect(kept.remove('id'), isNot('el_x'));
      expect(kept, {...unknown}..remove('id'));

      expect([snapshot(a), snapshot(b)], before);
    });

    test('with itself, and under a name that is taken', () async {
      final a = await make('A', [page('pg_1', 'a1')]);
      final made = await joinNotebooks(
        first: a,
        second: a,
        parent: temp,
        title: 'A',
      );
      expect(p.basename(made.root.path), 'A (2).ping');
      expect(await texts(made), ['a1', 'a1']);
      await expectWhole(made);
    });

    test('nothing is made if something cannot be read', () async {
      final good = await make('Good', [page('pg_1', 'a1')]);
      final noPage = await make('No page', [page('pg_1', 'b1')]);
      for (final file in noPage.pagesDir.listSync()) {
        file.deleteSync();
      }
      final noPdf = await make('No PDF', [
        page(
          'pg_1',
          'c',
          background: const PdfBackground(asset: pdfA, page: 0),
        ),
      ]);
      final newer = await make('Newer', [page('pg_1', 'd')], format: 99);
      final noManifest = await make('No manifest', [page('pg_1', 'e')]);
      noManifest.manifestFile.writeAsStringSync('{');

      final before = temp.listSync().length;
      for (final bad in [noPage, noPdf, newer, noManifest]) {
        for (final (ours, theirs) in [(good, bad), (bad, good)]) {
          await expectLater(
            joinNotebooks(
              first: ours,
              second: theirs,
              parent: temp,
              title: 'Joined',
            ),
            throwsException,
            reason: bad.root.path,
          );
        }
      }
      expect(temp.listSync().length, before);
    });
  });

  group('versions', () {
    test('all is kept, and what differs is in doubt', () async {
      final a = await make(
        'A',
        [page('pg_1', 'same'), page('pg_2', 'from a'), page('pg_3', 'only a')],
        pdfs: {pdfA: 'A'},
      );
      final b = await make(
        'B',
        [
          page('pg_1', 'same'),
          page('pg_2', 'from b'),
          page(
            'pg_4',
            'only b',
            background: const PdfBackground(asset: pdfB, page: 0),
          ),
        ],
        pdfs: {pdfB: 'B'},
      );
      expect(
        areVersions(await a.readManifest(), await b.readManifest()),
        isTrue,
      );
      final before = [snapshot(a), snapshot(b)];

      final made = await mergeVersions(
        ours: a,
        theirs: b,
        parent: temp,
        title: 'Both',
      );
      await expectWhole(made);
      expect(
        await texts(made),
        unorderedEquals([
          'same',
          anyOf('from a', 'from b'),
          'only a',
          'only b',
        ]),
      );
      final manifest = await made.readManifest();
      expect(manifest.title, 'Both');
      expect(manifest.id, isNot(anyOf('nb_A', 'nb_B')));
      expect((manifest.revision, manifest.parentRevisionHash), (0, null));
      final conflict = manifest.pages['pg_2']!.conflict!;
      expect(manifest.pages.values.where((e) => e.conflict != null).length, 1);
      expect(conflict.versions.map((v) => v.device), {'A', 'B'});
      expect(
        {
          for (final version in conflict.versions)
            (await made.readPage(
              'pg_2',
              PageEntry(file: version.file),
              standardElements,
            )).elements.whereType<MarkdownElement>().single.source,
        },
        {'from a', 'from b'},
      );
      expect([snapshot(a), snapshot(b)], before);

      // Its doubts stay if it is merged again, and are not lost by joining.
      final again = await mergeVersions(
        ours: made,
        theirs: a,
        parent: temp,
        title: 'Again',
      );
      await expectWhole(again);
      expect((await again.readManifest()).pages['pg_2']!.conflict, isNotNull);
      await expectLater(
        joinNotebooks(first: a, second: made, parent: temp, title: 'J'),
        throwsA(isA<PagesInDoubtException>()),
      );
    });

    test('two notebooks made apart are not versions', () async {
      final a = await make('A', [page('pg_1', 'a')]);
      final b = await make('B', [page('pg_2', 'b')]);
      expect(
        areVersions(await a.readManifest(), await b.readManifest()),
        isFalse,
      );
    });
  });

  testWidgets('from the library', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final library = Directory('${temp.path}/notes')..createSync();
    await tester.runAsync(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => temp.path,
          );
      await FileManager.init(
        documentsDirectory: library.path,
        shouldWatchRootDirectory: false,
      );
      await stows.recentFiles.waitUntilRead();
      await make('Maths', [page('pg_1', 'm')], parent: library);
      await make('Physics', [page('pg_2', 'f')], parent: library);
      await make('Maths copy', [page('pg_1', 'm2')], parent: library);
      await pinFiles.start();
      await pinFiles.look();
    });
    final router = GoRouter(
      initialLocation: '/home/browse',
      routes: [
        GoRoute(
          path: '/home/:subpage',
          builder: (context, state) => const Scaffold(body: BrowsePage()),
        ),
      ],
    );
    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp.router(routerConfig: router)),
    );
    Future<void> settle() async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    Future<void> select(String name) async {
      await tester.longPress(find.text(name).first);
      await settle();
    }

    /// Every step on the disk needs a turn.
    Future<void> settleUntil(Finder finder) async {
      for (var i = 0; i < 30 && finder.evaluate().isEmpty; i++) {
        await settle();
      }
      if (finder.evaluate().isEmpty) {
        final texts = find.byType(Text).evaluate().map((e) => e.widget);
        fail('No $finder in $texts');
      }
      await settle();
    }

    await settle();
    await select('Maths');
    expect(find.byTooltip('Merge'), findsNothing);
    await select('Physics');
    await tester.tap(find.byTooltip('Merge'));
    await settleUntil(find.text('Merge'));
    expect(find.text('Join two different notebooks'), findsOneWidget);
    expect(find.text('These two have no page in common.'), findsOneWidget);
    expect(find.text('1. Maths\n2. Physics'), findsOneWidget);
    await tester.tap(find.byTooltip('Swap'));
    await settle();
    expect(find.text('Physics + Maths'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Merge'));
    await settleUntil(find.text('Made "Physics + Maths".'));
    expect(find.text('Physics + Maths'), findsWidgets);
    expect(find.byTooltip('Merge'), findsNothing);
    final joined = NotebookDirectory(
      PinNotebookFiles.directoryOf('/Physics + Maths.ping'),
    );
    expect(await tester.runAsync(() => texts(joined)), ['f', 'm']);

    // The message goes away by itself.
    await tester.pump(const Duration(seconds: 5));
    await settle();
    expect(find.text('Open'), findsNothing);
    await select('Maths');
    await select('Maths copy');
    await tester.tap(find.byTooltip('Merge'));
    await settleUntil(find.text('Merge'));
    expect(find.textContaining('Everything in either is kept'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Merge'));
    await settleUntil(find.text('Made "Maths (merged)".'));
    final merged = NotebookDirectory(
      PinNotebookFiles.directoryOf('/Maths (merged).ping'),
    );
    final manifest = (await tester.runAsync(merged.readManifest))!;
    expect(manifest.pages['pg_1']!.conflict, isNotNull);

    // They are files like the others.
    final files = [
      for (final name in [
        'Maths',
        'Physics',
        'Physics + Maths',
        'Maths (merged)',
      ])
        File('${library.path}/$name.ping'),
    ];
    unawaited(pinFiles.look());
    for (var i = 0; i < 20 && !files.every((f) => f.existsSync()); i++) {
      await settle();
    }
    expect(files.where((file) => !file.existsSync()), isEmpty);
    await settle();
    expect(tester.takeException(), isNull);
    await tester.runAsync(pinFiles.stop);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 6));
  });
}
