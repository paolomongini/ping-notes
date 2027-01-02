import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/io_client.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/home/syncing_button.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/i18n/strings.g.dart';
import 'package:ping_notes/pages/home/browse.dart';
import 'package:ping_notes/pages/user/login.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/app/sync_badge.dart';
import 'package:ping_notes/pin/app/trash_screen.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_view.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/sync/nextcloud_remote.dart';
import 'package:ping_notes/pin/sync/notebook_sync.dart';

import '../utils/fake_nextcloud.dart';
import '../utils/test_mock_channel_handlers.dart';

MarkdownElement text(String id, String source) => MarkdownElement(
  id: id,
  layout: MarkdownLayout.free,
  source: source,
  rect: const PinRect(50, 50, 200),
);

/// The synchronization as the app runs it, with its real screens.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockFlutterSecureStorage();
  FlavorConfig.setup();
  HttpOverrides.global = null;

  late Directory temp;
  late FakeNextcloud server;

  Directory at(String path) => PinNotebookFiles.directoryOf(path);

  setUpAll(() async {
    temp = Directory.systemTemp.createTempSync('pin_sync_app_test_');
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

  /// Changes the notebook as another device would.
  Future<void> elsewhere(String id, MarkdownElement element) async {
    final other = NotebookSync(
      remote: NextcloudRemote(
        server: Uri.parse(server.url),
        user: 'me',
        password: 'secret',
        client: IOClient(HttpClient()),
      ),
      server: 'other',
      device: 'iPad',
    );
    final store = NotebookStore();
    final library = temp.createTempSync('other_');
    final made = (await other.fetch(id, library))!;
    final handle = await store.open(made.root);
    final page = handle.notebook.outline.pageIds.first;
    await handle.notebook.page(page);
    handle.notebook.addElements(page, [element]);
    await other.exchange(handle.session);
    await handle.close();
  }

  testWidgets('the login asks for no second password and says who can read', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: NcLoginPage()));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('is not encrypted'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    logIn();
    expect(NcLoginPage.getCurrentStep(), LoginStep.done);
    logOut();
    expect(NcLoginPage.getCurrentStep(), LoginStep.nc);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('sent, deleted, and what the button says', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SyncingButton())),
    );
    await tester.runAsync(() async {
      await NotebookDirectory.create(at('/Notes.ping'), title: 'Notes');
      logIn();
      await pinSync.run();
    });
    await tester.pump();
    expect(find.byTooltip('Connected'), findsOneWidget);
    expect(
      server.files.keys.where((path) => path.endsWith('head.json')),
      hasLength(1),
    );
    expect(server.files.keys, contains('Ping Notes/Readable/Notes/Notes.md'));

    server.refuses = 507;
    await tester.runAsync(pinSync.run);
    await tester.pump();
    await tester.tap(find.byType(SyncingButton));
    await tester.pump();
    expect(find.text('There is no space on the server.'), findsOneWidget);
    server.refuses = null;

    await tester.runAsync(() async {
      await PinNotebookFiles.delete('/Notes.ping');
      await pinSync.run();
      await pinSync.run();
    });
    final head = server.files.entries.firstWhere(
      (file) => file.key.endsWith('head.json'),
    );
    expect((jsonDecode(utf8.decode(head.value)) as Map)['deleted'], isTrue);
    expect(at('/Notes.ping').existsSync(), isFalse);
    expect(pinSync.status, SyncStatus.idle);
    logOut();
    server.files.clear();
    server.folders.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 6));
  });

  testWidgets('another folder for the notes: no notebook is doubled', (
    tester,
  ) async {
    final before = FileManager.documentsDirectory;
    await tester.runAsync(() async {
      for (var i = 0; i < 5; i++) {
        await NotebookDirectory.create(at('/S/N$i.ping'), title: 'N$i');
      }
      logIn();
      await pinSync.run();
      await FileManager.renameDirectory('/S', 'T');
      expect(at('/T').listSync(), hasLength(5));
      unawaited(pinSync.run());
      stows.customDataDir.value = '${temp.path}/moved';
      final moved = FileManager.migrateDataDir();
      unawaited(pinSync.run());
      await moved;
      await pinSync.run();
      await pinSync.run();
      expect(FileManager.documentsDirectory, isNot(before));
      expect(at('/T').listSync(), hasLength(5));
      expect(at('/S').existsSync(), isFalse);
    });
    expect(pinSync.status, SyncStatus.idle);
    logOut();
    server.files.clear();
    server.folders.clear();
    await tester.pump(const Duration(minutes: 6));
  });

  testWidgets('what comes waits for the finger, then it is on the page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late String id;
    await tester.runAsync(() async {
      final made = await NotebookDirectory.create(
        at('/Open.ping'),
        title: 'Open',
      );
      id = (await made.readManifest()).id;
      logIn();
      await pinSync.run();
    });
    await tester.pumpWidget(
      const MaterialApp(home: PinNotebookScreen(path: '/Open.ping')),
    );
    Future<void> turns([int count = 20]) async {
      for (var i = 0; i < count; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    await turns();
    expect(pinNotebookStore.isOpen(at('/Open.ping')), isTrue);
    await tester.runAsync(() => elsewhere(id, text('el_x', 'from the iPad')));

    final finger = await tester.startGesture(const Offset(500, 400));
    // Not awaited: the notebook lives in the time of the test.
    var over = false;
    unawaited(pinSync.run().whenComplete(() => over = true));
    for (var i = 0; i < 30 && !over; i++) {
      await turns(10);
    }
    expect(over, isTrue);
    expect(find.byType(MarkdownView), findsNothing);
    // It looks again by itself.
    await finger.up();
    for (
      var i = 0;
      i < 60 && find.byType(MarkdownView).evaluate().isEmpty;
      i++
    ) {
      await turns(10);
    }
    expect(find.byType(MarkdownView), findsOneWidget);
    expect(tester.takeException(), isNull);

    // The badge: a tick, arrows from the first change until it is sent.
    Future<void> shows(String message) async {
      for (
        var i = 0;
        i < 400 && find.byTooltip(message).evaluate().isEmpty;
        i++
      ) {
        await turns(10);
      }
      expect(find.byTooltip(message), findsOneWidget);
    }

    await shows('Connected');
    final session = (await pinNotebookStore.sessionIfOpen(at('/Open.ping')))!;
    session.notebook.addElements(session.notebook.outline.pageIds.first, [
      text('el_y', 'from here'),
    ]);
    await tester.pump();
    expect(find.byTooltip('Syncing'), findsOneWidget);
    await shows('Connected');
    server.refuses = 507;
    session.notebook.addElements(session.notebook.outline.pageIds.first, [
      text('el_z', 'not sent'),
    ]);
    await shows('There is no space on the server.');
    server.refuses = null;
    // It tries again by itself, after 10 s and then 20.
    await shows('Connected');
    logOut();
    await tester.pump();
    expect(find.byTooltip('Connected'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await turns(5);
    await tester.pump(const Duration(minutes: 6));
  });

  // Last: what began in the time of this test would stop the tests after it.
  testWidgets('on the cards, in the list, in the trash and back', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> turns([int count = 20]) async {
      for (var i = 0; i < count; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    // Not awaited outside of the time of the test, where it may have begun.
    Future<void> during(Future<void> Function() action) async {
      var over = false;
      unawaited(action().whenComplete(() => over = true));
      for (var i = 0; i < 100 && !over; i++) {
        await turns(5);
      }
      expect(over, isTrue);
    }

    server.files.clear();
    server.folders.clear();
    FileManager.documentsDirectory = '${temp.path}/cards';
    Directory('${temp.path}/cards').createSync();
    File(at('/Old.sbn2').path).writeAsStringSync('{}');
    await tester.runAsync(() async {
      await NotebookDirectory.create(at('/Card.ping'), title: 'Card');
    });
    final router = GoRouter(
      initialLocation: '/home/browse',
      routes: [
        GoRoute(
          path: '/home/browse',
          builder: (context, state) => const BrowsePage(),
        ),
      ],
    );
    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp.router(routerConfig: router)),
    );
    await turns();
    Finder onCard(IconData icon) => find.descendant(
      of: find.byType(SyncCardMark),
      matching: find.byIcon(icon),
    );
    expect(find.byType(SyncCardMark), findsNWidgets(2));
    expect(onCard(Icons.sync), findsNothing);

    logIn();
    await tester.pump();
    expect(onCard(Icons.sync), findsOneWidget);
    await during(pinSync.run);
    await tester.pump();
    // Only on the notebook: old notes are not synchronized.
    expect(onCard(Icons.check_circle), findsOneWidget);

    await tester.longPress(find.byType(SyncingButton));
    await turns();
    expect(find.text('Sent'), findsNothing);
    expect(find.textContaining('Sent'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await turns();

    // Deleted without a connection: it says so until the server knows.
    server.refuses = 500;
    await during(() async {
      await PinNotebookFiles.delete('/Card.ping');
      await PinNotebookFiles.deleteNote('/Old');
      await pinSync.run();
    });
    await turns();
    expect(find.byType(SyncCardMark), findsNothing);
    await tester.tap(find.byType(SyncingButton), buttons: kSecondaryButton);
    await turns();
    expect(find.textContaining('Deleting on the server'), findsOneWidget);
    server.refuses = null;
    await during(pinSync.run);
    await turns();
    expect(find.textContaining('Deleting on the server'), findsNothing);
    expect(find.textContaining('Deleted'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await turns();

    await tester.tap(find.text('Trash'));
    await turns(40);
    expect(find.byType(TrashScreen), findsOneWidget);
    expect(find.text('Card'), findsOneWidget);
    expect(find.text('Old'), findsOneWidget);
    expect(find.textContaining('30 days left'), findsNWidgets(2));
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Restore').first);
      await turns();
    }
    expect(find.text('The trash is empty.'), findsOneWidget);
    expect(at('/Card.ping').existsSync(), isTrue);
    expect(File(at('/Old.sbn2').path).existsSync(), isTrue);
    await during(pinSync.run);
    final head = server.files.entries.firstWhere(
      (file) => file.key.endsWith('head.json'),
    );
    expect(
      (jsonDecode(utf8.decode(head.value)) as Map)['deleted'],
      isNot(true),
    );

    await tester.pageBack();
    await turns(40);
    for (
      var i = 0;
      i < 100 && onCard(Icons.check_circle).evaluate().isEmpty;
      i++
    ) {
      await turns(10);
    }
    expect(onCard(Icons.check_circle), findsOneWidget);
    expect(tester.takeException(), isNull);
    logOut();
    // One that is still going on would never end in the next test.
    await during(pinSync.run);
    server.files.clear();
    server.folders.clear();
    await during(() async {
      await PinNotebookFiles.delete('/Card.ping');
      await PinNotebookFiles.deleteNote('/Old');
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 6));
  });
}
