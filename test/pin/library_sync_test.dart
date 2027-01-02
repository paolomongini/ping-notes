import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/storage/library_folder.dart';
import 'package:ping_notes/pin/storage/library_trash.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/sync/deletions.dart';
import 'package:ping_notes/pin/sync/library_sync.dart';
import 'package:ping_notes/pin/sync/notebook_sync.dart';

import '../utils/memory_remote.dart';

/// The time on all the devices; tests move it.
var _now = DateTime.utc(2027, 3);

MarkdownElement text(String id, String source) => MarkdownElement(
  id: id,
  layout: MarkdownLayout.free,
  source: source,
  rect: const PinRect(50, 50, 200),
);

class Device {
  new(this.name, this.remote, Directory temp)
    : library = Directory(p.join(temp.path, name))..createSync(),
      deletions = Deletions(File(p.join(temp.path, '$name.json')));

  final String name;
  final MemoryRemote remote;
  final Directory library;
  final Deletions deletions;
  final store = NotebookStore();
  final placed = <String>[];
  late final trash = LibraryTrash(library);

  late LibrarySync sync = _make();

  LibrarySync _make() => LibrarySync(
    library: library,
    store: store,
    deletions: deletions,
    sync: NotebookSync(
      remote: remote,
      server: 'me',
      device: name,
      now: () => _now,
      retryDelay: Duration.zero,
    ),
    onPlaced: (from, to) => placed.add('${_rel(from)} > ${_rel(to)}'),
  );

  /// The app is closed and opened again.
  void restart() => sync = _make();

  String? _rel(Directory? root) => root == null
      ? null
      : p.split(p.relative(root.path, from: library.path)).join('/');

  Directory at(String path) => Directory(p.join(library.path, path));

  Future<void> create(String path, {String? title}) async {
    await at(p.dirname(path)).create(recursive: true);
    await NotebookDirectory.create(
      at(path),
      title: title ?? p.basenameWithoutExtension(path),
    );
  }

  Future<void> write(String path, String id, [String? source]) async {
    final handle = await store.open(at(path));
    final page = handle.notebook.outline.pageIds.first;
    await handle.notebook.page(page);
    handle.notebook.addElements(page, [text(id, source ?? id)]);
    await handle.close();
  }

  Future<Set<String>> texts(String path) async {
    final handle = await store.open(at(path));
    final page = await handle.notebook.page(
      handle.notebook.outline.pageIds.first,
    );
    await handle.close();
    return {for (final element in page.elements) element.id};
  }

  Future<void> rename(String from, String to) async {
    await at(p.dirname(to)).create(recursive: true);
    at(from).renameSync(at(to).path);
    final directory = NotebookDirectory(at(to));
    final manifest = await directory.readManifest();
    await directory.commit(
      manifest.copyWith(title: p.basenameWithoutExtension(to)),
      previous: manifest,
    );
  }

  Future<void> delete(String path) async {
    await deletions.add(at(path));
    await trash.put(at(path), now: _now);
  }

  Future<void> restore() async => trash.restore((await trash.list()).first);

  Future<Manifest> manifest(String path) =>
      NotebookDirectory(at(path)).readManifest();

  Future<List<String>> notebooks() async =>
      [for (final root in await notebooksUnder(library)) _rel(root)!]..sort();
}

