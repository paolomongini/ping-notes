import 'dart:convert';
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
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/app/vanished_notice.dart';
import 'package:ping_notes/pin/storage/file_library.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';

import '../utils/fake_nextcloud.dart';
import '../utils/test_mock_channel_handlers.dart';

/// The library made of `.ping` files, as the app and its screens use it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockFlutterSecureStorage();
  FlavorConfig.setup();
  HttpOverrides.global = null;

  late Directory temp, library;
  late FakeNextcloud server;

  File at(String path) => File('${library.path}$path');

  setUpAll(() async {
    temp = Directory.systemTemp.createTempSync('pin_files_app_test_');
    library = Directory('${temp.path}/notes')..createSync();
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
    // As the library was before.
    for (final name in ['One', 'Two', 'Three', 'Four', 'School/Five']) {
      await NotebookDirectory.create(
        Directory('${library.path}/$name.ping'),
        title: p.basename(name),
      );
    }
    File('${library.path}/Old.sbn2').writeAsStringSync('{}');
    server = await FakeNextcloud.start();
    await pinFiles.start();
    await pinSync.start();
  });
  tearDownAll(() async {
    await pinFiles.stop();
    await server.stop();
    temp.deleteSync(recursive: true);
  });

  testWidgets('files for the user, folders for the app', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/home/browse',
      routes: [
        GoRoute(
          path: '/home/:subpage',
          builder: (context, state) => const Scaffold(
            body: Column(
              children: [
                VanishedNotice(),
                Expanded(child: BrowsePage()),
              ],
            ),
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp.router(routerConfig: router)),
    );
    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    /// In real time: what it starts must not stay in the time of the test.
    Future<T> really<T>(Future<T> Function() action) async {
      final result = (await tester.runAsync(action)) as T;
      await settle();
      return result;
    }

    await settle();
    // Shown at once, before any file is written.
    expect(find.byType(BrowsePage), findsOneWidget);
    for (final name in ['One', 'Two', 'Three', 'Four', 'Old', 'School']) {
      expect(find.text(name), findsWidgets, reason: name);
    }

    await really(pinFiles.look);
    for (final name in ['/One.ping', '/School/Five.ping']) {
      expect(at(name).existsSync(), isTrue, reason: name);
    }

    // Renamed, moved and deleted in the app: the files do the same.
    await really(() => PinNotebookFiles.rename('/One.ping', 'Uno'));
    await really(() => PinNotebookFiles.move('/Uno.ping', '/School'));
    await really(pinFiles.look);
    expect(at('/One.ping').existsSync(), isFalse);
    expect(at('/School/Uno.ping').existsSync(), isTrue);
    expect(find.text('One'), findsNothing);

    await really(() => FileManager.renameDirectory('/School', 'Scuola'));
    await really(pinFiles.look);
    expect(at('/Scuola/Uno.ping').existsSync(), isTrue);
    expect(at('/School').existsSync(), isFalse);
    expect(
      PinNotebookFiles.directoryOf('/Scuola/Five.ping').existsSync(),
      isTrue,
    );

    await really(() => PinNotebookFiles.delete('/Two.ping'));
    expect(at('/Two.ping').existsSync(), isFalse);
    await really(() => PinNotebookFiles.deleteNote('/Old'));
    final trashed = await really(PinNotebookFiles.trashed);
    expect(trashed.map((each) => each.name), {'Two.ping', 'Old.sbn2'});
    for (final each in trashed) {
      await really(() => PinNotebookFiles.restore(each));
    }
    expect(at('/Two.ping').existsSync(), isTrue);
    expect(at('/Old.sbn2').existsSync(), isTrue);

    // One that somebody gave.
    await really(() async {
      final made = await NotebookDirectory.create(
        Directory('${temp.path}/given'),
        title: 'Given',
      );
      await PingFile.write(made, at('/Given.ping'));
      await pinFiles.look();
    });
    expect(find.text('Given'), findsWidgets);

    // The server has them all, and only once.
    stows.url.value = server.url;
    stows.username.value = 'me';
    stows.ncPassword.value = 'secret';
    await really(pinSync.run);
    int heads({bool deleted = false}) => server.files.entries
        .where((file) => file.key.endsWith('head.json'))
        .where(
          (file) =>
              ((jsonDecode(utf8.decode(file.value)) as Map)['deleted'] ==
                  true) ==
              deleted,
        )
        .length;
    expect(heads(), 6);

    // Deleted outside: to the trash, and off the server.
    await really(() async {
      at('/Given.ping').deleteSync();
      await pinFiles.look();
      await Future<void>.delayed(
        FileLibrary.goneTime + const Duration(milliseconds: 100),
      );
      await pinFiles.look();
      await pinSync.run();
      await pinSync.run();
    });
    expect(find.text('Given'), findsNothing);
    expect(heads(deleted: true), 1);
    expect(heads(), 5);

    // All of them at once: it asks.
    await really(() async {
      for (final each in library.listSync(recursive: true)) {
        if (each is File && each.path.endsWith('.ping')) each.deleteSync();
      }
      await pinFiles.look();
      await Future<void>.delayed(
        FileLibrary.goneTime + const Duration(milliseconds: 100),
      );
      await pinFiles.look();
    });
    expect(find.textContaining('5 files are no longer'), findsOneWidget);
    await really(() => pinFiles.settleVanished(delete: false));
    await really(pinFiles.look);
    expect(find.textContaining('no longer'), findsNothing);
    expect(at('/Two.ping').existsSync(), isTrue);
    expect(pinFiles.vanished, isEmpty);
    expect(Directory(PinLibrary.notebooksDirectory).path, isNot(library.path));
    expect(tester.takeException(), isNull);

    stows.url.value = '';
    stows.username.value = '';
    stows.ncPassword.value = '';
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 6));
  });
}
