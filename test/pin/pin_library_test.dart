import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/app/pin_library.dart';
import 'package:saber/pin/storage/notebook_directory.dart';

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
      PinLibrary.saberPath('/docs/Scuola/x.pin', from: '/docs'),
      '/Scuola/x.pin',
    );
  });
}
