import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_card_title.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/merge/conflict_bar.dart';
import 'package:ping_notes/pin/merge/page_marks.dart';
import 'package:ping_notes/pin/merge/solve_conflict.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/viewport/pin_page_view.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

import '../utils/conflicted_notebook.dart';
import '../utils/test_mock_channel_handlers.dart';

const inDoubt = 'pg_demo2', noteInDoubt = 'pg_demo7';

String textOf(PageData page) =>
    page.elements.whereType<MarkdownElement>().first.source;
double waveOf(PageData page) =>
    page.elements.whereType<StrokeElement>().first.points[1];

void main() {
  group('choosing', () {
    late Directory temp;
    late Directory root;
    late NotebookStore store;
    late NotebookHandle handle;

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('pin_conflict_test_');
      root = Directory(p.join(temp.path, 'Demo.ping'));
      await makeConflictedNotebook(root, title: 'Demo');
      store = NotebookStore();
      handle = await store.open(root);
      await handle.session.saver.idle;
    });
    tearDown(() => temp.deleteSync(recursive: true));

    Future<PageData> reread([String id = inDoubt]) async {
      await handle.close();
      handle = await store.open(root);
      return handle.notebook.page(id);
    }

    /// The text of the version of the page in doubt shown beside it.
    Future<String> versionOf(String device) async {
      final conflict = handle.notebook.outline.conflicts[inDoubt]!;
      final index = conflict.versions.indexWhere((v) => v.device == device);
      final id = handle.session.versions.idOf(inDoubt, index)!;
      return textOf(await handle.notebook.page(id));
    }

    test('the merged notebook', () async {
      final notebook = handle.notebook;
      expect(notebook.outline.conflicts.keys, {inDoubt, noteInDoubt});
      expect(notebook.outline.conflicts[inDoubt]!.doubts, {
        'el_t2',
        'el_moved',
        'el_todo',
      });
      final one = await notebook.page('pg_demo1');
      expect(textOf(one), contains('- milk (iPad)\n- coffee (computer)'));
      expect(one.elements.whereType<StrokeElement>(), hasLength(2));
      final two = await notebook.page(inDoubt);
      expect(textOf(two), contains('Tuesday (iPad)'));
      expect(textOf(two), contains('added only here'));
      expect(textOf(await notebook.page('pg_demo4')), contains('computer'));
      expect(notebook.outline.attachments['pg_demo3']!.single.x, 340);
    });

    test('the other version, its page, and back', () async {
      final conflict = handle.notebook.outline.conflicts[inDoubt]!;
      final linux = conflict.versions.firstWhere((v) => v.device == 'Linux');
      expect(await versionOf('Linux'), contains('Friday'));

      final added = await handle.session.addVersion(inDoubt, linux);
      expect(handle.notebook.outline.pageIds, [
        'pg_demo1',
        inDoubt,
        added,
        'pg_demo3',
      ]);
      expect(handle.notebook.outline.attachments[added], hasLength(3));
      expect(textOf(await reread(added)), contains('Friday'));
      expect(handle.notebook.outline.conflicts, hasLength(2));

      await handle.notebook.page(inDoubt);
      await handle.session.useVersion(inDoubt, linux);
      expect(handle.notebook.outline.conflicts.keys, [noteInDoubt]);
      final chosen = handle.notebook.loadedPage(inDoubt)!;
      expect(textOf(chosen), contains('Friday (computer)'));
      expect(waveOf(chosen), 640);

      handle.notebook.undo();
      expect(handle.notebook.outline.conflicts.keys, contains(inDoubt));
      expect(waveOf(handle.notebook.loadedPage(inDoubt)!), 520);
      handle.notebook.redo();
      expect(waveOf(await reread()), 640);

      // The versions are still there, in the history.
      await handle.session.saver.tidy();
      final point = (await handle.session.directory.history.points()).first;
      final before = await store.openPast(root, point);
      expect(before.notebook.outline.conflicts[inDoubt], conflict);
      await before.close();
    });

    test('a page in doubt deleted, and back with its versions', () async {
      final conflict = handle.notebook.outline.conflicts[inDoubt]!;
      await handle.notebook.deletePages({inDoubt});
      await handle.flush();
      await handle.session.saver.tidy();
      handle.notebook.undo();
      await handle.flush();
      await handle.session.saver.tidy();
      expect(handle.notebook.outline.conflicts[inDoubt], conflict);
      for (final version in conflict.versions) {
        expect(
          await versionOf(version.device),
          contains(version.device == 'iPad' ? 'Tuesday' : 'Friday'),
        );
      }
      // And their post-its.
      final versions = handle.session.versions;
      for (final id in versions.beside(inDoubt).take(2)) {
        expect(versions.notesOn(id), isNotEmpty);
        for (final note in versions.notesOn(id)) {
          await handle.notebook.page(note.pageId);
        }
      }
    });

    test('kept as it is', () async {
      final now = textOf(await handle.notebook.page(inDoubt));
      await handle.session.keepMerged(inDoubt);
      expect(textOf(await reread()), now);
      expect(handle.notebook.outline.conflicts.keys, [noteInDoubt]);
    });

    test('a damaged version: what can be read is shown and added', () async {
      final outline = handle.notebook.outline;
      final was = outline.conflicts[inDoubt]!.versions.first;
      final json = PageVersion(
        file: was.file,
        device: was.device,
        time: was.time,
        attached: {...was.attached, 'pg_demo5': 'missing.json'},
        attachments: {
          ...was.attachments,
          'pg_demo6': [was.attachments[inDoubt]![1]], // on itself
        },
      ).toJson();
      final damaged = PageVersion.tryParse(json)!;
      expect(damaged.toJson(), json);
      handle.notebook.applyOutside(
        outline: outline.copyWith(
          conflicts: {
            inDoubt: PageConflict(versions: [damaged], doubts: {'el_t2'}),
          },
        ),
        pages: const {},
      );
      final versions = handle.session.versions;
      final shown = versions.beside(inDoubt).single;
      expect(versions.notesOn(shown), hasLength(3));
      for (final note in versions.notesOn(shown)) {
        expect(versions.notesOn(note.pageId), isEmpty);
      }
      final id = await handle.session.addVersion(inDoubt, damaged);
      expect(handle.notebook.outline.attachments[id], hasLength(2));
      expect(textOf(await reread(id)), contains('Friday'));
    });

    test('the versions beside the page are only to read', () async {
      final notebook = handle.notebook, versions = handle.session.versions;
      expect(versions.beside('pg_demo1'), isEmpty);
      final shown = versions.beside(inDoubt);
      // The two of the page, then the two of its post-it.
      expect(shown, hasLength(4));
      expect(versions.notesOn(shown.first), hasLength(3));
      final page = await notebook.page(shown.first);
      expect(notebook.canChange(shown.first), isFalse);
      expect(
        () => notebook.removeElements(shown.first, {page.elements.first.id}),
        throwsStateError,
      );
      expect(notebook.hasUnsavedChanges, isFalse);
      await handle.session.keepMerged(inDoubt);
      expect(versions.beside(inDoubt), hasLength(2));
      expect(notebook.isGuest(shown.first), isFalse);
    });

    test('what is marked: doubts, changes of one, and nothing else', () async {
      final notebook = handle.notebook, versions = handle.session.versions;
      final linux = versions.idOf(inDoubt, 0)!;
      for (final id in [inDoubt, linux]) {
        await notebook.page(id);
        versions.of(id);
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));

      Map<String, MarkKind> linesOf(String id, String element) {
        final page = notebook.loadedPage(id)!;
        final text = page.elements.whereType<MarkdownElement>().firstWhere(
          (e) => e.id.startsWith(element),
        );
        return {
          for (final mark in versions.of(id)!.lines[text.id]!)
            text.source.substring(mark.range.start, mark.range.end): mark.kind,
        };
      }

      expect(linesOf(linux, 'el_t2'), {
        '- The exam is on Friday (computer).': MarkKind.doubt,
        '- Study chapters 1 to 6 (computer)': MarkKind.first,
        'This line was added only here.': MarkKind.first,
      });
      expect(versions.of(linux)!.elements, {
        'el_moved~0~$inDoubt': MarkKind.doubt,
        'el_computer2~0~$inDoubt': MarkKind.first,
      });
      // On the page itself, only what is in doubt.
      expect(linesOf(inDoubt, 'el_t2'), {
        '- The exam is on Tuesday (iPad).': MarkKind.doubt,
      });
      expect(versions.of(inDoubt)!.elements, {'el_moved': MarkKind.doubt});

      // Also after writing above it.
      final text =
          notebook.loadedPage(inDoubt)!.elements.first as MarkdownElement;
      notebook.updateElements(inDoubt, [
        text.copyWith(source: 'New line\n${text.source}'),
      ]);
      expect(linesOf(inDoubt, 'el_t2'), {
        '- The exam is on Tuesday (iPad).': MarkKind.doubt,
      });
    });
  });

  testWidgets('the screens: mark, versions beside, zoom, use one', (
    tester,
  ) async {
    setupMockPathProvider();
    FlavorConfig.setup();
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final name = '/pin_conflict_${DateTime.now().microsecondsSinceEpoch}.ping';
    late Directory root;
    await tester.runAsync(() async {
      await FileManager.init(shouldWatchRootDirectory: false);
      await stows.recentFiles.waitUntilRead();
      root = Directory('${FileManager.documentsDirectory}$name');
      await makeConflictedNotebook(root, title: 'Demo');
    });
    addTearDown(() => root.deleteSync(recursive: true));

    Future<void> settle(bool Function() done) async {
      // Each step of reading or saving files takes a turn.
      for (var i = 0; i < 600 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pump(const Duration(milliseconds: 500));
      expect(done(), isTrue);
    }

    bool shows(Finder finder) => finder.evaluate().isNotEmpty;

    // The card in the library.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PinCardTitle(filePath: name)),
      ),
    );
    await settle(() => shows(find.text('Pages in doubt')));

    await tester.pumpWidget(MaterialApp(home: PinNotebookScreen(path: name)));
    await settle(() => shows(find.byType(PinPageView)));
    expect(find.text('2 pages in doubt'), findsOneWidget);
    await tester.tap(find.text('Show it'));
    await settle(() => shows(find.text('Merged')));
    expect(find.textContaining('iPad '), findsWidgets);

    final viewport = tester.state<PinViewportState>(find.byType(PinViewport));
    final camera = viewport.camera;
    final session = (await tester.runAsync(
      () => pinNotebookStore.sessionIfOpen(root),
    ))!;
    final linux = session.versions.idOf(inDoubt, 0)!;
    final ipad = session.versions.idOf(inDoubt, 1)!;
    int shown() => tester.widget<ConflictBar>(find.byType(ConflictBar)).shown;
    Finder page(String id) =>
        find.byWidgetPredicate((w) => w is PinPageView && w.info.pageId == id);

    // From a version to another: the same zoom and height.
    camera.zoomAt(const Offset(500, 300), 0.8);
    await tester.pump();
    final scale = camera.scale, top = camera.origin.dy;
    await tester.tap(find.widgetWithText(ChoiceChip, 'Merged'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is ChoiceChip && (w.label as Text).data!.startsWith('iPad'),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(shown(), 1);
    expect(camera.scale, scale);
    expect(camera.origin.dy, top);

    // Zoomed out they are all there, each with its name.
    camera.zoomAt(const Offset(500, 300), 0.4);
    await settle(
      () =>
          [
            inDoubt,
            linux,
            ipad,
            // A post-it in doubt: on the page's version, and on its own.
            session.versions.notesOn(linux).last.pageId,
            session.versions.idOf(noteInDoubt, 0)!,
          ].every(
            (id) => shows(page(id)) && session.notebook.loadedPage(id) != null,
          ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    for (final name in ['Linux ', 'iPad ']) {
      expect(find.textContaining(name), findsAtLeast(2)); // page, post-it
    }

    // A pen or the mouse does not write on a version.
    final before = session.notebook.loadedPage(inDoubt);
    final slot = viewport.layout.slotOf(linux)!.rect;
    final at =
        tester.getTopLeft(find.byType(PinViewport)) +
        camera.toScreen(slot.center);
    await tester.dragFrom(
      at,
      const Offset(20, 20),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(find.textContaining('only to read and copy'), findsOneWidget);
    expect(session.notebook.loadedPage(inDoubt), same(before));
    expect(session.notebook.hasUnsavedChanges, isFalse);

    // Up and down stays on the page, sideways goes to the versions.
    camera.fitWidth();
    await tester.pump();
    camera.panByScreen(const Offset(5000, 0));
    await tester.pump();
    final left = camera.origin.dx;
    await tester.timedDragFrom(
      const Offset(500, 600),
      const Offset(-30, -150),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();
    expect(camera.origin.dx, left);
    await tester.timedDragFrom(
      const Offset(900, 600),
      const Offset(-700, -30),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();
    expect(shown(), isNot(ConflictBar.merged));
    expect(camera.origin.dx, greaterThan(left + 300));
    expect(tester.takeException(), isNull);

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is ChoiceChip && (w.label as Text).data!.startsWith('Linux'),
      ),
    );
    await tester.pumpAndSettle();
    expect(shown(), 0);
    await tester.tap(find.text('Use this version').hitTestable().first);
    await settle(
      () => shows(find.textContaining('What was in doubt is as in Linux')),
    );
    expect(
      textOf(session.notebook.loadedPage(inDoubt)!),
      contains('Friday (computer)'),
    );
    expect(find.text('1 page in doubt'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.text('2 pages in doubt'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await settle(() => !pinNotebookStore.isOpen(root));
  });
}
