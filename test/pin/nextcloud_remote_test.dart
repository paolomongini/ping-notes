// Against a server made here. Also against a real one, if it is given:
//   PING_NEXTCLOUD=http://user:password@127.0.0.1:8099 \
//     ./dev.sh test test/pin/nextcloud_remote_test.dart
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/sync/nextcloud_remote.dart';
import 'package:ping_notes/pin/sync/notebook_sync.dart';
import 'package:ping_notes/pin/sync/remote_store.dart';

import '../utils/fake_nextcloud.dart';

void main() {
  final real = Platform.environment['PING_NEXTCLOUD'];
  late NextcloudRemote remote;
  late IOClient client;

  void sharedTests() {
    test('files, folders and names', () async {
      expect(await remote.list('notebooks/a/pages'), isEmpty);
      expect(await remote.read('notebooks/a/pages/one.gz'), isNull);
      await remote.write('notebooks/a/pages/one.gz', [0, 1, 255]);
      await remote.write('notebooks/a/pages/one.gz', [0, 1, 255]);
      await remote.write('notebooks/b/head.json', [1]);
      expect((await remote.list('notebooks/a/pages')).keys, ['one.gz']);
      final before = await remote.list('notebooks');
      expect(before.keys.toSet(), {'a', 'b'});
      await remote.write('notebooks/a/pages/two.gz', [3]);
      final after = await remote.list('notebooks');
      expect(after['a'], isNot(before['a']));
      expect(after['b'], before['b']);
      await remote.delete('notebooks/b');
      await remote.delete('notebooks/b');
      expect((await remote.list('notebooks')).keys, ['a']);
      await remote.write('notebooks/b/head.json', [1]);
      final found = await remote.read('notebooks/a/pages/one.gz');
      expect(found!.bytes, [0, 1, 255]);
    });

    test('replaced only if it is the one seen', () async {
      const path = 'notebooks/a/head.json';
      final first = await remote.replace(path, [1], tag: null);
      expect((await remote.read(path))!.tag, first);
      await expectLater(
        remote.replace(path, [9], tag: null),
        throwsA(isA<RemoteChangedException>()),
      );
      final second = await remote.replace(path, [2, 2], tag: first);
      expect(second, isNot(first));
      await expectLater(
        remote.replace(path, [9], tag: first),
        throwsA(isA<RemoteChangedException>()),
      );
      expect((await remote.read(path))!.bytes, [2, 2]);
    });

    test('two devices at the same moment: nothing is lost', () async {
      final temp = Directory.systemTemp.createTempSync('pin_nextcloud_');
      addTearDown(() => temp.deleteSync(recursive: true));
      NotebookSync sync(String device) =>
          NotebookSync(remote: remote, server: 'me', device: device);
      final a = sync('a'), b = sync('b');
      final store = NotebookStore();
      final made = await NotebookDirectory.create(
        Directory(p.join(temp.path, 'Notes.ping')),
        title: 'Notes',
      );
      final here = await store.open(made.root);
      await a.exchange(here.session);
      final there = await store.open(
        (await b.fetch(
          here.notebook.outline.id,
          Directory(p.join(temp.path, 'b')),
        ))!.root,
      );
      final page = here.notebook.outline.pageIds.first;
      await here.notebook.page(page);
      await there.notebook.page(page);
      MarkdownElement text(String id) => MarkdownElement(
        id: id,
        layout: MarkdownLayout.free,
        source: id,
        rect: const PinRect(0, 0, 100),
      );
      final wrote = <String>{};
      for (var round = 0; round < 8; round++) {
        here.notebook.addElements(page, [text('a$round')]);
        there.notebook.addElements(page, [text('b$round')]);
        wrote.addAll(['a$round', 'b$round']);
        await Future.wait([
          a.exchange(here.session),
          Future<void>.delayed(Duration(milliseconds: round * 10))
              .then((_) => b.exchange(there.session)),
        ]);
      }
      await a.exchange(here.session);
      await b.exchange(there.session);
      await a.exchange(here.session);
      for (final handle in [here, there]) {
        expect({
          for (final e in handle.notebook.loadedPage(page)!.elements) e.id,
        }, wrote);
      }
      await here.close();
      await there.close();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a notebook goes and comes', () async {
      final temp = Directory.systemTemp.createTempSync('pin_nextcloud_');
      addTearDown(() => temp.deleteSync(recursive: true));
      NotebookSync sync(String device) =>
          NotebookSync(remote: remote, server: 'me', device: device);
      final store = NotebookStore();
      final made = await NotebookDirectory.create(
        Directory(p.join(temp.path, 'Notes.ping')),
        title: 'Notes',
      );
      final here = await store.open(made.root);
      await sync('a').exchange(here.session);
      final there = await store.open(
        (await sync('b').fetch(
          here.notebook.outline.id,
          Directory(p.join(temp.path, 'b')),
        ))!.root,
      );
      here.notebook.rename('From a');
      await sync('a').exchange(here.session);
      await sync('b').exchange(there.session);
      expect(there.notebook.outline.title, 'From a');
      await here.close();
      await there.close();
    });
  }

  group('made here:', () {
    late FakeNextcloud server;
    setUp(() async {
      HttpOverrides.global = null;
      server = await FakeNextcloud.start();
      client = IOClient(HttpClient());
      remote = NextcloudRemote(
        server: Uri.parse(server.url),
        user: 'me',
        password: 'secret',
        client: client,
      );
    });
    tearDown(() async {
      client.close();
      await server.stop();
    });
    sharedTests();

    test('many at the same moment: one wins', () async {
      const path = 'notebooks/a/head.json';
      final tag = await remote.replace(path, [0], tag: null);
      final done = await Future.wait([
        for (var i = 1; i <= 6; i++)
          remote
              .replace(path, [i], tag: tag)
              .then<int?>((_) => i, onError: (_) => null),
      ]);
      final winners = done.nonNulls.toList();
      expect(winners, hasLength(1));
      expect((await remote.read(path))!.bytes, winners);
    });

    test('a busy server is asked again', () async {
      server.busyFor = 3;
      await remote.write('notebooks/a/pages/one.gz', [1]);
      expect((await remote.read('notebooks/a/pages/one.gz'))!.bytes, [1]);
    });

    test('many files at once in a new folder: it is made once', () async {
      // Without waiting: a locked folder would be refused.
      remote = NextcloudRemote(
        server: Uri.parse(server.url),
        user: 'me',
        password: 'secret',
        client: client,
        busyDelay: Duration.zero,
      );
      await Future.wait([
        for (var i = 0; i < 8; i++)
          remote.write('notebooks/new/pages/$i.gz', [i]),
      ]);
      expect(await remote.list('notebooks/new/pages'), hasLength(8));
      expect(server.locked, 0);
    });

    test('a server that refuses says why', () async {
      server.refuses = 401;
      await expectLater(
        remote.read('x'),
        throwsA(
          isA<RemoteRefusedException>().having((e) => e.isLoggedOut, '', true),
        ),
      );
      server.refuses = 507;
      await expectLater(
        remote.write('a/x', [1]),
        throwsA(isA<RemoteRefusedException>()),
      );
    });
  });

  group('a real Nextcloud:', () {
    setUp(() {
      HttpOverrides.global = null;
      final uri = Uri.parse(real!);
      final [user, password] = uri.userInfo.split(':');
      client = IOClient(HttpClient());
      remote = NextcloudRemote(
        server: uri.replace(userInfo: ''),
        user: user,
        password: password,
        client: client,
        // Never the folder of the app.
        root: 'Ping test ${Random().nextInt(1 << 32)}',
      );
    });
    tearDown(() => client.close());
    sharedTests();
  }, skip: real == null ? 'No server given' : false);
}
