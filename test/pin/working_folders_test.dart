import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/file_place.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';
import 'package:ping_notes/pin/storage/working_folders.dart';

void main() {
  late Directory temp, library;
  late File file;
  late NotebookStore store;
  late WorkingFolders folders;
  late DateTime clock;

  WorkingFolders make() => WorkingFolders(
    root: Directory(p.join(temp.path, 'app', 'work')),
    library: library,
    store: store,
    device: 'here',
    now: () => clock,
  );

  /// As after the app was closed.
  void restart() {
    store = NotebookStore(now: () => clock);
    folders = make();
  }

  PageData pageWith(String id, Map<String, String> texts) => PageData(
    id: id,
    size: PageSize.a4Portrait,
    elements: [
      for (final MapEntry(:key, :value) in texts.entries)
        MarkdownElement(
          id: key,
          layout: MarkdownLayout.free,
          source: value,
          rect: const PinRect(50, 50, 200),
        ),
    ],
  );

  Future<Map<String, String>> textsIn(NotebookDirectory notebook) async {
    final manifest = await notebook.readManifest();
    return {
      for (final MapEntry(:key, :value) in manifest.pages.entries)
        for (final element in (await notebook.readPage(
          key,
          value,
          standardElements,
        )).elements)
          if (element is MarkdownElement) element.id: element.source,
    };
  }

  var unpacked = 0;
  Future<Map<String, String>> textsInFile([File? other]) async {
    final (:notebook, :problems) = await PingFile.unpack(
      other ?? file,
      Directory(p.join(temp.path, 'look${unpacked++}')),
    );
    expect(problems, isEmpty);
    return textsIn(notebook);
  }

  /// Writes [texts] in the only page of the notebook worked on in [folder].
  Future<void> edit(Directory folder, Map<String, String> texts) async {
    final handle = await store.open(folder);
    final id = handle.notebook.outline.allPageIds.single;
    await handle.notebook.page(id);
    handle.notebook.updatePage(id, (_) => pageWith(id, texts));
    await handle.close();
  }

  /// Another program changes [file], a while later.
  Future<void> editOutside(Map<String, String> texts, {File? from}) async {
    clock = clock.add(const Duration(minutes: 1));
    final (:notebook, problems: _) = await PingFile.unpack(
      from ?? file,
      Directory(p.join(temp.path, 'other${unpacked++}')),
    );
    final before = await notebook.readManifest();
    final id = before.pageIds.single;
    final page = pageWith(id, texts);
    await notebook.commit(
      before.copyWith(
        pages: {
          id: PageEntry(file: await notebook.writePage(page), size: page.size),
        },
      ),
      previous: before,
    );
    await PingFile.write(notebook, file);
  }

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('pin_working_test_');
    library = Directory(p.join(temp.path, 'library'))..createSync();
    file = File(p.join(library.path, 'Fisica.ping'));
    clock = DateTime.now().add(const Duration(hours: 1));
    restart();
    final made = await NotebookDirectory.create(
      Directory(p.join(temp.path, 'made')),
      title: 'Fisica',
    );
    await PingFile.write(made, file);
    await editOutside({'a': 'one', 'b': 'two'});
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('what is written goes to the file, and nothing else is', () async {
    final (:folder, :problems) = await folders.open(file);
    expect(problems, isEmpty);
    final before = file.readAsBytesSync();
    expect(await folders.write(folder), isTrue);
    expect(file.readAsBytesSync(), before, reason: 'nothing to write');

    await edit(folder, {'a': 'changed', 'b': 'two'});
    expect(await textsInFile(), {'a': 'one', 'b': 'two'});
    expect((await folders.unwritten()).single.path, folder.path);
    expect(await folders.write(folder), isTrue);
    expect(await textsInFile(), {'a': 'changed', 'b': 'two'});
    expect(await folders.unwritten(), isEmpty);
    expect((await folders.open(file)).folder.path, folder.path);
  });

  test('after a sudden end, what was saved is found and written', () async {
    final folder = (await folders.open(file)).folder;
    await edit(folder, {'a': 'saved'});
    restart();
    expect((await folders.open(file)).folder.path, folder.path);
    expect(await textsIn(NotebookDirectory(folder)), {'a': 'saved'});
    for (final each in await folders.unwritten()) {
      await folders.write(each);
    }
    expect(await textsInFile(), {'a': 'saved'});
  });

  test('a file changed outside is merged, on opening and on writing', () async {
    final folder = (await folders.open(file)).folder;
    await edit(folder, {'a': 'here', 'b': 'two'});
    await editOutside({'a': 'one', 'b': 'there'});
    await folders.open(file);
    expect(await textsIn(NotebookDirectory(folder)), {
      'a': 'here',
      'b': 'there',
    });
    await folders.write(folder);
    expect(await textsInFile(), {'a': 'here', 'b': 'there'});

    await edit(folder, {'a': 'again', 'b': 'there'});
    await editOutside({'a': 'here', 'b': 'too'});
    await folders.write(folder);
    expect(await textsInFile(), {'a': 'again', 'b': 'too'});
  });

  test('the base of the merge outlives the cleanup of the history', () async {
    final folder = (await folders.open(file)).folder;
    for (var i = 0; i < 4; i++) {
      clock = clock.add(const Duration(days: 40));
      await edit(folder, {'a': 'here $i', 'b': 'two'});
    }
    await editOutside({'a': 'one'});
    await folders.write(folder);
    // Without the base, "b" could not be known to be deleted.
    expect(await textsInFile(), {'a': 'here 3'});
  });

  test(
    'a file put back from an old backup wins, the rest is in the history',
    () async {
      final backup = file.copySync(p.join(temp.path, 'backup'));
      final folder = (await folders.open(file)).folder;
      await edit(folder, {'a': 'new'});
      await folders.write(folder);
      file.writeAsBytesSync(backup.readAsBytesSync());
      file.setLastModifiedSync(DateTime(2020));
      await folders.open(file);
      expect(await textsIn(NotebookDirectory(folder)), {
        'a': 'one',
        'b': 'two',
      });
      expect(await NotebookDirectory(folder).history.points(), isNotEmpty);
    },
  );

  test('a moved file keeps its folder, and a copy gets its own', () async {
    final folder = (await folders.open(file)).folder;
    await edit(folder, {'a': 'here'});
    final sub = Directory(p.join(library.path, 'Scuola'))..createSync();
    file = file.renameSync(p.join(sub.path, 'Altro.ping'));
    expect((await folders.open(file)).folder.path, folder.path);
    expect(await textsIn(NotebookDirectory(folder)), {'a': 'here'});

    final copy = file.copySync(p.join(temp.path, 'Copy.ping'));
    final other = (await folders.open(copy)).folder;
    expect(other.path, isNot(folder.path));
    final ids = {
      for (final each in [folder, other])
        (await NotebookDirectory(each).readManifest()).id,
    };
    expect(ids, hasLength(2));
    await edit(other, {'a': 'copy'});
    await folders.write(other);
    await folders.write(folder);
    expect(await textsInFile(copy), {'a': 'copy'});
    expect(await textsInFile(), {'a': 'here'});
  });

  test('the library may move as a whole', () async {
    final folder = (await folders.open(file)).folder;
    library = library.renameSync(p.join(temp.path, 'moved'));
    file = File(p.join(library.path, 'Fisica.ping'));
    restart();
    expect((await folders.open(file)).folder.path, folder.path);
    expect((await folders.fileOf(folder))!.path, file.path);
  });

  test('a damaged file is written again after a copy of it is kept', () async {
    final folder = (await folders.open(file)).folder;
    await edit(folder, {'a': 'here'});
    final damaged = Uint8List.fromList(
      file.readAsBytesSync().take(200).toList(),
    );
    file.writeAsBytesSync(damaged);

    clock = DateTime.now();
    expect(await folders.write(folder), isFalse, reason: 'still arriving');
    expect(file.readAsBytesSync(), damaged);
    expect((await folders.open(file)).folder.path, folder.path);

    clock = clock.add(const Duration(minutes: 1));
    expect(await folders.write(folder), isTrue);
    expect(await textsInFile(), {'a': 'here'});
    final kept = folders.damaged.listSync().single as File;
    expect(kept.readAsBytesSync(), damaged);
  });

  test('another notebook in its place is not written over', () async {
    final folder = (await folders.open(file)).folder;
    final other = await NotebookDirectory.create(
      Directory(p.join(temp.path, 'made2')),
      title: 'Other',
    );
    await PingFile.write(other, file);
    final bytes = file.readAsBytesSync();
    expect(await folders.write(folder), isTrue);
    expect(library.listSync(), hasLength(1), reason: 'nothing to write');

    await edit(folder, {'a': 'here'});
    expect(await folders.write(folder), isTrue);
    expect(file.readAsBytesSync(), bytes);
    final beside = File(p.join(library.path, 'Fisica (2).ping'));
    expect(await textsInFile(beside), {'a': 'here'});
    expect((await folders.open(file)).folder.path, isNot(folder.path));
  });

  test('a file deleted outside comes back only if something changed', () async {
    final folder = (await folders.open(file)).folder;
    file.deleteSync();
    await folders.write(folder);
    expect(file.existsSync(), isFalse);
    await edit(folder, {'a': 'here'});
    await folders.write(folder);
    expect(await textsInFile(), {'a': 'here'});
  });

  test('without knowing where the file was, nothing is lost', () async {
    final folder = (await folders.open(file)).folder;
    await edit(folder, {'a': 'one', 'b': 'two', 'c': 'here'});
    FilePlace.fileIn(folder).writeAsStringSync('{');
    restart();
    expect((await folders.open(file)).folder.path, folder.path);
    expect(await textsIn(NotebookDirectory(folder)), {
      'a': 'one',
      'b': 'two',
      'c': 'here',
    });
  });

  test('opened twice at once, it is one folder', () async {
    final both = await Future.wait([folders.open(file), folders.open(file)]);
    expect(both.first.folder.path, both.last.folder.path);
    final left = folders.root.listSync().map((each) => p.basename(each.path));
    expect(left.where((name) => name.startsWith('.')), isEmpty);
    expect(left, hasLength(1));
  });

  test('a copy of the file that could not be read whole is kept', () async {
    final folder = (await folders.open(file)).folder;
    await edit(folder, {'a': 'here', 'b': 'two'});
    await editOutside({'a': 'there'});
    final bytes = file.readAsBytesSync();
    final manifest = (await PingFile.readManifest(file)).pages.values.single;
    // The name of the page stays in the list, its content is gone.
    final at = latin1.decode(bytes).indexOf('ping/pages/${manifest.file}');
    bytes.fillRange(at + 120, at + 140, 0);
    file
      ..writeAsBytesSync(bytes)
      ..setLastModifiedSync(DateTime(2020));
    final (folder: _, :problems) = await folders.open(file);
    expect(problems, [manifest.file]);
    expect(await textsIn(NotebookDirectory(folder)), {'a': 'here', 'b': 'two'});
    await folders.write(folder);
    expect(await textsInFile(), {'a': 'here', 'b': 'two'});
    expect(folders.damaged.listSync(), hasLength(1));
  });
}
