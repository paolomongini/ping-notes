import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/open_file.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_files.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/app/share_notebook.dart';
import 'package:ping_notes/pin/storage/library_folder.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';

import '../utils/test_mock_channel_handlers.dart';

/// `.ping` files anywhere on the computer: opened, and saved where they are.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockFlutterSecureStorage();
  FlavorConfig.setup();

  late Directory temp, library, desk;
  var made = 0;

  setUpAll(() async {
    temp = Directory.systemTemp.createTempSync('pin_open_file_test_');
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
    await pinFiles.start();
    pinFiles.begin();
  });
  setUp(() {
    desk = Directory('${temp.path}/desk${made++}')..createSync();
  });
  tearDownAll(() async {
    await pinFiles.idle;
    await pinFiles.stop();
    temp.deleteSync(recursive: true);
  });

  /// Somebody else writes a notebook with [title] in [file].
  Future<void> write(File file, String title, {File? from}) async {
    final folder = Directory('${temp.path}/made${made++}');
    if (from == null) {
      await NotebookDirectory.create(folder, title: title);
    } else {
      final (:notebook, problems: _) = await PingFile.unpack(from, folder);
      final before = await notebook.readManifest();
      await notebook.commit(before.copyWith(title: title), previous: before);
    }
    await PingFile.write(NotebookDirectory(folder), file);
  }

  Future<String> titleIn(File file) async =>
      (await PingFile.readManifest(file)).title;

  /// Writes [title] in the notebook at [path], as its screen would.
  Future<void> edit(String path, String title, {Directory? folder}) async {
    final handle = await pinNotebookStore.open(
      folder ?? PinNotebookFiles.directoryOf(path),
    );
    handle.notebook.rename(title);
    await handle.close();
  }

  Future<void> until(bool Function() isDone) async {
    for (var i = 0; i < 200 && !isDone(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(isDone(), isTrue);
  }

  Future<void> untilTitle(File file, String title) async {
    for (var i = 0; i < 200 && await titleIn(file) != title; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(await titleIn(file), title);
  }

  test('saved in its file, and nowhere in the library', () async {
    final file = File('${desk.path}/Given.ping');
    await write(file, 'Given');
    final path = await pinFiles.open(file);
    expect(pinFiles.outsideFileOf(path)!.path, file.path);
    await edit(path, 'Changed');
    await untilTitle(file, 'Changed');

    await pinFiles.look();
    expect(library.listSync().whereType<File>(), isEmpty);
    expect(
      await notebooksUnder(Directory(PinLibrary.notebooksDirectory)),
      isEmpty,
      reason: 'the sync and the search look there',
    );

    // What somebody else wrote is there the next time.
    await write(file, 'By others', from: file);
    expect(await pinFiles.open(file), path);
    final shown = await NotebookDirectory(PinNotebookFiles.directoryOf(path))
        .readManifest();
    expect(shown.title, 'By others');

    // Two files with a name, in two folders, are two.
    final other = File('${desk.path}/other/Given.ping')..parent.createSync();
    await write(other, 'Another');
    expect(await pinFiles.open(other), isNot(path));
    expect(await titleIn(file), 'By others');
  });

  test('another notebook took the place of the file', () async {
    final file = File('${desk.path}/Same name.ping');
    await write(file, 'First');
    final path = await pinFiles.open(file);
    file.deleteSync();
    await write(file, 'Second');
    expect(await pinFiles.open(file), path);
    expect(await titleIn(file), 'Second');
    final folder = PinNotebookFiles.directoryOf(path);
    expect((await NotebookDirectory(folder).readManifest()).title, 'Second');
    final kept = folder.parent.listSync().where(
      (each) => p.basename(each.path).startsWith('.before-'),
    );
    expect(kept, hasLength(1));
  });

  test('a file that cannot be written: said, and tried again', () async {
    final file = File('${desk.path}/Locked.ping');
    await write(file, 'Locked');
    final path = await pinFiles.open(file);
    await Process.run('chmod', ['555', desk.path]);
    try {
      await edit(path, 'Not lost');
      await until(() => pinFiles.unwritten.isNotEmpty);
      expect(pinFiles.unwritten, {file.path});
      expect(await titleIn(file), 'Locked');
    } finally {
      await Process.run('chmod', ['755', desk.path]);
    }
    pinFiles.writeAgain();
    await until(() => pinFiles.unwritten.isEmpty);
    expect(await titleIn(file), 'Not lost');
  }, skip: Platform.isWindows);

  test('what fails is not tried again without a pause', () async {
    final file = File('${desk.path}/Outside.ping');
    await write(file, 'Outside');
    final outside = await pinFiles.open(file);
    final own = Directory('${library.path}/Own')..createSync();
    await write(File('${own.path}/Inside.ping'), 'Inside');
    await pinFiles.look();
    final failures = <String>[];
    final listening = Logger.root.onRecord.listen((record) {
      if (record.message.contains('is not written')) {
        failures.add(record.message);
      }
    });
    await Process.run('chmod', ['555', desk.path, own.path]);
    try {
      await edit(outside, 'Outside 2');
      await edit('/Own/Inside.ping', 'Inside 2');
      await until(() => failures.length >= 2);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(failures, hasLength(2));
    } finally {
      await Process.run('chmod', ['755', desk.path, own.path]);
      await listening.cancel();
    }
    pinFiles.writeAgain();
    await untilTitle(file, 'Outside 2');
    await pinFiles.look();
    expect(await titleIn(File('${own.path}/Inside.ping')), 'Inside 2');
    await FileManager.deleteDirectory('/Own');
  }, skip: Platform.isWindows);

  test('the disk of the file is taken away', () async {
    final file = File('${desk.path}/Stick.ping');
    await write(file, 'Stick');
    final path = await pinFiles.open(file);
    desk.renameSync('${desk.path}-away');
    await edit(path, 'Changed');
    await until(() => pinFiles.unwritten.isNotEmpty);
    Directory('${desk.path}-away').renameSync(desk.path);
    pinFiles.writeAgain();
    await until(() => pinFiles.unwritten.isEmpty);
    expect(await titleIn(file), 'Changed');
  });

  test('a file that comes while the library is looked at', () async {
    final folder = Directory('${library.path}/Late');
    for (var i = 0; i < 5; i++) {
      final running = pinFiles.look();
      await Future<void>.delayed(Duration(milliseconds: i));
      await write(File('${folder.path}$i.ping'), 'Late');
      await pinFiles.look();
      expect(PinNotebookFiles.directoryOf('/Late$i.ping').existsSync(), isTrue);
      await running;
      await PinNotebookFiles.delete('/Late$i.ping');
    }
  });

  test('a damaged notebook is not added to the library', () async {
    final file = File('${desk.path}/Holes.ping');
    await write(file, 'Holes');
    final path = await pinFiles.open(file);
    final folder = NotebookDirectory(PinNotebookFiles.directoryOf(path));
    folder.pagesDir.listSync().single.deleteSync();
    await expectLater(
      pinFiles.addToLibrary(path),
      throwsA(isA<NotWholeException>()),
    );
    expect(library.listSync().whereType<File>(), isEmpty);
  });

  test('a folder with a file that cannot be read is not deleted', () async {
    final folder = Directory('${library.path}/School')..createSync();
    await write(File('${folder.path}/Good.ping'), 'Good');
    final bad = File('${folder.path}/Bad.ping')..writeAsStringSync('no');
    await expectLater(
      FileManager.deleteDirectory('/School'),
      throwsA(isA<FileSystemException>()),
    );
    expect(bad.readAsStringSync(), 'no');
    expect(File('${folder.path}/Good.ping').existsSync(), isTrue);

    bad.deleteSync();
    await FileManager.deleteDirectory('/School');
    expect(folder.existsSync(), isFalse);
    expect(PinNotebookFiles.directoryOf('/School').existsSync(), isFalse);
    expect(
      (await PinNotebookFiles.trashed()).map((each) => each.name),
      contains('Good.ping'),
    );
  });

  test('a folder whose files are gone is renamed and deleted', () async {
    final folder = Directory('${library.path}/Gone')..createSync();
    await write(File('${folder.path}/Left.ping'), 'Left');
    await pinFiles.look();
    folder.deleteSync(recursive: true);
    await FileManager.renameDirectory('/Gone', 'Kept');
    expect(
      PinNotebookFiles.directoryOf('/Kept/Left.ping').existsSync(),
      isTrue,
    );
    expect(PinNotebookFiles.directoryOf('/Gone').existsSync(), isFalse);
    await FileManager.deleteDirectory('/Kept');
    expect(PinNotebookFiles.directoryOf('/Kept').existsSync(), isFalse);
  });

  test('after a sudden end, what was saved is written', () async {
    final file = File('${desk.path}/Sudden.ping');
    await write(file, 'Before');
    final path = await pinFiles.open(file);
    final folder = PinNotebookFiles.directoryOf(path);
    await pinFiles.stop();
    await edit(path, 'After', folder: folder);
    expect(await titleIn(file), 'Before');
    await pinFiles.start();
    pinFiles.begin();
    await untilTitle(file, 'After');
  });

  test('a damaged file changes nothing', () async {
    final file = File('${desk.path}/Bad.ping')..writeAsStringSync('no');
    await expectLater(pinFiles.open(file), throwsA(isA<PingFileException>()));
    expect(file.readAsStringSync(), 'no');
  });

  test(
    'added to the library, it is a notebook there; its twin is found',
    () async {
      final file = File('${desk.path}/Mine.ping');
      await write(file, 'Mine');
      final outside = await pinFiles.open(file);
      final inside = await pinFiles.addToLibrary(outside);
      expect(inside, '/Mine.ping');
      expect(File('${library.path}/Mine.ping').existsSync(), isTrue);
      expect(await pinFiles.twinOf(file), (path: inside, isSame: true));
      await edit(inside, 'Mine, longer');
      expect(await pinFiles.twinOf(file), (path: inside, isSame: false));
      expect(await titleIn(file), 'Mine');
      // One of the library itself is that one.
      final own = File('${library.path}/Mine.ping');
      expect(await pinFiles.twinOf(own), isNull);
      expect(await pinFiles.open(own), inside);

      final shared = await ShareNotebook.pack(inside, desk.createTempSync());
      expect(p.basename(shared.path), 'Mine.ping');
      expect(await titleIn(shared), 'Mine, longer');
    },
  );

  test('on a tablet it goes in the library', () async {
    PinFiles.savesInPlace = false;
    addTearDown(() => PinFiles.savesInPlace = true);
    final file = File('${desk.path}/Tablet.ping');
    await write(file, 'Tablet');
    expect(await pinFiles.open(file), '/Tablet.ping');
    expect(await titleIn(File('${library.path}/Tablet.ping')), 'Tablet');
    expect(await titleIn(file), 'Tablet');

    // The same one is not added twice; another version is, as another one.
    expect(await pinFiles.twinOf(file), (path: '/Tablet.ping', isSame: true));
    await write(file, 'Changed', from: file);
    expect(await pinFiles.twinOf(file), (path: '/Tablet.ping', isSame: false));
    expect(await pinFiles.open(file), '/Tablet (2).ping');
    Future<String> idAt(String path) async => (await NotebookDirectory(
      PinNotebookFiles.directoryOf(path),
    ).readManifest()).id;
    expect(await idAt('/Tablet (2).ping'), isNot(await idAt('/Tablet.ping')));

    final bad = File('${desk.path}/Broken.ping')..writeAsStringSync('no');
    await expectLater(pinFiles.open(bad), throwsA(isA<PingFileException>()));
    expect(File('${library.path}/Broken.ping').existsSync(), isFalse);
  });

  testWidgets('a click shows it, with the way to the library', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final file = File('${desk.path}/Clicked.ping');
    await tester.runAsync(() => write(file, 'Clicked'));
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const Scaffold()),
        ...pinRoutes,
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    Future<void> settle() async {
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    await tester.runAsync(() async {
      OpenFile.open(router, file.path).ignore();
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await settle();
    expect(find.byType(PinNotebookScreen), findsOneWidget);
    expect(find.text('Clicked'), findsOneWidget);
    expect(find.byIcon(Icons.library_add_outlined), findsOneWidget);
    expect(find.byTooltip('Share'), findsOneWidget);
    expect(
      stows.recentFiles.value.where((path) => path.contains('.outside')),
      isEmpty,
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await settle();
    await tester.pump(const Duration(seconds: 5));
  });
}