void main() {
  late Directory temp;
  late MemoryRemote remote;
  late Device ipad, linux;

  setUp(() {
    _now = DateTime.utc(2027, 3);
    temp = Directory.systemTemp.createTempSync('pin_library_sync_test_');
    remote = MemoryRemote();
    ipad = Device('iPad', remote, temp);
    linux = Device('Linux', remote, temp);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  /// Until both have seen everything.
  Future<void> settle() async {
    for (var i = 0; i < 2; i++) {
      await ipad.sync.pass();
      await linux.sync.pass();
    }
    expect(ipad.sync.problems, isEmpty);
    expect(linux.sync.problems, isEmpty);
  }

  /// A notebook on both.
  Future<void> share([String path = 'Notes.pin']) async {
    await ipad.create(path);
    await ipad.write(path, 'el_a');
    await settle();
  }

  test('notebooks of both, in their folders; then one request', () async {
    await ipad.create('School/Maths.pin');
    await ipad.write('School/Maths.pin', 'el_a');
    await linux.create('Work.pin');
    await settle();
    for (final device in [ipad, linux]) {
      expect(await device.notebooks(), ['School/Maths.pin', 'Work.pin']);
    }
    expect(await linux.texts('School/Maths.pin'), {'el_a'});
    expect(linux.placed, contains('null > School/Maths.pin'));

    await settle();
    for (final restart in [false, true]) {
      if (restart) ipad.restart();
      remote.requests = 0;
      await ipad.sync.pass();
      expect(remote.requests, 1);
    }

    await linux.write('School/Maths.pin', 'el_b');
    await linux.sync.pass();
    await ipad.sync.pass();
    expect(await ipad.texts('School/Maths.pin'), {'el_a', 'el_b'});
  });

  test('two notebooks with the same name are both there', () async {
    await ipad.create('Notes.pin');
    await ipad.write('Notes.pin', 'el_i');
    await linux.create('Notes.pin');
    await linux.write('Notes.pin', 'el_l');
    await settle();
    for (final device in [ipad, linux]) {
      expect(await device.notebooks(), ['Notes (2).pin', 'Notes.pin']);
      expect(
        {
          ...await device.texts('Notes.pin'),
          ...await device.texts('Notes (2).pin'),
        },
        {'el_i', 'el_l'},
      );
    }
    expect(linux.placed.where((each) => !each.startsWith('null')), isEmpty);
  });

  test('renamed and moved', () async {
    await share();
    await ipad.rename('Notes.pin', 'School/Physics.pin');
    await linux.write('Notes.pin', 'el_b');
    await settle();
    for (final device in [ipad, linux]) {
      expect(await device.notebooks(), ['School/Physics.pin']);
      expect(await device.texts('School/Physics.pin'), {'el_a', 'el_b'});
    }
    expect(linux.placed, contains('Notes.pin > School/Physics.pin'));

    // And back to the first folder.
    await linux.rename('School/Physics.pin', 'Physics.pin');
    await settle();
    expect(await ipad.notebooks(), ['Physics.pin']);
  });

  test('moved elsewhere while it is open here: it waits', () async {
    await share();
    final handle = await linux.store.open(linux.at('Notes.pin'));
    await ipad.rename('Notes.pin', 'School/Physics.pin');
    await settle();
    await settle();
    expect(await linux.notebooks(), ['Notes.pin']);
    expect(await ipad.notebooks(), ['School/Physics.pin']);
    await handle.close();
    await settle();
    expect(await linux.notebooks(), ['School/Physics.pin']);
    expect(await ipad.notebooks(), ['School/Physics.pin']);
  });

  test(
    'something comes while a pen is down: it waits, then it is there',
    () async {
      await share();
      final handle = await linux.store.open(linux.at('Notes.pin'));
      var busy = true;
      handle.session.busyChecks.add(() => busy);
      await ipad.write('Notes.pin', 'el_b');
      await settle();
      await settle();
      expect(await linux.texts('Notes.pin'), {'el_a'});
      busy = false;
      await linux.sync.pass();
      expect(await linux.texts('Notes.pin'), {'el_a', 'el_b'});
      await handle.close();
    },
  );

  test('deleted: in the trash of the others for 30 days', () async {
    await share();
    await ipad.delete('Notes.pin');
    await settle();
    expect(await ipad.notebooks(), isEmpty);
    expect(await linux.notebooks(), isEmpty);
    expect(linux.placed.last, 'Notes.pin > null');
    final trashed = linux.trash.directory.listSync().single;
    expect(p.basename(trashed.path), endsWith('-Notes.pin'));
    expect(remote.files.keys.where((k) => k.startsWith('Readable')), isEmpty);

    // Taken out by hand: it comes back on both.
    trashed.renameSync(linux.at('Notes.pin').path);
    await settle();
    expect(await ipad.notebooks(), ['Notes.pin']);
    expect(await ipad.texts('Notes.pin'), {'el_a'});

    await ipad.delete('Notes.pin');
    await settle();
    _now = _now.add(const Duration(days: 31));
    linux.restart();
    await settle();
    expect(linux.trash.directory.listSync(), isEmpty);
    expect(remote.files, isEmpty);
  });

  test('taken out of the trash: it is back everywhere', () async {
    await share('S/Notes.pin');
    // Before the server knows, and written just before.
    await ipad.write('S/Notes.pin', 'el_b');
    await ipad.delete('S/Notes.pin');
    await ipad.restore();
    await settle();
    expect(await linux.texts('S/Notes.pin'), {'el_a', 'el_b'});

    // After everybody knows, where it was deleted, with something not sent.
    await ipad.write('S/Notes.pin', 'el_c');
    await ipad.delete('S/Notes.pin');
    await settle();
    expect(await linux.notebooks(), isEmpty);
    await ipad.restore();
    await settle();
    expect(await ipad.notebooks(), ['S/Notes.pin']);
    expect(await linux.texts('S/Notes.pin'), {'el_a', 'el_b', 'el_c'});

    // On the other device, after the app was closed.
    await ipad.delete('S/Notes.pin');
    await settle();
    linux.restart();
    await linux.restore();
    await settle();
    expect(await ipad.texts('S/Notes.pin'), {'el_a', 'el_b', 'el_c'});
    expect(await linux.notebooks(), ['S/Notes.pin']);

    // A later deletion counts again.
    await ipad.delete('S/Notes.pin');
    await settle();
    expect(await linux.notebooks(), isEmpty);
  });

  test('taken back before the server knew: deleted elsewhere later', () async {
    await share();
    await ipad.delete('Notes.pin');
    await ipad.restore();
    await settle();
    await linux.delete('Notes.pin');
    await settle();
    expect(await ipad.notebooks(), isEmpty);
    expect(await linux.notebooks(), isEmpty);
  });

  test('a change is worth more than a deletion', () async {
    await share();
    // Written there without having seen the deletion.
    await linux.write('Notes.pin', 'el_b');
    await ipad.delete('Notes.pin');
    await settle();
    expect(await ipad.texts('Notes.pin'), {'el_a', 'el_b'});
    expect(await linux.texts('Notes.pin'), {'el_a', 'el_b'});

    // Sent before the deletion is.
    await linux.write('Notes.pin', 'el_c');
    await linux.sync.pass();
    await ipad.delete('Notes.pin');
    await settle();
    expect(await ipad.texts('Notes.pin'), {'el_a', 'el_b', 'el_c'});
  });

  test('deleted elsewhere while it is open here: it waits', () async {
    await share();
    final handle = await linux.store.open(linux.at('Notes.pin'));
    await ipad.delete('Notes.pin');
    await settle();
    expect(await linux.notebooks(), ['Notes.pin']);
    final page = handle.notebook.outline.pageIds.first;
    await handle.notebook.page(page);
    handle.notebook.addElements(page, [text('el_b', 'b')]);
    await handle.close();
    await settle();
    expect(await ipad.texts('Notes.pin'), {'el_a', 'el_b'});
  });

  test('a library that is not there deletes nothing', () async {
    await share();
    await ipad.at('Notes.pin').delete(recursive: true);
    await settle();
    expect(await ipad.notebooks(), ['Notes.pin']);
    expect(await linux.notebooks(), ['Notes.pin']);
  });

  test('a folder copied by hand is another notebook', () async {
    await share();
    Process.runSync('cp', [
      '-r',
      ipad.at('Notes.pin').path,
      ipad.at('Notes copy.pin').path,
    ]);
    await ipad.write('Notes copy.pin', 'el_copy');
    await settle();
    for (final device in [ipad, linux]) {
      expect(await device.notebooks(), ['Notes copy.pin', 'Notes.pin']);
      expect(await device.texts('Notes.pin'), {'el_a'});
      expect(await device.texts('Notes copy.pin'), {'el_a', 'el_copy'});
      expect((await device.manifest('Notes copy.pin')).title, 'Notes copy');
    }
  });

  test('one damaged notebook does not stop the others', () async {
    await share();
    await ipad.create('Other.pin');
    ipad.at('Broken.pin/manifest.json')
      ..parent.createSync()
      ..path;
    File(p.join(ipad.at('Broken.pin').path, 'manifest.json'))
        .writeAsStringSync('{');
    final id = (await ipad.manifest('Notes.pin')).id;
    remote.files['notebooks/$id/head.json'] = (utf8.encode('{'), 1 << 30);
    await ipad.write('Notes.pin', 'el_b');
    await ipad.sync.pass();
    expect(ipad.sync.problems.keys, containsAll(['Broken', 'Notes']));
    await linux.sync.pass();
    expect(await linux.notebooks(), contains('Other.pin'));
  });

  test('held while it is renamed: the exchange lets go', () async {
    await ipad.create('Notes.pin');
    await ipad.write('Notes.pin', 'el_a');
    Future<void>? held;
    remote.before = (request) async {
      if (held != null || !request.startsWith('write')) return;
      held = ipad.sync.hold(
        ipad.at('Notes.pin'),
        () => ipad.rename('Notes.pin', 'Later.pin'),
      );
    };
    await ipad.sync.pass();
    remote.before = null;
    await held;
    await settle();
    expect(await linux.notebooks(), ['Later.pin']);
    expect(await linux.texts('Later.pin'), {'el_a'});
  });

  test('pages no longer used leave the server after a day', () async {
    await share();
    Iterable<String> pages() =>
        remote.files.keys.where((path) => path.contains('/pages/'));
    for (var i = 0; i < 5; i++) {
      await ipad.write('Notes.pin', 'el_$i');
      await settle();
    }
    expect(pages().length, greaterThan(5));
    for (var day = 0; day < 3; day++) {
      _now = _now.add(const Duration(days: 1, minutes: 1));
      await ipad.write('Notes.pin', 'el_day$day');
      await settle();
      await settle();
    }
    expect(pages().length, lessThanOrEqualTo(3));
    expect((await linux.texts('Notes.pin')).length, 9);
    // Whoever comes now finds everything.
    final late_ = Device('Late', remote, temp);
    await late_.sync.pass();
    expect((await late_.texts('Notes.pin')).length, 9);
  });

  test('a copy to read without the app', () async {
    await ipad.create('School/Maths.pin');
    await ipad.write('School/Maths.pin', 'el_a', '## Limits\n\n\$x\$');
    await settle();
    const path = 'Readable/School/Maths/Maths.md';
    expect(
      utf8.decode(remote.files[path]!.$1),
      startsWith('# Maths\n\n## Limits\n\n\$x\$\n'),
    );

    // Another name: the old one goes away.
    await linux.rename('School/Maths.pin', 'Analysis.pin');
    await settle();
    expect(remote.files.keys.where((key) => key.startsWith('Readable')), [
      'Readable/Analysis/Analysis.md',
    ]);

    // Not while it is open.
    final handle = await ipad.store.open(ipad.at('Analysis.pin'));
    final page = handle.notebook.outline.pageIds.first;
    await handle.notebook.page(page);
    handle.notebook.addElements(page, [text('el_b', 'later')]);
    await settle();
    String copy() =>
        utf8.decode(remote.files['Readable/Analysis/Analysis.md']!.$1);
    expect(copy(), isNot(contains('later')));
    await handle.close();
    await settle();
    expect(copy(), contains('later'));
  });

  test('copies to read of a notebook and a folder with one name', () async {
    Set<String> copies() => {
      for (final path in remote.files.keys)
        if (path.startsWith('Readable/')) path.substring(9),
    };
    await ipad.create('School.pin');
    await ipad.create('School/Maths.pin');
    await settle();
    expect(copies(), {'School/School.md', 'School/Maths/Maths.md'});
    await ipad.rename('School.pin', 'Old.pin');
    await settle();
    expect(copies(), {'Old/Old.md', 'School/Maths/Maths.md'});

    // Into a folder with its own name.
    await ipad.rename('Old.pin', 'Old/Old.pin');
    await settle();
    expect(copies(), {'Old/Old/Old.md', 'School/Maths/Maths.md'});

    // The name passes to another one.
    await ipad.rename('School/Maths.pin', 'School/Logic.pin');
    await ipad.create('School/Maths.pin');
    await settle();
    expect(copies(), {
      'Old/Old/Old.md',
      'School/Logic/Logic.md',
      'School/Maths/Maths.md',
    });
  });

  test('a notebook that went away while exchanging leaves no ghost', () async {
    await share();
    await ipad.write('Notes.pin', 'el_b');
    remote.before = (request) async {
      if (!request.startsWith('replace')) return;
      remote.before = null;
      ipad.at('Notes.pin').renameSync(ipad.at('Other.pin').path);
    };
    await ipad.sync.pass();
    expect(ipad.at('Notes.pin').existsSync(), isFalse);
    await settle();
    expect(await ipad.notebooks(), ['Other.pin']);
    expect(await linux.notebooks(), ['Notes.pin']);
    expect(await linux.texts('Notes.pin'), {'el_a', 'el_b'});
  });

  for (var seed = 0; seed < 6; seed++) {
    test('anything, with a bad network: nothing is lost ($seed)', () async {
      final random = Random(seed);
      final written = <String>{};
      var next = 0;
      for (var round = 0; round < 25; round++) {
        final device = random.nextBool() ? ipad : linux;
        final all = await device.notebooks();
        switch (random.nextInt(6)) {
          case 0 when all.length < 4:
            await device.create('N${next++}.pin');
          case 1 when all.isNotEmpty:
            final from = all[random.nextInt(all.length)];
            final folder = ['', 'A/', 'A/B/'][random.nextInt(3)];
            await device.rename(from, '${folder}R${next++}.pin');
          default:
            if (all.isEmpty) break;
            final id = 'el_${next++}';
            await device.write(all[random.nextInt(all.length)], id);
            written.add(id);
        }
        if (random.nextBool()) continue;
        remote
          ..requests = 0
          ..failAt = random.nextInt(30)
          ..failAfter = random.nextBool();
        try {
          await device.sync.pass();
        } on SocketException {
          if (random.nextBool()) device.restart();
        }
        remote.failAt = null;
      }
      await settle();
      await settle();
      expect(await ipad.notebooks(), await linux.notebooks());
      for (final device in [ipad, linux]) {
        expect({
          for (final path in await device.notebooks())
            ...await device.texts(path),
        }, written);
      }
    });
  }
}
