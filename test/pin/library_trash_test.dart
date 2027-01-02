import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/storage/library_trash.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

void main() {
  late Directory library;
  late LibraryTrash trash;
  setUp(() {
    library = Directory.systemTemp.createTempSync('pin_trash_test_');
    trash = LibraryTrash(library);
  });
  tearDown(() => library.deleteSync(recursive: true));

  Directory at(String path) => Directory(p.join(library.path, path));
  File file(String path) => File(p.join(library.path, path));
  Future<String> create(String path) async {
    await at(path).parent.create(recursive: true);
    final made = await NotebookDirectory.create(at(path), title: 'N');
    return (await made.readManifest()).id;
  }

  Future<String> idOf(String path) async =>
      (await NotebookDirectory(at(path)).readManifest()).id;

  test('a notebook goes and comes back, also where a new one is', () async {
    final id = await create('A/B/N.ping');
    expect(await trash.put(at('A/B/N.ping')), isTrue);
    expect(at('A/B/N.ping').existsSync(), isFalse);
    final other = await create('A/B/N.ping');
    final trashed = (await trash.list()).single;
    expect(trashed.name, 'N.ping');
    expect(trashed.folder, 'A/B');
    final back = await trash.restore(trashed);
    expect(back.path, at('A/B/N (2).ping').path);
    expect(await idOf('A/B/N (2).ping'), id);
    expect(await idOf('A/B/N.ping'), other);
    expect(await trash.list(), isEmpty);
    expect(file('A/B/N (2).ping/local/trash.json').existsSync(), isFalse);
  });

  test('its folder went away, or is not known', () async {
    await create('A/N.ping');
    await create('M.ping');
    final time = DateTime.utc(2027);
    await trash.put(at('A/N.ping'), now: time);
    await at('A').delete();
    await trash.put(at('M.ping'), now: time);
    for (final each in await trash.list()) {
      if (each.name == 'M.ping') {
        File(p.join(each.directory.path, 'local', 'trash.json'))
            .writeAsStringSync('{"fol');
      }
    }
    for (final each in await trash.list()) {
      await trash.restore(each);
    }
    expect(at('A/N.ping').existsSync(), isTrue);
    expect(at('M.ping').existsSync(), isTrue);
  });

  test('a Saber note with its pictures', () async {
    at('S').createSync();
    for (final name in ['N.sbn2', 'N.sbn2.0', 'N.sbn2.p']) {
      file('S/$name').writeAsStringSync(name);
    }
    await trash.putNote(file('S/N.sbn2'), [
      file('S/N.sbn2.0'),
      file('S/N.sbn2.p'),
    ]);
    expect(at('S').listSync(), isEmpty);
    file('S/N.sbn').writeAsStringSync('another');
    final trashed = (await trash.list()).single;
    expect(LibraryTrash.thumbnailOf(trashed).existsSync(), isTrue);
    await trash.restore(trashed);
    expect(file('S/N.sbn').readAsStringSync(), 'another');
    expect(file('S/N (2).sbn2').readAsStringSync(), 'N.sbn2');
    expect(file('S/N (2).sbn2.0').readAsStringSync(), 'N.sbn2.0');
    expect(file('S/N (2).sbn2.p').readAsStringSync(), 'N.sbn2.p');
    expect(await trash.list(), isEmpty);
  });

  test('two at the same moment; not one in use; 30 days', () async {
    await create('A/N.ping');
    await create('B/N.ping');
    await create('Used.ping');
    final time = DateTime.utc(2027);
    await trash.put(at('A/N.ping'), now: time);
    await trash.put(at('B/N.ping'), now: time);
    expect(await trash.put(at('Used.ping'), isFree: () => false), isFalse);
    expect(at('Used.ping').existsSync(), isTrue);
    await trash.expire(now: time.add(const Duration(days: 30)));
    expect(await trash.list(), hasLength(2));
    await trash.expire(now: time.add(const Duration(days: 30, minutes: 1)));
    expect(await trash.list(), isEmpty);
  });
}
