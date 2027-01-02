import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

void main() {
  late Directory temp;
  late Directory root;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('pin_test_');
    root = Directory(
      p.join(temp.path, 'Analisi${NotebookDirectory.extension}'),
    );
  });

  tearDown(() => temp.deleteSync(recursive: true));

  List<String> filesIn(Directory dir) =>
      dir.listSync().map((e) => p.basename(e.path)).toList()..sort();

  /// Adds a page with [text] to the first chapter and commits.
  Future<(Manifest, PageData)> addPage(
    NotebookDirectory notebook,
    Manifest manifest,
    String text,
  ) async {
    final page = PageData(
      id: PinId.page(),
      size: PageSize.a4Portrait,
      elements: [
        MarkdownElement(
          id: PinId.element(),
          layout: MarkdownLayout.flow,
          source: text,
        ),
      ],
    );
    final file = await notebook.writePage(page);
    final chapter = manifest.chapters.first;
    final next = manifest.copyWith(
      revision: manifest.revision + 1,
      chapters: [
        Chapter(
          id: chapter.id,
          title: chapter.title,
          items: [...chapter.items, PageRef(page.id)],
        ),
        ...manifest.chapters.skip(1),
      ],
      pages: {
        ...manifest.pages,
        page.id: PageEntry(file: file),
      },
    );
    await notebook.commit(next);
    return (next, page);
  }

  test('create makes a readable notebook with one empty page', () async {
    final notebook = await NotebookDirectory.create(root, title: 'Analisi');
    final manifest = await notebook.readManifest();

    expect(manifest.title, 'Analisi');
    expect(manifest.problems(), isEmpty);
    expect(manifest.pageIds, hasLength(1));

    final pageId = manifest.pageIds.single;
    final page = await notebook.readPage(
      pageId,
      manifest.pages[pageId]!,
      standardElements,
    );
    expect(page.size, PageSize.a4Portrait);
    expect(page.elements, isEmpty);
    expect(filesIn(root), ['assets', 'manifest.json', 'pages']);
  });

  test('create refuses a non-empty folder', () async {
    root.createSync();
    File(p.join(root.path, 'something')).writeAsStringSync('x');
    expect(
      () => NotebookDirectory.create(root, title: 'x'),
      throwsArgumentError,
    );
  });

  test('pages written and committed read back identical', () async {
    final notebook = await NotebookDirectory.create(root, title: 'Analisi');
    final (manifest, page) = await addPage(
      notebook,
      await notebook.readManifest(),
      r'Sia $f$ continua.',
    );

    final reread = await NotebookDirectory(root).readManifest();
    expect(reread.toJson(), manifest.toJson());
    final back = await notebook.readPage(
      page.id,
      reread.pages[page.id]!,
      standardElements,
    );
    expect(back.toJson(), page.toJson());
  });

  test('writing the same page twice creates one file', () async {
    final notebook = await NotebookDirectory.create(root, title: 'x');
    final page = PageData(id: PinId.page(), size: PageSize.a5Portrait);
    final first = await notebook.writePage(page);
    final modified = notebook.pagesDir.childFile(first).lastModifiedSync();
    final second = await notebook.writePage(page);
    expect(second, first);
    expect(notebook.pagesDir.childFile(first).lastModifiedSync(), modified);
  });

  test('crash before commit leaves the previous version intact', () async {
    final notebook = await NotebookDirectory.create(root, title: 'x');
    final before = await notebook.readManifest();

    // Simulate a crash: a new page file was written, the manifest was being
    // written to a temp file, and the app died before the rename.
    final orphan = PageData(id: PinId.page(), size: PageSize.a4Portrait);
    await notebook.writePage(orphan);
    File('${notebook.manifestFile.path}.wabc$tempFileSuffix')
        .writeAsStringSync('{"format": 1, "id": "nb_trunc');

    final after = await NotebookDirectory(root).readManifest();
    expect(after.toJson(), before.toJson());
    expect(after.pages.containsKey(orphan.id), isFalse);
  });

  test('cleanup removes orphan pages and temp files, keeps the rest', () async {
    final notebook = await NotebookDirectory.create(root, title: 'x');
    final base = await notebook.readManifest();
    final (current, _) = await addPage(notebook, base, 'nuova');

    // A page file only the old (base) version used.
    final firstId = base.pageIds.single;
    final oldVersion = PageData(
      id: firstId,
      size: PageSize.a4Portrait,
      elements: [
        MarkdownElement(
          id: PinId.element(),
          layout: MarkdownLayout.flow,
          source: 'vecchia',
        ),
      ],
    );
    final oldFile = await notebook.writePage(oldVersion);
    final baseWithOld = base.copyWith(
      pages: {firstId: PageEntry(file: oldFile)},
    );

    final orphan = await notebook.writePage(
      PageData(id: PinId.page(), size: PageSize.a4Portrait),
    );
    File(p.join(notebook.pagesDir.path, 'x.json.wq$tempFileSuffix'))
        .writeAsStringSync('partial');

    await notebook.history.add(baseWithOld, DateTime.utc(2027));
    expect(await notebook.deleteTemporaryFiles(), ['x.json.wq$tempFileSuffix']);
    final (:deleted, :archived) = await notebook.history.tidy(current);

    expect(deleted, [orphan]);
    expect(archived, [oldFile]);
    final remaining = [
      ...filesIn(notebook.pagesDir),
      for (final name in filesIn(notebook.history.pagesDir))
        name.replaceFirst('.gz', ''),
    ];
    for (final entry in [
      ...current.pages.values,
      ...baseWithOld.pages.values,
    ]) {
      expect(remaining, contains(entry.file));
    }
  });

  test('missing manifest is a format error', () async {
    root.createSync();
    expect(
      NotebookDirectory(root).readManifest(),
      throwsA(isA<NotebookFormatException>()),
    );
  });

  test('truncated manifest is a format error', () async {
    final notebook = await NotebookDirectory.create(root, title: 'x');
    final bytes = notebook.manifestFile.readAsBytesSync();
    notebook.manifestFile.writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2));
    expect(notebook.readManifest(), throwsA(isA<NotebookFormatException>()));
  });

  test('manifest with wrong field types is a format error', () async {
    final notebook = await NotebookDirectory.create(root, title: 'x');
    notebook.manifestFile.writeAsStringSync(
      '{"format": "uno", "id": 3, "title": null}',
    );
    expect(notebook.readManifest(), throwsA(isA<NotebookFormatException>()));
  });

  test('missing or corrupt page file is reported for that page', () async {
    final notebook = await NotebookDirectory.create(root, title: 'x');
    final manifest = await notebook.readManifest();
    final pageId = manifest.pageIds.single;
    final entry = manifest.pages[pageId]!;

    notebook.pageFile(entry.file).writeAsStringSync('{"id": ');
    await expectLater(
      notebook.readPage(pageId, entry, standardElements),
      throwsA(
        isA<PageUnreadableException>().having(
          (e) => e.pageId,
          'pageId',
          pageId,
        ),
      ),
    );

    notebook.pageFile(entry.file).deleteSync();
    await expectLater(
      notebook.readPage(pageId, entry, standardElements),
      throwsA(isA<PageUnreadableException>()),
    );
  });

  test('a page file holding another page is rejected', () async {
    final notebook = await NotebookDirectory.create(root, title: 'x');
    final manifest = await notebook.readManifest();
    final pageId = manifest.pageIds.single;
    await expectLater(
      notebook.readPage('pg_other', manifest.pages[pageId]!, standardElements),
      throwsA(isA<PageUnreadableException>()),
    );
  });

  test('a newer format can be read but not committed', () async {
    final notebook = await NotebookDirectory.create(root, title: 'x');
    final json = (await notebook.readManifest()).toJson()
      ..['format'] = Manifest.currentFormat + 1;
    final newer = Manifest.fromJson(json);
    notebook.manifestFile.writeAsBytesSync(newer.encode());

    final read = await notebook.readManifest();
    expect(read.isNewerFormat, isTrue);
    expect(notebook.commit(read), throwsA(isA<NotebookReadOnlyException>()));
  });

  test('commit refuses a manifest pointing to unwritten pages', () async {
    final notebook = await NotebookDirectory.create(root, title: 'x');
    final manifest = await notebook.readManifest();
    final bad = manifest.copyWith(
      pages: {
        ...manifest.pages,
        'pg_ghost': const PageEntry(file: 'pg_ghost.0.json'),
      },
    );
    expect(notebook.commit(bad), throwsStateError);
    expect((await notebook.readManifest()).toJson(), manifest.toJson());
  });

  test('assets are stored once, named by content', () async {
    final notebook = await NotebookDirectory.create(root, title: 'x');
    final pdf = Uint8List.fromList('%PDF-1.7 fake'.codeUnits);
    final a = await notebook.putAsset(pdf, '.PDF');
    final b = await notebook.putAsset(Uint8List.fromList(pdf), 'pdf');
    expect(a, b);
    expect(a, matches(RegExp(r'^[0-9a-f]{64}\.pdf$')));
    expect(filesIn(notebook.assetsDir), [a]);
    expect(notebook.assetFile(a).readAsBytesSync(), pdf);
  });
}

extension on Directory {
  File childFile(String name) => File(p.join(path, name));
}
