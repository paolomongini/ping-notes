import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/app/old_names.dart';
import 'package:ping_notes/pin/sync/nextcloud_remote.dart';

/// Notes and settings made when the app had another name are still found.
void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('pin_old_names'));
  tearDown(() => root.deleteSync(recursive: true));

  File file(String path, [String content = 'x']) =>
      File(p.join(root.path, path))
        ..createSync(recursive: true)
        ..writeAsStringSync(content);

  String notes({required bool isOnlyOurs}) => p.relative(
    OldNames.notesFolderIn(root.path, isOnlyOurs: isOnlyOurs),
    from: root.path,
  );

  group('the folder of the notes', () {
    test('a new installation has the new name', () {
      expect(notes(isOnlyOurs: true), 'Ping Notes');
      expect(notes(isOnlyOurs: false), 'Ping Notes');
      expect(root.listSync(), isEmpty);
    });

    for (final withEmptyOne in [false, true]) {
      test('on a tablet the old one is renamed, with everything in it '
          '(new one ${withEmptyOne ? 'empty' : 'missing'})', () {
        file('Saber/School/Physics.ping/manifest.json', 'notes');
        file('Saber/old.sbn2', 'more');
        if (withEmptyOne)
          Directory(p.join(root.path, 'Ping Notes')).createSync();
        expect(notes(isOnlyOurs: true), 'Ping Notes');
        expect(Directory(p.join(root.path, 'Saber')).existsSync(), isFalse);
        final moved = p.join(root.path, 'Ping Notes');
        expect(
          File(p.join(moved, 'School', 'Physics.ping', 'manifest.json'))
              .readAsStringSync(),
          'notes',
        );
        expect(File(p.join(moved, 'old.sbn2')).readAsStringSync(), 'more');
        // And the next time.
        expect(notes(isOnlyOurs: true), 'Ping Notes');
      });
    }

    test('on a computer the old one is used where it is', () {
      final note = file('Saber/a.sbn2');
      Directory(p.join(root.path, 'Ping Notes')).createSync();
      expect(notes(isOnlyOurs: false), 'Saber');
      expect(note.existsSync(), isTrue);
    });

    test('with notes in both, the new one is used and nothing moves', () {
      final before = file('Saber/a.sbn2'), now = file('Ping Notes/b.sbn2');
      for (final isOnlyOurs in [true, false]) {
        expect(notes(isOnlyOurs: isOnlyOurs), 'Ping Notes');
      }
      expect(before.existsSync() && now.existsSync(), isTrue);
    });

    test('a folder that cannot be renamed is used as it is', () {
      final note = file('Saber/a.sbn2');
      Process.runSync('chmod', ['555', root.path]);
      addTearDown(() => Process.runSync('chmod', ['755', root.path]));
      expect(notes(isOnlyOurs: true), 'Saber');
      expect(note.existsSync(), isTrue);
    }, testOn: 'linux || mac-os');
  });

  group('the settings on Linux', () {
    Directory support() => Directory(p.join(root.path, 'new.id'));
    File settings() => File(p.join(support().path, 'shared_preferences.json'));

    test('are copied once, and the old ones stay', () {
      final old = file(
        'com.adilhanney.saber/shared_preferences.json',
        '{"a":1}',
      );
      OldNames.bringSettings(support());
      expect(settings().readAsStringSync(), '{"a":1}');
      expect(old.readAsStringSync(), '{"a":1}');
      expect(support().listSync(), hasLength(1));

      settings().writeAsStringSync('{"a":2}');
      OldNames.bringSettings(support());
      expect(settings().readAsStringSync(), '{"a":2}');
    });

    test('if there are none, nothing is made', () {
      OldNames.bringSettings(support());
      expect(settings().existsSync(), isFalse);
    });
  });

  group('notebooks ending in .pin', () {
    Directory at(String path) => Directory(p.join(root.path, path));

    test('get the new extension, with everything in them', () async {
      file('A.pin/manifest.json', 'a');
      file('A.pin/local/sync.json', 'state');
      file('S/T/B (2).pin/manifest.json', 'b');
      file('C.ping/manifest.json', 'c');
      file('note.sbn2');
      file('.trash/1700000000000-D.pin/manifest.json', 'd');
      for (var i = 0; i < 2; i++) {
        await OldNames.renameNotebooks(root);
        expect(at('A.pin').existsSync(), isFalse);
        expect(
          File(p.join(root.path, 'A.ping', 'manifest.json')).readAsStringSync(),
          'a',
        );
        expect(at('A.ping/local').listSync(), hasLength(1));
        expect(at('S/T/B (2).ping').existsSync(), isTrue);
        expect(at('S/T').listSync(), hasLength(1));
        expect(at('C.ping').existsSync(), isTrue);
        expect(at('.trash/1700000000000-D.pin').existsSync(), isTrue);
      }
    });

    test('keep it if the new name is taken: nothing is lost', () async {
      final old = file('A.pin/manifest.json', 'old');
      final now = file('A.ping/manifest.json', 'now');
      await OldNames.renameNotebooks(root);
      expect(old.readAsStringSync(), 'old');
      expect(now.readAsStringSync(), 'now');
    });

    test('keep it if they cannot be renamed, and the others go on', () async {
      file('S/A.pin/manifest.json');
      file('T/B.pin/manifest.json');
      Process.runSync('chmod', ['555', at('S').path]);
      addTearDown(() => Process.runSync('chmod', ['755', at('S').path]));
      await OldNames.renameNotebooks(root);
      expect(at('S/A.pin').existsSync(), isTrue);
      expect(at('T/B.ping').existsSync(), isTrue);
    }, testOn: 'linux || mac-os');

    test('a library that is missing does no harm', () async {
      await OldNames.renameNotebooks(at('nowhere'));
      expect(at('nowhere').existsSync(), isFalse);
    });

    test('stay in the recent ones, in the same order', () {
      file('S/A.ping/manifest.json');
      file('B.pin/manifest.json');
      expect(
        OldNames.recentsAfterRename([
          '/note',
          '/S/A.pin',
          '/B.pin',
          '/gone.pin',
          '/S/A.ping',
        ], root),
        ['/note', '/S/A.ping', '/B.pin', '/gone.pin'],
      );
    });
  });

  test('on Nextcloud the folder is not the one of Saber', () {
    final remote = NextcloudRemote(
      server: Uri.parse('https://example.com'),
      user: 'u',
      password: 'p',
      client: Client(),
    );
    expect(remote.root, 'Ping Notes');
  });
}
