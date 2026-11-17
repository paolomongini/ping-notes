import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/stroke/stroke_element.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/storage/atomic_file.dart';
import 'package:saber/pin/storage/notebook_directory.dart';
import 'package:saber/pin/storage/notebook_store.dart';

StrokeElement stroke() => StrokeElement(
  id: PinId.element(),
  tool: 'fountainPen',
  color: 0xff000000,
  size: 2,
  points: Float32List.fromList([1, 2, 0.5, 3, 4, 0.5]),
);

Future<void> waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition never became true');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late Directory temp;
  late Directory root;
  late NotebookStore store;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('pin_store_test_');
    root = Directory(p.join(temp.path, 'Analisi.pin'));
    await NotebookDirectory.create(root, title: 'Analisi');
    store = NotebookStore(saveDelay: const Duration(milliseconds: 20));
  });

  tearDown(() async {
    // Undo any permission changes so the folder can be deleted.
    for (final dir in [root, Directory(p.join(root.path, 'pages'))]) {
      if (dir.existsSync()) await Process.run('chmod', ['u+rwx', dir.path]);
    }
    temp.deleteSync(recursive: true);
  });

  /// What a fresh app launch would see on disk.
  Future<Map<String, Object?>> onDisk() async {
    final freshStore = NotebookStore();
    final handle = await freshStore.open(root);
    final notebook = handle.notebook;
    final result = {
      'outline': notebook.outline.toJson(),
      'pages': {
        for (final id in notebook.outline.pageIds)
          id: (await notebook.page(id)).toJson(),
      },
    };
    await handle.close();
    return result;
  }

  Future<Map<String, Object?>> inMemory(NotebookHandle handle) async => {
    'outline': handle.notebook.outline.toJson(),
    'pages': {
      for (final id in handle.notebook.outline.pageIds)
        id: (await handle.notebook.page(id)).toJson(),
    },
  };

  String firstPage(NotebookHandle handle) =>
      handle.notebook.outline.pageIds.first;

  String firstChapter(NotebookHandle handle) =>
      handle.notebook.outline.chapters.first.id;

  int pageFileCount() =>
      Directory(p.join(root.path, 'pages')).listSync().length;

  test('the same folder opens as one shared notebook', () async {
    final a = await store.open(root);
    final b = await store.open(Directory('${root.path}/../Analisi.pin/'));
    final both = await Future.wait([store.open(root), store.open(root)]);
    expect(identical(a.notebook, b.notebook), isTrue);
    expect(identical(both[0].notebook, a.notebook), isTrue);
    for (final h in [a, b, ...both]) {
      await h.close();
    }
    expect(store.isOpen(root), isFalse);
  });

  test('changes are saved automatically after a short delay', () async {
    final handle = await store.open(root);
    handle.notebook.rename('Analisi II');
    await waitFor(() => handle.session.saver.committed.revision == 1);
    expect(handle.notebook.hasUnsavedChanges, isFalse);
    expect((await onDisk())['outline'], handle.notebook.outline.toJson());
    await handle.close();
  });

  test('closing the last handle saves everything and frees it', () async {
    final slowStore = NotebookStore(saveDelay: const Duration(hours: 1));
    final handle = await slowStore.open(root);
    final notebook = handle.notebook;
    await notebook.page(firstPage(handle));
    notebook.addElements(firstPage(handle), [stroke()]);
    notebook.insertPages([
      PageData(
        id: PinId.page(),
        size: PageSize.slide16x9,
        elements: [
          MarkdownElement(
            id: PinId.element(),
            layout: MarkdownLayout.flow,
            source: r'$$e^{i\pi} + 1 = 0$$',
          ),
        ],
      ),
    ], Position(firstChapter(handle)));
    notebook.addChapter('Derivate');
    final expected = await inMemory(handle);

    await handle.close();
    expect(slowStore.isOpen(root), isFalse);
    expect(await onDisk(), expected);
  });

  test('closing one of two handles keeps the notebook open', () async {
    final a = await store.open(root);
    final b = await store.open(root);
    await a.close();
    await a.close(); // closing twice is harmless
    expect(store.isOpen(root), isTrue);
    b.notebook.rename('ancora aperto');
    await b.close();
    expect(store.isOpen(root), isFalse);
  });

  test('a save writes only the pages that changed', () async {
    final handle = await store.open(root);
    final notebook = handle.notebook;
    notebook.insertPages([
      for (var i = 0; i < 3; i++)
        PageData(id: PinId.page(), size: PageSize.a4Portrait),
    ], Position(firstChapter(handle)));
    await handle.flush();
    final before = pageFileCount();

    final pageId = notebook.outline.pageIds.last;
    await notebook.page(pageId);
    notebook.addElements(pageId, [stroke()]);
    await handle.flush();
    expect(pageFileCount(), before + 1);
    await handle.close();
  });

  test('edits made during a save are saved too', () async {
    final handle = await store.open(root);
    final notebook = handle.notebook;
    final pageId = firstPage(handle);
    await notebook.page(pageId);

    notebook.addElements(pageId, [stroke()]);
    final saving = handle.flush();
    notebook.addElements(pageId, [stroke()]);
    await saving;

    await waitFor(() => !notebook.hasUnsavedChanges);
    expect(await onDisk(), await inMemory(handle));
    await handle.close();
  });

  test('a failed save keeps the changes and succeeds once possible', () async {
    final slowStore = NotebookStore(saveDelay: const Duration(hours: 1));
    final handle = await slowStore.open(root);
    final notebook = handle.notebook;
    final pageId = firstPage(handle);
    await notebook.page(pageId);
    notebook.addElements(pageId, [stroke()]);
    final diskBefore = await onDisk();

    final pagesDir = p.join(root.path, 'pages');
    await Process.run('chmod', ['a-w', pagesDir]);
    await expectLater(handle.flush(), throwsA(isA<FileSystemException>()));
    expect(handle.session.saver.lastError.value, isNotNull);
    expect(notebook.dirtyPages, {pageId});
    expect(await onDisk(), diskBefore);

    // Closing also fails, and must not throw the changes away.
    await expectLater(handle.close(), throwsA(isA<FileSystemException>()));
    expect(slowStore.isOpen(root), isTrue);

    await Process.run('chmod', ['u+w', pagesDir]);
    final again = await slowStore.open(root);
    expect(identical(again.notebook, notebook), isTrue);
    final expected = await inMemory(again);
    await again.close();
    expect(slowStore.isOpen(root), isFalse);
    expect((await onDisk())['pages'], expected['pages']);
  }, skip: Platform.isWindows ? 'chmod is POSIX only' : false);

  test('a crash before commit loses nothing that was committed', () async {
    final handle = await store.open(root);
    handle.notebook.rename('Salvato');
    await handle.flush();
    final committed = await onDisk();

    // The app is killed mid-save: a new page file and a half-written
    // manifest exist, the rename never happened.
    final orphan = PageData(id: PinId.page(), size: PageSize.a4Portrait);
    final orphanFile = await NotebookDirectory(root).writePage(orphan);
    final tempManifest = File(
      p.join(root.path, 'manifest.json.wxyz$tempFileSuffix'),
    )..writeAsStringSync('{"format": 1, "id": ');

    // Next launch.
    expect(await onDisk(), committed);
    expect(File(p.join(root.path, 'pages', orphanFile)).existsSync(), isFalse);
    expect(tempManifest.existsSync(), isFalse);
    await handle.close();
  });

  test('delete, save, undo, save brings the page back on disk', () async {
    final handle = await store.open(root);
    final notebook = handle.notebook;
    final pageId = firstPage(handle);
    await notebook.page(pageId);
    notebook.addElements(pageId, [stroke()]);
    await handle.flush();
    final withPage = await onDisk();

    await notebook.deletePages({pageId});
    await handle.flush();
    expect(((await onDisk())['pages']! as Map).containsKey(pageId), isFalse);

    notebook.undo();
    await handle.close();
    expect(await onDisk(), withPage);
  });

  test(
    'a notebook from a newer Pin opens read-only and is not touched',
    () async {
      final manifestFile = File(p.join(root.path, 'manifest.json'));
      final newer = manifestFile.readAsStringSync().replaceFirst(
        '"format": 1',
        '"format": 2',
      );
      manifestFile.writeAsStringSync(newer);
      final stray = File(p.join(root.path, 'pages', 'stray.json'))
        ..writeAsStringSync('{}');

      final handle = await store.open(root);
      expect(handle.notebook.readOnly, isTrue);
      expect(() => handle.notebook.rename('x'), throwsStateError);
      await handle.close();

      expect(manifestFile.readAsStringSync(), newer);
      expect(stray.existsSync(), isTrue, reason: 'no cleanup on newer formats');
    },
  );

  test('a corrupt manifest fails to open, and opens once repaired', () async {
    final manifestFile = File(p.join(root.path, 'manifest.json'));
    final good = manifestFile.readAsBytesSync();
    manifestFile.writeAsStringSync('{"format": 1, "id":');

    await expectLater(
      store.open(root),
      throwsA(isA<NotebookFormatException>()),
    );
    expect(store.isOpen(root), isFalse);

    manifestFile.writeAsBytesSync(good);
    final handle = await store.open(root);
    expect(handle.notebook.outline.title, 'Analisi');
    await handle.close();
  });
}
