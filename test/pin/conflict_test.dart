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
import 'package:ping_notes/pin/app/pin_card_title.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/merge/conflict_bar.dart';
import 'package:ping_notes/pin/merge/solve_conflict.dart';
import 'package:ping_notes/pin/merge/versions_screen.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/viewport/pin_page_view.dart';

import '../utils/conflicted_notebook.dart';
import '../utils/test_mock_channel_handlers.dart';

const inDoubt = 'pg_demo2';

String textOf(PageData page) =>
    page.elements.whereType<MarkdownElement>().single.source;
double waveOf(PageData page) =>
    page.elements.whereType<StrokeElement>().single.points[1];

void main() {
  group('choosing', () {
    late Directory temp;
    late Directory root;
    late NotebookStore store;
    late NotebookHandle handle;

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('pin_conflict_test_');
      root = Directory(p.join(temp.path, 'Demo.pin'));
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

    test('the merged notebook', () async {
      final notebook = handle.notebook;
      expect(notebook.outline.conflicts.keys, [inDoubt]);
      expect(notebook.outline.conflicts[inDoubt]!.doubts, {
        'el_t2',
        'el_moved',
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
      final past = await store.openVersion(root, inDoubt, linux);
      expect(past.notebook.outline.allPageIds, {inDoubt});
      expect(textOf(await past.notebook.page(inDoubt)), contains('Friday'));
      await past.close();

      final added = await handle.session.addVersion(inDoubt, linux);
      expect(handle.notebook.outline.pageIds, [
        'pg_demo1',
        inDoubt,
        added,
        'pg_demo3',
      ]);
      expect(textOf(await reread(added)), contains('Friday'));
      expect(handle.notebook.outline.conflicts, hasLength(1));

      await handle.notebook.page(inDoubt);
      await handle.session.useVersion(inDoubt, linux);
      expect(handle.notebook.outline.conflicts, isEmpty);
      final chosen = handle.notebook.loadedPage(inDoubt)!;
      expect(textOf(chosen), contains('Friday (computer)'));
      expect(waveOf(chosen), 640);

      handle.notebook.undo();
      expect(handle.notebook.outline.conflicts.keys, [inDoubt]);
      expect(waveOf(handle.notebook.loadedPage(inDoubt)!), 520);
      handle.notebook.redo();
      expect(waveOf(await reread()), 640);

      // The versions are still there, in the history.
      await handle.session.saver.tidy();
      final point = (await handle.session.directory.history.points()).first;
      final before = await store.openPast(root, point);
      expect(before.notebook.outline.conflicts[inDoubt], conflict);
      await before.close();
      final again = await store.openVersion(root, inDoubt, linux);
      expect(textOf(await again.notebook.page(inDoubt)), contains('Friday'));
      await again.close();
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
        final shown = await store.openVersion(root, inDoubt, version);
        expect(
          textOf(await shown.notebook.page(inDoubt)),
          contains(version.device == 'iPad' ? 'Tuesday' : 'Friday'),
        );
        await shown.close();
      }
    });

    test('kept as it is', () async {
      final now = textOf(await handle.notebook.page(inDoubt));
      await handle.session.keepMerged(inDoubt);
      expect(textOf(await reread()), now);
      expect(handle.notebook.outline.conflicts, isEmpty);
    });
  });

  testWidgets('the screens: mark, next, swipe, use a version', (tester) async {
    setupMockPathProvider();
    FlavorConfig.setup();
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final name = '/pin_conflict_${DateTime.now().microsecondsSinceEpoch}.pin';
    late Directory root;
    await tester.runAsync(() async {
      await FileManager.init(shouldWatchRootDirectory: false);
      await stows.recentFiles.waitUntilRead();
      root = Directory('${FileManager.documentsDirectory}$name');
      await makeConflictedNotebook(root, title: 'Demo');
    });
    addTearDown(() => root.deleteSync(recursive: true));

    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 60 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 50));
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
    expect(find.text('1 page in doubt'), findsOneWidget);
    await tester.tap(find.text('Show it'));
    await settle(() => shows(find.text('Merged')));
    expect(find.textContaining('iPad '), findsWidgets);

    // A finger goes left: the first version; again: the second.
    Future<void> swipe(double dx) async {
      await tester.timedDragFrom(
        const Offset(500, 500),
        Offset(dx, 0),
        const Duration(milliseconds: 200),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }

    String? shown() {
      final bars = find.byType(ConflictBar).evaluate();
      final bar = bars.last.widget as ConflictBar;
      return bar.shown < 0 ? null : bar.conflict!.versions[bar.shown].device;
    }

    await swipe(-300);
    await settle(
      () => shows(find.byType(VersionsScreen)) && shown() == 'Linux',
    );
    await settle(() => shows(find.text('Use this version')));
    await swipe(-300);
    await settle(() => shown() == 'iPad');
    await settle(() => shows(find.byType(PinPageView)));
    await swipe(300);
    await settle(() => shown() == 'Linux');
    expect(tester.takeException(), isNull);

    await settle(() => shows(find.text('Use this version')));
    await tester.tap(find.text('Use this version'));
    await settle(
      () =>
          !shows(find.byType(VersionsScreen)) &&
          shows(find.textContaining('What was in doubt is as in Linux')),
    );
    final session = await tester.runAsync(
      () => pinNotebookStore.sessionIfOpen(root),
    );
    expect(
      textOf(session!.notebook.loadedPage(inDoubt)!),
      contains('Friday (computer)'),
    );
    expect(find.textContaining('in doubt'), findsOneWidget); // the message
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.text('1 page in doubt'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await settle(() => !pinNotebookStore.isOpen(root));
  });
}
