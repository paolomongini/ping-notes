import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

import '../utils/test_mock_channel_handlers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupMockPathProvider();
  FlavorConfig.setup();

  late Directory folder;
  late String relativeFolder;

  setUpAll(() async {
    await FileManager.init(shouldWatchRootDirectory: false);
    await stows.recentFiles.waitUntilRead();
  });

  setUp(() async {
    relativeFolder =
        '/pin_library_test_${DateTime.now().microsecondsSinceEpoch}';
    folder = Directory('${FileManager.documentsDirectory}$relativeFolder')
      ..createSync(recursive: true);
    await NotebookDirectory.create(
      Directory(p.join(folder.path, 'Analisi.pin')),
      title: 'Analisi',
    );
    File(p.join(folder.path, 'nota.sbn2')).writeAsStringSync('x');
    Directory(p.join(folder.path, 'Cartella')).createSync();
  });

  tearDown(() => folder.deleteSync(recursive: true));

  test('notebook paths and names', () {
    expect(PinLibrary.isNotebookPath('/a/Analisi.pin'), isTrue);
    expect(PinLibrary.isNotebookPath('/a/Analisi'), isFalse);
    expect(PinLibrary.displayName('/a/Fisica 1.pin'), 'Fisica 1');
    expect(
      PinLibrary.thumbnailPath('/a/Fisica.pin'),
      '/a/Fisica.pin/thumbnail.png',
    );
  });

  test('Saber lists a .pin folder as a note, not as a folder', () async {
    final children = await FileManager.getChildrenOfDirectory(relativeFolder);
    expect(children!.files, unorderedEquals(['nota', 'Analisi.pin']));
    expect(children.directories, ['Cartella']);
  });

  test('an opened notebook stays in Recent although it is a folder', () async {
    final path = '$relativeFolder/Analisi.pin';
    PinLibrary.markRecentlyOpened(path);
    expect(stows.recentFiles.value.first, path);
    expect(await FileManager.getRecentlyAccessed(), contains(path));

    PinLibrary.markRecentlyOpened('$relativeFolder/nota');
    PinLibrary.markRecentlyOpened(path);
    expect(
      stows.recentFiles.value.where((f) => f == path),
      hasLength(1),
      reason: 'reopening moves it to the top without duplicates',
    );
  });

  test('a deleted notebook disappears from Recent', () async {
    final path = '$relativeFolder/Analisi.pin';
    PinLibrary.markRecentlyOpened(path);
    Directory(p.join(folder.path, 'Analisi.pin')).deleteSync(recursive: true);
    await FileManager.getRecentlyAccessed();
    expect(stows.recentFiles.value, isNot(contains(path)));
  });

  test('"resync everything" skips Pin notebooks', () async {
    final all = await FileManager.getAllFiles();
    expect(all, contains('$relativeFolder/nota'));
    expect(all.where((f) => f.contains('Analisi.pin')), isEmpty);
  });

  test('Saber paths use forward slashes', () {
    expect(
      PinLibrary.libraryPath('/docs/Scuola/x.pin', from: '/docs'),
      '/Scuola/x.pin',
    );
  });

  group('notebook actions', () {
    String nbPath() => '$relativeFolder/Analisi.pin';

    test('delete removes the folder and the Recent entry', () async {
      PinLibrary.markRecentlyOpened(nbPath());
      await PinNotebookFiles.delete(nbPath());
      expect(
        Directory(p.join(folder.path, 'Analisi.pin')).existsSync(),
        isFalse,
      );
      expect(stows.recentFiles.value, isNot(contains(nbPath())));
      final children = await FileManager.getChildrenOfDirectory(relativeFolder);
      expect(children!.files, ['nota']);
    });

    test('rename renames folder and title, and updates Recent', () async {
      PinLibrary.markRecentlyOpened(nbPath());
      final renamed = await PinNotebookFiles.rename(nbPath(), 'Analisi II');
      expect(renamed, '$relativeFolder/Analisi II.pin');
      expect(
        Directory(p.join(folder.path, 'Analisi.pin')).existsSync(),
        isFalse,
      );
      final manifest = await NotebookDirectory(
        Directory(p.join(folder.path, 'Analisi II.pin')),
      ).readManifest();
      expect(manifest.title, 'Analisi II');
      expect(stows.recentFiles.value, contains(renamed));
      expect(stows.recentFiles.value, isNot(contains(nbPath())));
      expect(
        pinNotebookStore.isOpen(
          Directory(p.join(folder.path, 'Analisi II.pin')),
        ),
        isFalse,
      );
    });

    test('rename still works when the manifest is damaged', () async {
      File(p.join(folder.path, 'Analisi.pin', 'manifest.json'))
          .writeAsStringSync('{"format": 1, "id":');
      final renamed = await PinNotebookFiles.rename(nbPath(), 'Rotto');
      expect(renamed, '$relativeFolder/Rotto.pin');
      expect(Directory(p.join(folder.path, 'Rotto.pin')).existsSync(), isTrue);
    });

    test('move keeps the name, or adds (2) when taken', () async {
      Directory(p.join(folder.path, 'Scuola')).createSync();
      await NotebookDirectory.create(
        Directory(p.join(folder.path, 'Scuola', 'Analisi.pin')),
        title: 'Analisi',
      );
      final moved = await PinNotebookFiles.move(
        nbPath(),
        '$relativeFolder/Scuola/',
      );
      expect(moved, '$relativeFolder/Scuola/Analisi (2).pin');
      expect(
        File(p.join(folder.path, 'Scuola', 'Analisi (2).pin', 'manifest.json'))
            .existsSync(),
        isTrue,
      );
      expect(
        await PinNotebookFiles.move(moved, '$relativeFolder/Scuola'),
        moved,
      );
    });

    test('an open notebook cannot be deleted, moved or renamed', () async {
      final handle = await pinNotebookStore.open(
        Directory(p.join(folder.path, 'Analisi.pin')),
      );
      addTearDown(handle.close);
      await expectLater(
        PinNotebookFiles.delete(nbPath()),
        throwsA(isA<NotebookInUseException>()),
      );
      await expectLater(
        PinNotebookFiles.move(nbPath(), '/altrove'),
        throwsA(isA<NotebookInUseException>()),
      );
      await expectLater(
        PinNotebookFiles.rename(nbPath(), 'More'),
        throwsA(isA<NotebookInUseException>()),
      );
      expect(
        Directory(p.join(folder.path, 'Analisi.pin')).existsSync(),
        isTrue,
      );
    });

    test('a notebook still closing is waited for, then deleted', () async {
      final handle = await pinNotebookStore.open(
        Directory(p.join(folder.path, 'Analisi.pin')),
      );
      handle.notebook.rename('modificato');
      final closing = handle.close(); // saving in the background
      await PinNotebookFiles.delete(nbPath());
      await closing;
      expect(
        Directory(p.join(folder.path, 'Analisi.pin')).existsSync(),
        isFalse,
      );
    });

    test('delete leaves no hidden leftovers', () async {
      await PinNotebookFiles.delete(nbPath());
      expect(
        folder.listSync().map((e) => p.basename(e.path)),
        unorderedEquals(['nota.sbn2', 'Cartella']),
      );
    });

    test('renaming to a name that maps to the same folder keeps it', () async {
      final renamed = await PinNotebookFiles.rename(nbPath(), 'Analisi ');
      expect(
        renamed,
        nbPath(),
        reason: 'no "Analisi (2)" collision with itself',
      );
      final manifest = await NotebookDirectory(
        Directory(p.join(folder.path, 'Analisi.pin')),
      ).readManifest();
      expect(manifest.title, 'Analisi ');
      expect(PinNotebookFiles.folderNameFor('Analisi '), 'Analisi');
    });

    test('the Move preview shows the name the notebook will get', () async {
      Directory(p.join(folder.path, 'Scuola')).createSync();
      expect(
        PinNotebookFiles.nameAfterMove(nbPath(), '$relativeFolder/Scuola'),
        'Analisi',
      );
      await NotebookDirectory.create(
        Directory(p.join(folder.path, 'Scuola', 'Analisi.pin')),
        title: 'Analisi',
      );
      expect(
        PinNotebookFiles.nameAfterMove(nbPath(), '$relativeFolder/Scuola/'),
        'Analisi (2)',
      );
      expect(
        PinNotebookFiles.nameAfterMove(nbPath(), relativeFolder),
        'Analisi',
      );
    });
  });
}
