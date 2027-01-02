import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/home/syncing_button.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/sync/sync_mode.dart';

import '../utils/fake_nextcloud.dart';
import '../utils/test_mock_channel_handlers.dart';

MarkdownElement text(String id, String source) => MarkdownElement(
  id: id,
  layout: MarkdownLayout.free,
  source: source,
  rect: const PinRect(50, 50, 200),
);

/// When the synchronization runs, as the app does it. Apart from
/// `pin_sync_test.dart`: what begins in the time of a test stops those after.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockFlutterSecureStorage();
  FlavorConfig.setup();
  HttpOverrides.global = null;

  late Directory temp;
  late FakeNextcloud server;

  Directory at(String path) => PinNotebookFiles.directoryOf(path);

  setUpAll(() async {
    temp = Directory.systemTemp.createTempSync('pin_sync_when_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => temp.path,
        );
    FileManager.documentsDirectory = '${temp.path}/notes';
    Directory('${temp.path}/notes').createSync();
    await FileManager.init(shouldWatchRootDirectory: false);
    FileManager.documentsDirectory = '${temp.path}/notes';
    await stows.recentFiles.waitUntilRead();
    server = await FakeNextcloud.start();
    await pinSync.start();
  });
  tearDownAll(() async {
    await server.stop();
    temp.deleteSync(recursive: true);
  });

  void logIn() {
    stows.url.value = server.url;
    stows.username.value = 'me';
    stows.ncPassword.value = 'secret';
  }

  void logOut() {
    stows.url.value = '';
    stows.username.value = '';
    stows.ncPassword.value = '';
  }

  tearDown(logOut);

  testWidgets('a pause, and only when a notebook is closed', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SyncingButton())),
    );
    Future<void> turns([int count = 20]) async {
      for (var i = 0; i < count; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 300 && !done(); i++) {
        await turns(5);
      }
      expect(done(), isTrue);
    }

    SyncMode shownMode() => tester
        .widget<SegmentedButton<SyncMode>>(
          find.byType(SegmentedButton<SyncMode>),
        )
        .selected
        .single;

    bool isSent(String text) => server.files.entries.any(
      (file) =>
          file.key.endsWith('.json.gz') &&
          utf8.decode(gzip.decode(file.value)).contains(text),
    );

    await tester.runAsync(
      () => NotebookDirectory.create(at('/When.ping'), title: 'When'),
    );
    logIn();
    await until(() => pinSync.status == SyncStatus.idle);

    // Closed first: then it is sent.
    await tester.longPress(find.byType(SyncingButton));
    await turns();
    expect(shownMode(), SyncMode.live);
    await tester.tap(find.text('When I close'));
    await turns();
    expect(shownMode(), SyncMode.onClose);
    NotebookHandle? handle;
    unawaited(
      pinNotebookStore.open(at('/When.ping')).then((it) => handle = it),
    );
    await until(() => handle != null);
    final page = handle!.notebook.outline.pageIds.first;
    unawaited(handle!.notebook.page(page));
    await until(() => handle!.notebook.loadedPage(page) != null);
    handle!.notebook.addElements(page, [text('el_a', 'on closing')]);
    await until(() => !handle!.notebook.hasUnsavedChanges);
    // Much more than a pass, by the clock of the test.
    await tester.pump(const Duration(seconds: 31));
    await until(() => pinSync.status == SyncStatus.idle);
    await turns(100);
    expect(isSent('on closing'), isFalse);
    expect(pinSync.markOf('/When.ping')!.mark, SyncMark.held);
    expect(find.textContaining('Synced when you close it'), findsOneWidget);
    unawaited(handle!.close());
    await until(() => isSent('on closing'));
    await until(() => pinSync.markOf('/When.ping')!.mark == SyncMark.synced);

    // "Sync now" takes also what is open.
    handle = null;
    unawaited(
      pinNotebookStore.open(at('/When.ping')).then((it) => handle = it),
    );
    await until(() => handle != null);
    unawaited(handle!.notebook.page(page));
    await until(() => handle!.notebook.loadedPage(page) != null);
    handle!.notebook.addElements(page, [text('el_b', 'asked for')]);
    await until(() => !handle!.notebook.hasUnsavedChanges);
    await tester.tap(find.text('Sync now'));
    await until(() => isSent('asked for'));
    await until(() => pinSync.markOf('/When.ping')!.mark == SyncMark.synced);

    // Also if a pass that leaves it out is already going on.
    handle!.notebook.addElements(page, [text('el_d', 'asked during a pass')]);
    await until(() => !handle!.notebook.hasUnsavedChanges);
    unawaited(pinSync.run());
    await turns(1);
    pinSync.now();
    await until(() => isSent('asked during a pass'));
    await until(() => pinSync.markOf('/When.ping')!.mark == SyncMark.synced);

    // A pause holds everything, also what is closed.
    await tester.tap(find.text('While I write'));
    await turns();
    expect(shownMode(), SyncMode.live);
    await tester.tap(find.text('Pause'));
    await turns();
    await tester.tap(find.text('1 hour'));
    await turns();
    expect(find.text('Pause'), findsNothing);
    expect(find.textContaining('Paused until'), findsOneWidget);
    expect(pinSync.status, SyncStatus.paused);
    handle!.notebook.addElements(page, [text('el_c', 'in the pause')]);
    unawaited(handle!.close());
    await tester.pump(const Duration(seconds: 31));
    await turns(100);
    pinSync.now();
    await turns(100);
    expect(isSent('in the pause'), isFalse);
    expect(pinSync.markOf('/When.ping')!.mark, SyncMark.held);
    expect(find.textContaining('Waiting'), findsOneWidget);
    await tester.tap(find.text('Resume'));
    await turns();
    expect(find.text('Pause'), findsOneWidget);
    await until(() => isSent('in the pause'));
    await until(() => pinSync.status == SyncStatus.idle);

    // One that is over, e.g. while the app was closed, ends by itself.
    pinSync.pause(const Duration(milliseconds: 200));
    expect(pinSync.status, SyncStatus.paused);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await until(() => pinSync.status == SyncStatus.idle);
    expect(stows.pinSyncPausedUntil.value, 0);
    expect(tester.takeException(), isNull);

    logOut();
    await turns(40);
    server.files.clear();
    server.folders.clear();
    var isGone = false;
    unawaited(
      PinNotebookFiles.delete('/When.ping').whenComplete(() => isGone = true),
    );
    await until(() => isGone);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 6));
  });
}
