import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/file_library.dart';
import 'package:ping_notes/pin/storage/file_place.dart';
import 'package:ping_notes/pin/storage/library_trash.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';

void main() {
  late Directory temp, library;
  late File file;
  late NotebookStore store;
  late FileLibrary folders;
  late DateTime clock;

  final placed = <(String?, String)>[];
  final deleted = <String>[];

  FileLibrary make() => FileLibrary(
    files: library,
    folders: Directory(p.join(temp.path, 'app', 'work')),
    store: store,
    device: 'here',
    now: () => clock,
    onPlaced: (from, to) => placed.add((
      from == null ? null : p.basename(from.path),
      p.basename(to.path),
    )),
    onGone: (folder) async {
      deleted.add(p.basename(folder.path));
      await LibraryTrash(folders.folders).put(folder);
    },
  );

  Directory folderOf(String path) =>
      Directory(p.join(folders.folders.path, path));
  File at(String path) => File(p.join(library.path, path));

  /// Until there is nothing more to do, as the app does.
  Future<void> look() async {
    for (var i = 0; i < 10; i++) {
      final isOver = await folders.look();
      if (!folders.takeAgain() && isOver) return;
      clock = clock.add(const Duration(seconds: 6));
    }
    fail('It never ends');
  }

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
    temp = Directory.systemTemp.createTempSync('pin_file_library_test_');
    library = Directory(p.join(temp.path, 'library'))..createSync();
    file = File(p.join(library.path, 'Fisica.ping'));
    clock = DateTime.now().add(const Duration(hours: 1));
    placed.clear();
    deleted.clear();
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
    await look();
    final folder = folderOf('Fisica.ping');
    expect(await textsIn(NotebookDirectory(folder)), {'a': 'one', 'b': 'two'});
    expect(placed, [(null, 'Fisica.ping')]);
    final before = file.lastModifiedSync();
    await look();
    expect(file.lastModifiedSync(), before, reason: 'nothing to write');

    await edit(folder, {'a': 'changed', 'b': 'two'});
    expect(await textsInFile(), {'a': 'one', 'b': 'two'});
    expect(await folders.write(folder), isTrue);
    expect(await textsInFile(), {'a': 'changed', 'b': 'two'});
  });

  test('after a sudden end, what was saved is found and written', () async {
    await look();
    await edit(folderOf('Fisica.ping'), {'a': 'saved'});
    restart();
    await look();
    expect(await textsInFile(), {'a': 'saved'});
  });

  test('folders of before become files, and nothing is deleted', () async {
    for (final name in ['Old.ping', 'Older.pin', 'Scuola/In.ping']) {
      await NotebookDirectory.create(
        Directory(p.join(library.path, name)),
        title: p.basenameWithoutExtension(name),
      );
    }
    final note = at('Saber.sbn2')..writeAsStringSync('note');
    final was = folderContents(Directory(p.join(library.path, 'Old.ping')));
    await look();
    for (final name in ['Old.ping', 'Older.ping', 'Scuola/In.ping']) {
      expect(at(name).existsSync(), isTrue, reason: name);
      expect(folderOf(name).existsSync(), isTrue, reason: name);
    }
    final now = folderContents(folderOf('Old.ping'))
      ..removeWhere((name, _) => name.startsWith('local/'));
    expect(now, was);
    expect(note.readAsStringSync(), 'note');
    expect(deleted, isEmpty);
  });

  test('a file changed outside is merged', () async {
    await look();
    final folder = folderOf('Fisica.ping');
    await edit(folder, {'a': 'here', 'b': 'two'});
    await editOutside({'a': 'one', 'b': 'there'});
    await look();
    expect(await textsIn(NotebookDirectory(folder)), {
      'a': 'here',
      'b': 'there',
    });
    expect(await textsInFile(), {'a': 'here', 'b': 'there'});
    expect(placed.last, ('Fisica.ping', 'Fisica.ping'));

    // Also while it is open.
    final handle = await store.open(folder);
    await editOutside({'a': 'here', 'b': 'too'});
    await look();
    final page = handle.notebook.outline.allPageIds.single;
    expect(
      (await handle.notebook.page(page)).elements
          .whereType<MarkdownElement>()
          .map((each) => each.source),
      ['here', 'too'],
    );
    await handle.close();
  });

  test('the base of the merge outlives the cleanup of the history', () async {
    await look();
    final folder = folderOf('Fisica.ping');
    for (var i = 0; i < 4; i++) {
      clock = clock.add(const Duration(days: 40));
      await edit(folder, {'a': 'here $i', 'b': 'two'});
    }
    await editOutside({'a': 'one'});
    await look();
    // Without the base, "b" could not be known to be deleted.
    expect(await textsInFile(), {'a': 'here 3'});
  });

  test('a file put back from a backup wins, the rest is history', () async {
    final backup = file.readAsBytesSync();
    await look();
    final folder = folderOf('Fisica.ping');
    await edit(folder, {'a': 'new'});
    await folders.write(folder);
    file
      ..writeAsBytesSync(backup)
      ..setLastModifiedSync(DateTime(2020));
    await look();
    expect(await textsIn(NotebookDirectory(folder)), {'a': 'one', 'b': 'two'});
    expect(await NotebookDirectory(folder).history.points(), isNotEmpty);
  });

  test('moved and renamed outside, the folder follows', () async {
    await look();
    await edit(folderOf('Fisica.ping'), {'a': 'here'});
    Directory(p.join(library.path, 'Scuola')).createSync();
    file = file.renameSync(at('Scuola/Altro.ping').path);
    await look();
    expect(deleted, isEmpty);
    expect(folderOf('Fisica.ping').existsSync(), isFalse);
    final folder = NotebookDirectory(folderOf('Scuola/Altro.ping'));
    expect((await folder.readManifest()).title, 'Altro');
    expect(await textsInFile(), {'a': 'here'});
    expect(placed.last, ('Fisica.ping', 'Altro.ping'));
  });

  test('moved by the app, the file follows', () async {
    await look();
    final target = folderOf('Scuola/Altro.ping');
    target.parent.createSync();
    folderOf('Fisica.ping').renameSync(target.path);
    // Another one takes the old name at once.
    await NotebookDirectory.create(folderOf('Fisica.ping'), title: 'New');
    await look();
    expect(await textsInFile(at('Scuola/Altro.ping')), {
      'a': 'one',
      'b': 'two',
    });
    expect((await PingFile.readManifest(file)).title, 'New');
    expect(deleted, isEmpty);
  });

  test('a copy is a notebook of its own', () async {
    await look();
    file.copySync(at('Copy.ping').path);
    await look();
    final ids = {
      for (final name in ['Fisica.ping', 'Copy.ping'])
        (await PingFile.readManifest(at(name))).id,
    };
    expect(ids, hasLength(2));
    await edit(folderOf('Copy.ping'), {'a': 'copy'});
    await look();
    expect(await textsInFile(at('Copy.ping')), {'a': 'copy'});
    expect(await textsInFile(), {'a': 'one', 'b': 'two'});
  });

  test('the library may move as a whole', () async {
    await look();
    library = library.renameSync(p.join(temp.path, 'moved'));
    file = at('Fisica.ping');
    restart();
    await look();
    expect(deleted, isEmpty);
    expect(folders.vanished, isEmpty);
    await edit(folderOf('Fisica.ping'), {'a': 'here'});
    await look();
    expect(await textsInFile(), {'a': 'here'});
  });

  test('a damaged file is written again after a copy of it is kept', () async {
    await look();
    final folder = folderOf('Fisica.ping');
    await edit(folder, {'a': 'here'});
    final broken = file.readAsBytesSync().sublist(0, 200);
    file.writeAsBytesSync(broken);
    clock = DateTime.now();
    expect(await folders.look(), isFalse, reason: 'still arriving');
    expect(file.readAsBytesSync(), broken);
    clock = clock.add(const Duration(minutes: 1));
    await look();
    expect(await textsInFile(), {'a': 'here'});
    final kept = folders.damaged.listSync().single as File;
    expect(kept.readAsBytesSync(), broken);
  });

  for (final isGone in [true, false]) {
    test('a page lost here is taken back from the file ($isGone)', () async {
      await look();
      final folder = folderOf('Fisica.ping');
      final notebook = NotebookDirectory(folder);
      final manifest = await notebook.readManifest();
      final page = notebook.pageFile(manifest.pages.values.single.file);
      isGone ? page.deleteSync() : page.writeAsStringSync('{');
      final handle = await store.open(folder);
      handle.notebook.rename('Other');
      await handle.close();
      expect(await folders.write(folder), isTrue);
      expect(await textsInFile(), {'a': 'one', 'b': 'two'});
      expect((await PingFile.readManifest(file)).title, 'Other');
      expect(await textsIn(notebook), {'a': 'one', 'b': 'two'});
    });
  }

  test('while the disk is not there, it is not written', () async {
    await look();
    final folder = folderOf('Fisica.ping');
    expect(await folders.write(folder), isTrue);
    await edit(folder, {'a': 'changed'});
    library.renameSync('${library.path}-away');
    expect(await folders.write(folder), isFalse);
    Directory('${library.path}-away').renameSync(library.path);
    expect(await folders.write(folder), isTrue);
    expect(await textsInFile(), {'a': 'changed'});
  });

  test('with a name as long as it can be', () async {
    file = file.renameSync(p.join(library.path, '${'記' * 83}.ping'));
    await look();
    final folder = folderOf(p.basename(file.path));
    await edit(folder, {'a': 'changed'});
    expect(await folders.write(folder), isTrue);
    expect(await textsInFile(), {'a': 'changed'});
  }, skip: !Platform.isLinux);

  test('a file that is no notebook is left alone', () async {
    final other = at('Other.ping')..writeAsStringSync('hello');
    await look();
    await look();
    expect(other.readAsStringSync(), 'hello');
    expect(folderOf('Other.ping').existsSync(), isFalse);
  });

  test('another notebook in its place: both stay', () async {
    await look();
    final other = await NotebookDirectory.create(
      Directory(p.join(temp.path, 'made2')),
      title: 'Other',
    );
    await edit(folderOf('Fisica.ping'), {'a': 'here'});
    await PingFile.write(other, file);
    final bytes = file.readAsBytesSync();
    await look();
    expect(file.readAsBytesSync(), bytes);
    expect(await textsInFile(at('Fisica (2).ping')), {'a': 'here'});
    expect(
      (await NotebookDirectory(folderOf('Fisica.ping')).readManifest()).title,
      'Other',
    );
    expect(library.listSync(), hasLength(2));
  });

  Future<void> addThree() async {
    for (final name in ['A', 'B', 'C']) {
      await NotebookDirectory.create(folderOf('$name.ping'), title: name);
    }
    await look();
  }

  test('deleted outside, it goes to the trash, not at once', () async {
    await addThree();
    final bytes = file.readAsBytesSync(), time = file.lastModifiedSync();
    file.deleteSync();
    expect(await folders.look(), isFalse);
    expect(deleted, isEmpty);
    clock = clock.add(const Duration(seconds: 6));
    await look();
    expect(deleted, ['Fisica.ping']);

    // Taken out of the trash of the computer, it is there again.
    file
      ..writeAsBytesSync(bytes)
      ..setLastModifiedSync(time);
    await look();
    expect(file.existsSync(), isTrue);
    expect(folderOf('Fisica.ping').existsSync(), isTrue);
  });

  test('deleted outside with something not written yet, it stays', () async {
    await addThree();
    await edit(folderOf('Fisica.ping'), {'a': 'here'});
    file.deleteSync();
    await look();
    expect(deleted, isEmpty);
    expect(await textsInFile(), {'a': 'here'});
  });

  test('deleted by the app, the file goes; restored, it is back', () async {
    await addThree();
    final trash = LibraryTrash(folders.folders);
    await trash.put(folderOf('Fisica.ping'));
    await look();
    expect(file.existsSync(), isFalse);
    expect(folderOf('Fisica.ping').existsSync(), isFalse);
    await trash.restore((await trash.list()).single);
    await look();
    expect(await textsInFile(), {'a': 'one', 'b': 'two'});
    expect(deleted, isEmpty);
  });

  test('many that vanish are not deleted until somebody says so', () async {
    await addThree();
    final away = library.renameSync(p.join(temp.path, 'away'));
    for (var i = 0; i < 3; i++) {
      expect(await folders.look(), isFalse);
      clock = clock.add(const Duration(minutes: 1));
    }
    library.createSync();
    await look();
    expect(deleted, isEmpty);
    expect(folders.vanished, hasLength(4));

    // The disk is back.
    library.deleteSync();
    away.renameSync(library.path);
    await look();
    expect(folders.vanished, isEmpty);

    for (final each in library.listSync()) {
      each.deleteSync();
    }
    await look();
    await folders.settleVanished(delete: false);
    await look();
    expect(library.listSync(), hasLength(4));
    expect(await textsInFile(), {'a': 'one', 'b': 'two'});

    for (final each in library.listSync()) {
      each.deleteSync();
    }
    await look();
    await folders.settleVanished(delete: true);
    await look();
    expect(deleted, hasLength(4));
    expect(library.listSync(), isEmpty);
  });

  test('without knowing what the file said, nothing is lost', () async {
    await look();
    final folder = folderOf('Fisica.ping');
    await edit(folder, {'a': 'one', 'c': 'here'});
    FilePlace.fileIn(folder).writeAsStringSync('{');
    restart();
    await look();
    expect(await textsInFile(), {'a': 'one', 'b': 'two', 'c': 'here'});
  });
}

/// What is in [folder], by path.
Map<String, String> folderContents(Directory folder) => {
  for (final each in folder.listSync(recursive: true).whereType<File>())
    p.split(p.relative(each.path, from: folder.path)).join('/'): base64Encode(
      each.readAsBytesSync(),
    ),
};
