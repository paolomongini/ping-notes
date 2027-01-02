import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/history/history_screen.dart';
import 'package:ping_notes/pin/history/notebook_history.dart';
import 'package:ping_notes/pin/history/restore.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/viewport/pin_page_view.dart';

import '../utils/test_mock_channel_handlers.dart';

MarkdownElement text(String source) => MarkdownElement(
  id: PinId.element(),
  layout: MarkdownLayout.flow,
  source: source,
);

PageData pageWith(String source) => PageData(
  id: PinId.page(),
  size: PageSize.a4Portrait,
  elements: [text(source)],
);

void main() {
  group('on disk', () {
    late Directory temp;
    late Directory root;
    late NotebookDirectory directory;
    late DateTime now;
    late NotebookStore store;
    late NotebookHandle handle;

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('pin_history_test_');
      root = Directory(p.join(temp.path, 'Analisi.ping'));
      directory = await NotebookDirectory.create(root, title: 'Analisi');
      now = DateTime.now().toUtc().add(const Duration(days: 2));
      store = NotebookStore(
        saveDelay: const Duration(hours: 1),
        now: () => now,
      );
      handle = await store.open(root);
    });

    tearDown(() async {
      for (final dir in [root, directory.history.directory]) {
        if (dir.existsSync()) await Process.run('chmod', ['u+rwx', dir.path]);
      }
      temp.deleteSync(recursive: true);
    });

    String first() => handle.notebook.outline.pageIds.first;

    /// Writes [source] as the only text of [pageId], saved [after] the last.
    Future<void> write(
      String source, {
      String? pageId,
      Duration after = const Duration(minutes: 5),
    }) async {
      now = now.add(after);
      final id = pageId ?? first();
      await handle.notebook.page(id);
      handle.notebook.updatePage(
        id,
        (page) => page.copyWith(elements: [text(source)]),
      );
      await handle.flush();
    }

    String textOf(PageData page) => [
      for (final element in page.elements)
        if (element is MarkdownElement) element.source,
    ].join();

    Future<String> read([String? pageId]) async =>
        textOf(await handle.notebook.page(pageId ?? first()));

    Future<String> readPast(HistoryPoint point, [String? pageId]) async {
      final past = await store.openPast(root, point);
      try {
        final id = pageId ?? past.notebook.outline.pageIds.first;
        return textOf(await past.notebook.page(id));
      } finally {
        await past.close();
      }
    }

    Future<List<HistoryPoint>> points() => directory.history.points();

    List<String> filesIn(Directory dir) => !dir.existsSync()
        ? []
        : [
            for (final f in dir.listSync().whereType<File>())
              p.basename(f.path),
          ];

    Future<void> reopen() async {
      await handle.close();
      handle = await store.open(root);
      await handle.session.saver.idle;
    }

    test('keeps the last state of every slot, and it can be read', () async {
      await write('one');
      await write('two', after: const Duration(seconds: 1));
      now = DateTime.fromMillisecondsSinceEpoch(
        (now.millisecondsSinceEpoch ~/ 300000 + 1) * 300000,
        isUtc: true,
      );
      await write('three', after: Duration.zero);
      await write('four', after: const Duration(seconds: 20));
      await write('five', after: const Duration(seconds: 20));
      await write('six');

      final texts = [for (final point in await points()) await readPast(point)];
      // The empty notebook comes first; 'one' only if the slot changed there.
      expect(texts.first, 'five');
      expect(texts, containsAllInOrder(['five', 'two']));
      expect(texts, isNot(contains('three')));
      expect(texts, isNot(contains('four')));
      expect(texts.last, '');
      expect(await read(), 'six');
    });

    test('the cleanup keeps what the past needs, compressed', () async {
      await write('one');
      await write('two');
      await write('three');
      await reopen();

      // Only the page of today is a plain file.
      expect(filesIn(directory.pagesDir), [
        handle.session.saver.committed.pages[first()]!.file,
      ]);
      expect(filesIn(directory.history.pagesDir), hasLength(3));
      expect(
        [for (final point in await points()) await readPast(point)],
        ['two', 'one', ''],
      );
    });

    test('a damaged point: no file is deleted', () async {
      await write('one');
      await write('two');
      final damaged = File(
        p.join(directory.history.directory.path, (await points()).first.name),
      );
      final bytes = damaged.readAsBytesSync();
      damaged.writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2));
      final orphan = await directory.writePage(pageWith('orphan'));
      // A new store: nothing remembered from before.
      await handle.close();
      store = NotebookStore(now: () => now);
      handle = await store.open(root);
      await handle.session.saver.idle;
      expect(filesIn(directory.pagesDir), contains(orphan));
      expect(await read(), 'two');
    });

    test('a compressed page cut short is written again', () async {
      await write('one');
      final file = handle.session.saver.committed.pages[first()]!.file;
      directory.history.pagesDir.createSync(recursive: true);
      File(p.join(directory.history.pagesDir.path, '$file.gz'))
          .writeAsBytesSync([1, 2, 3]);
      await write('two');
      await write('three');
      expect(filesIn(directory.pagesDir), isNot(contains(file)));
      expect(await readPast((await points())[1]), 'one');
    });

    test('a history that cannot be written does not stop a save', () async {
      await write('one');
      await Process.run('chmod', ['a-w', directory.history.directory.path]);
      await write('two');
      expect(textOf(await _onDisk(root)), 'two');
      // But nothing is restored without keeping the present first.
      final point = (await points()).first;
      await write('three', after: const Duration(seconds: 1));
      await expectLater(
        handle.session.restoreNotebook(point),
        throwsA(isA<FileSystemException>()),
      );
      expect(await read(), 'three');
    }, skip: Platform.isWindows);

    test('a notebook of format 2 gets a history from its first save', () async {
      await write('one');
      await handle.close();
      final json = directory.manifestFile
          .readAsStringSync()
          .replaceFirst('"format": 3', '"format": 2')
          .replaceFirst(RegExp(r'\n *"savedAt": "[^"]*",'), '');
      expect(json, isNot(contains('savedAt')));
      directory.manifestFile.writeAsStringSync(json);
      directory.history.directory.deleteSync(recursive: true);

      handle = await store.open(root);
      expect(await read(), 'one');
      await write('two');
      expect(handle.session.saver.committed.format, 3);
      expect(await readPast((await points()).single), 'one');
    });

    test('restores the notebook, and undo takes it back', () async {
      await write('one');
      final page = first();
      final sheet = pageWith('sheet');
      handle.notebook.addSheet(page, SheetSide.right, sheet);
      await write('two');
      final before = (await points()).first; // 'one', without the sheet
      expect(await readPast(before), 'one');
      final added = pageWith('added');
      handle.notebook
        ..insertPages([
          added,
        ], Position(handle.notebook.outline.chapters.first.id))
        ..rename('New name');
      await write('three');

      await handle.session.restoreNotebook(before);
      expect(handle.notebook.outline.allPageIds, {page});
      expect(handle.notebook.outline.title, 'New name');
      expect(await read(), 'one');
      await reopen();
      expect(await read(), 'one');

      // The present was kept, although in the same slot.
      final present = (await points()).first;
      expect(await readPast(present), 'three');
      await handle.session.restoreNotebook(present);
      expect(await read(), 'three');
      expect(await read(added.id), 'added');
      expect(await read(sheet.id), 'sheet');

      handle.notebook.undo();
      expect(await read(), 'one');
      handle.notebook.redo();
      expect(await read(added.id), 'added');
      await reopen();
      expect(await read(sheet.id), 'sheet');
    });

    test('restores one page with what is fastened to it', () async {
      final page = first();
      final note = pageWith('note');
      handle.notebook.addPostIt(page, note, x: 10, y: 20);
      final other = pageWith('other');
      handle.notebook.insertPages([
        other,
      ], Position(handle.notebook.outline.chapters.first.id));
      await write('one');
      await write('changed', after: Duration.zero, pageId: other.id);
      await write('two');
      final point = (await points()).first;
      await write('note 2', pageId: note.id);
      final late = pageWith('late');
      handle.notebook.addPostIt(page, late, x: 0, y: 0);
      await write('other 2', pageId: other.id);

      await handle.session.restorePage(point, page);
      expect(await read(), 'one');
      expect(await read(note.id), 'note');
      expect(handle.notebook.outline.containsPage(late.id), isFalse);
      expect(await read(other.id), 'other 2');
      handle.notebook.undo();
      expect(await read(), 'two');
      expect(await read(note.id), 'note 2');
      expect(await read(late.id), 'late');

      // A post-it moved to another page stays there: a copy comes back.
      handle.notebook.updateAttachment(note.id, (a) => a, to: other.id);
      await handle.session.restorePage(point, page);
      final outline = handle.notebook.outline;
      expect(outline.attachmentOf(note.id)!.mother, other.id);
      final copy = outline.attachments[page]!.single;
      expect((copy.x, copy.y), (10, 20));
      expect(copy.pageId, isNot(note.id));
      expect(await read(copy.pageId), 'note');
      expect(await read(note.id), 'note 2');
      await reopen();
      expect(await read(copy.pageId), 'note');
    });

    test('a deleted page returns where it was, with its bookmarks', () async {
      final page = first();
      final second = pageWith('second'), third = pageWith('third');
      handle.notebook
        ..insertPages([
          second,
          third,
        ], Position(handle.notebook.outline.chapters.first.id))
        ..addBookmark(
          Bookmark(id: PinId.bookmark(), pageId: second.id, title: 'Here'),
        );
      await write('one');
      await write('two');
      final point = (await points()).first;
      await handle.notebook.deletePages({second.id});
      await write('three');
      expect(handle.notebook.outline.bookmarks, isEmpty);

      await handle.session.restorePage(point, second.id);
      expect(handle.notebook.outline.pageIds, [page, second.id, third.id]);
      expect(handle.notebook.outline.bookmarks.single.title, 'Here');
      expect(await read(second.id), 'second');
      expect(await read(), 'three');
    });

    test('adds a past page as a new one, after it', () async {
      final page = first();
      final note = pageWith('note');
      handle.notebook.addPostIt(page, note, x: 1, y: 2);
      await write('one');
      await write('two');
      final point = (await points()).first;
      final id = await handle.session.addPageFrom(point, page);
      expect(handle.notebook.outline.pageIds, [page, id]);
      expect(await read(), 'two');
      expect(await read(id), 'one');
      final copy = handle.notebook.outline.attachments[id]!.single.pageId;
      expect(copy, isNot(note.id));
      expect(await read(copy), 'note');
      handle.notebook.undo();
      expect(handle.notebook.outline.pageIds, [page]);
    });

    test('a page of today that cannot be read can be restored', () async {
      await write('one');
      await write('two');
      await handle.close();
      final page = (await directory.readManifest()).pages.values.single.file;
      directory.pageFile(page).writeAsStringSync('{"broken');
      store = NotebookStore(now: () => now);
      handle = await store.open(root);
      await expectLater(read(), throwsA(isA<PageUnreadableException>()));
      await handle.session.restorePage((await points()).first, first());
      expect(await read(), 'one');
    });

    test('undo of a restore that removed an unreadable page', () async {
      await write('one');
      await write('two');
      final point = (await points()).first;
      final broken = pageWith('broken');
      handle.notebook.insertPages([
        broken,
      ], Position(handle.notebook.outline.chapters.first.id));
      await write('three');
      await handle.close();
      directory.pageFile(broken.fileName).writeAsStringSync('{"broken');
      store = NotebookStore(now: () => now);
      handle = await store.open(root);
      await handle.session.restoreNotebook(point);
      expect(handle.notebook.outline.containsPage(broken.id), isFalse);
      handle.notebook.undo();
      await write('four');
      await reopen();
      expect(await read(), 'four');
    });

    test('nothing is cleaned up while someone looks at the past', () async {
      await write('one');
      await write('two');
      final past = await store.openPast(root, (await points()).first);
      expect(past.notebook.readOnly, isTrue);
      await write('three');
      await write('four');
      expect(filesIn(directory.pagesDir), hasLength(greaterThan(1)));
      expect(textOf(await past.notebook.page(first())), 'one');
      await past.close();
      await past.close();
      await write('five');
      expect(filesIn(directory.pagesDir), hasLength(1));
      await handle.close();
      expect(store.isOpen(root), isFalse);
    });
  });

  group('thinning', () {
    HistoryPoint at(DateTime local) => HistoryPoint.of(
      Manifest(id: 'nb', title: 't', revision: local.hashCode.abs()),
      local,
    );

    test('all for a day, one a day for a month, then one a month', () {
      final end = DateTime(2027, 6, 15, 12);
      final all = [
        for (var hours = 0; hours < 24 * 120; hours += 3)
          at(end.subtract(Duration(hours: hours))),
      ];
      final gone = NotebookHistory.superfluous(all, end).toSet();
      final kept = [
        for (final point in all)
          if (!gone.contains(point)) point,
      ];
      Duration age(HistoryPoint point) => end.toUtc().difference(point.time);
      expect(kept.where((k) => age(k) < NotebookHistory.keepAll), hasLength(8));
      final daily = kept.where(
        (k) =>
            age(k) >= NotebookHistory.keepAll &&
            age(k) < NotebookHistory.keepDaily,
      );
      expect(daily, hasLength(inInclusiveRange(29, 31)));
      final monthly = kept.where((k) => age(k) >= NotebookHistory.keepDaily);
      expect(monthly, hasLength(inInclusiveRange(3, 5)));
      // Doing it again changes nothing.
      expect(NotebookHistory.superfluous(kept, end), isEmpty);
      // One saved with the clock a year ahead does not make the others old.
      final ahead = at(DateTime(2028, 6, 15));
      expect(NotebookHistory.superfluous([...kept, ahead], end), isEmpty);
    });

    test('names say the time and come back from disk', () {
      final point = at(DateTime.utc(2027, 1, 2, 3, 4, 5));
      final read = HistoryPoint.tryParse(point.name)!;
      expect(read, point);
      expect(read.time, DateTime.utc(2027, 1, 2, 3, 4, 5));
      expect(HistoryPoint.tryParse('something.json.gz'), isNull);
    });
  });

  testWidgets('the screens: a past moment, copying, restoring', (tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    FlavorConfig.setup();
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final name = '/pin_history_${DateTime.now().microsecondsSinceEpoch}.ping';
    late Directory root;
    late String pageId;
    await tester.runAsync(() async {
      await FileManager.init(shouldWatchRootDirectory: false);
      await stows.recentFiles.waitUntilRead();
      root = Directory('${FileManager.documentsDirectory}$name');
      final directory = await NotebookDirectory.create(root, title: 'Storia');
      directory.manifestFile.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 2)),
      );
      // Yesterday and today, as another store would have saved them.
      var now = DateTime.now().subtract(const Duration(days: 1));
      final store = NotebookStore(now: () => now);
      final handle = await store.open(root);
      pageId = handle.notebook.outline.pageIds.first;
      await handle.notebook.page(pageId);
      for (final source in ['the old text', 'the new text']) {
        handle.notebook.updatePage(
          pageId,
          (page) => page.copyWith(elements: [text(source)]),
        );
        await handle.flush();
        now = DateTime.now();
      }
      await handle.close();
    });
    addTearDown(() => root.deleteSync(recursive: true));

    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 60 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 500));
      expect(done(), isTrue);
    }

    await tester.pumpWidget(MaterialApp(home: PinNotebookScreen(path: name)));
    await settle(() => find.byType(PinPageView).evaluate().isNotEmpty);

    await tester.tap(find.byTooltip('History'));
    await settle(() => find.byType(ListTile).evaluate().isNotEmpty);
    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.text('1 page changed'), findsOneWidget);

    await tester.tap(find.text('1 page changed'));
    await settle(() => find.text('Restore notebook').evaluate().isNotEmpty);
    expect(find.textContaining('As it was: '), findsOneWidget);
    await settle(() {
      copied = null;
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byIcon(Icons.copy_all),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed!();
      return copied != null;
    });
    expect(copied, 'the old text');
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Restore this page'));
    await settle(
      () =>
          find.byType(HistoryScreen).evaluate().isEmpty &&
          find.textContaining('restored. Ctrl+Z').evaluate().isNotEmpty,
    );
    final session = await tester.runAsync(
      () => pinNotebookStore.sessionIfOpen(root),
    );
    String shown() =>
        (session!.notebook.loadedPage(pageId)!.elements.single
                as MarkdownElement)
            .source;
    expect(shown(), 'the old text');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(shown(), 'the new text');
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    // Saves what undo changed, then lets go of the notebook.
    await settle(() => !pinNotebookStore.isOpen(root));
  });
}

/// The first page as a fresh launch would find it.
Future<PageData> _onDisk(Directory root) async {
  final handle = await NotebookStore().open(root);
  try {
    return await handle.notebook.page(handle.notebook.outline.pageIds.first);
  } finally {
    await handle.close();
  }
}
