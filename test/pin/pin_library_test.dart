import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/storage/library_folder.dart';
import 'package:ping_notes/pin/storage/library_trash.dart';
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
      Directory(p.join(folder.path, 'Analisi.ping')),
      title: 'Analisi',
    );
    File(p.join(folder.path, 'nota.sbn2')).writeAsStringSync('x');
    Directory(p.join(folder.path, 'Cartella')).createSync();
  });

  tearDown(() => folder.deleteSync(recursive: true));

  test('notebook paths and names', () {
    expect(PinLibrary.isNotebookPath('/a/Analisi.ping'), isTrue);
    expect(PinLibrary.isNotebookPath('/a/Analisi'), isFalse);
    expect(PinLibrary.displayName('/a/Fisica 1.ping'), 'Fisica 1');
    expect(
      PinLibrary.thumbnailPath('/a/Fisica.ping'),
      '/a/Fisica.ping/thumbnail.png',
    );
  });

  test('Saber lists a notebook folder as a note, not as a folder', () async {
    final children = await FileManager.getChildrenOfDirectory(relativeFolder);
    expect(children!.files, unorderedEquals(['nota', 'Analisi.ping']));
    expect(children.directories, ['Cartella']);
  });

  group('a notebook with the old extension', () {
    late String old;
    setUp(() async {
      old = '$relativeFolder/Vecchio.pin';
      await NotebookDirectory.create(
        PinNotebookFiles.directoryOf(old),
        title: 'Vecchio',
      );
    });

    test('is a notebook in the library', () async {
      expect(PinLibrary.isNotebookPath(old), isTrue);
      expect(PinLibrary.displayName(old), 'Vecchio');
      final children = await FileManager.getChildrenOfDirectory(relativeFolder);
      expect(children!.files, contains('Vecchio.pin'));
      expect(children.directories, ['Cartella']);
      expect(
        (await notebooksUnder(folder)).map((each) => p.basename(each.path)),
        ['Analisi.ping', 'Vecchio.pin'],
      );
    });

    test('keeps its name to itself', () async {
      expect(
        p.basename(uniqueNotebookFolder(folder, 'Vecchio').path),
        'Vecchio (2).ping',
      );
      // Not in the way of its own new title.
      expect(await PinNotebookFiles.rename(old, 'Vecchio '), old);
    });

    test('gets the new extension when renamed or restored', () async {
      final renamed = await PinNotebookFiles.rename(old, 'Nuovo');
      expect(renamed, '$relativeFolder/Nuovo.ping');

      final trash = LibraryTrash(folder);
      final again = PinNotebookFiles.directoryOf(old);
      await NotebookDirectory.create(again, title: 'Vecchio');
      await trash.put(again);
      final trashed = (await trash.list()).single;
      expect(LibraryTrash.isNotebook(trashed), isTrue);
      final back = await trash.restore(trashed);
      expect(p.basename(back.path), 'Vecchio.ping');
    });
  });

  test('an opened notebook stays in Recent although it is a folder', () async {
    final path = '$relativeFolder/Analisi.ping';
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
    final path = '$relativeFolder/Analisi.ping';
    PinLibrary.markRecentlyOpened(path);
    Directory(p.join(folder.path, 'Analisi.ping')).deleteSync(recursive: true);
    await FileManager.getRecentlyAccessed();
    expect(stows.recentFiles.value, isNot(contains(path)));
  });

  test('"resync everything" skips Pin notebooks', () async {
    final all = await FileManager.getAllFiles();
    expect(all, contains('$relativeFolder/nota'));
    expect(all.where((f) => f.contains('Analisi.ping')), isEmpty);
  });

  test('Saber paths use forward slashes', () {
    expect(
      PinLibrary.libraryPath('/docs/Scuola/x.ping', from: '/docs'),
      '/Scuola/x.ping',
    );
  });

  group('notebook actions', () {
    String nbPath() => '$relativeFolder/Analisi.ping';

    test('delete removes the folder and the Recent entry', () async {
      PinLibrary.markRecentlyOpened(nbPath());
      await PinNotebookFiles.delete(nbPath());
      expect(
        Directory(p.join(folder.path, 'Analisi.ping')).existsSync(),
        isFalse,
      );
      expect(stows.recentFiles.value, isNot(contains(nbPath())));
      final children = await FileManager.getChildrenOfDirectory(relativeFolder);
      expect(children!.files, ['nota']);
    });

    test('rename renames folder and title, and updates Recent', () async {
      PinLibrary.markRecentlyOpened(nbPath());
      final renamed = await PinNotebookFiles.rename(nbPath(), 'Analisi II');
      expect(renamed, '$relativeFolder/Analisi II.ping');
      expect(
        Directory(p.join(folder.path, 'Analisi.ping')).existsSync(),
        isFalse,
      );
      final manifest = await NotebookDirectory(
        Directory(p.join(folder.path, 'Analisi II.ping')),
      ).readManifest();
      expect(manifest.title, 'Analisi II');
      expect(stows.recentFiles.value, contains(renamed));
      expect(stows.recentFiles.value, isNot(contains(nbPath())));
      expect(
        pinNotebookStore.isOpen(
          Directory(p.join(folder.path, 'Analisi II.ping')),
        ),
        isFalse,
      );
    });

    test('rename still works when the manifest is damaged', () async {
      File(p.join(folder.path, 'Analisi.ping', 'manifest.json'))
          .writeAsStringSync('{"format": 1, "id":');
      final renamed = await PinNotebookFiles.rename(nbPath(), 'Rotto');
      expect(renamed, '$relativeFolder/Rotto.ping');
      expect(Directory(p.join(folder.path, 'Rotto.ping')).existsSync(), isTrue);
    });

    test('move keeps the name, or adds (2) when taken', () async {
      Directory(p.join(folder.path, 'Scuola')).createSync();
      await NotebookDirectory.create(
        Directory(p.join(folder.path, 'Scuola', 'Analisi.ping')),
        title: 'Analisi',
      );
      final moved = await PinNotebookFiles.move(
        nbPath(),
        '$relativeFolder/Scuola/',
      );
      expect(moved, '$relativeFolder/Scuola/Analisi (2).ping');
      expect(
        File(p.join(folder.path, 'Scuola', 'Analisi (2).ping', 'manifest.json'))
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
        Directory(p.join(folder.path, 'Analisi.ping')),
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
        Directory(p.join(folder.path, 'Analisi.ping')).existsSync(),
        isTrue,
      );
    });

    test('a notebook still closing is waited for, then deleted', () async {
      final handle = await pinNotebookStore.open(
        Directory(p.join(folder.path, 'Analisi.ping')),
      );
      handle.notebook.rename('modificato');
      final closing = handle.close(); // saving in the background
      await PinNotebookFiles.delete(nbPath());
      await closing;
      expect(
        Directory(p.join(folder.path, 'Analisi.ping')).existsSync(),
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
        Directory(p.join(folder.path, 'Analisi.ping')),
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
        Directory(p.join(folder.path, 'Scuola', 'Analisi.ping')),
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
