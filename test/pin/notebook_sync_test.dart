import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/sync/notebook_sync.dart';
import 'package:ping_notes/pin/sync/sync_head.dart';
import 'package:ping_notes/pin/sync/sync_state.dart';

import '../utils/memory_remote.dart';

MarkdownElement text(String id, String source, {double y = 50}) =>
    MarkdownElement(
      id: id,
      layout: MarkdownLayout.free,
      source: source,
      rect: PinRect(50, y, 200),
    );

/// One device: its library, and the notebook open on it.
class Device {
  new(this.name, this.remote, Directory temp)
    : library = Directory(p.join(temp.path, name))..createSync();

  final String name;
  final MemoryRemote remote;
  final Directory library;
  final store = NotebookStore();
  late NotebookHandle handle;
  var folder = '';

  late final sync = NotebookSync(
    remote: remote,
    server: 'me',
    device: name,
    retryDelay: Duration.zero,
  );

  Future<void> create() async => open(
    await NotebookDirectory.create(
      Directory(p.join(library.path, 'Notes.ping')),
      title: 'Notes',
    ),
  );
  Future<void> open(NotebookDirectory directory) async {
    handle = await store.open(directory.root);
    await handle.session.saver.idle;
  }

  Future<void> reopen() async {
    final root = handle.session.directory.root;
    await handle.close();
    await open(NotebookDirectory(root));
  }

  String get page => handle.notebook.outline.pageIds.first;

  Future<void> add(PinElement element, {String? on}) async {
    await handle.notebook.page(on ?? page);
    handle.notebook.addElements(on ?? page, [element]);
  }

  Future<void> write(String id, String source) async {
    final now = await handle.notebook.page(page);
    final element =
        now.elements.firstWhere((e) => e.id == id) as MarkdownElement;
    handle.notebook.updateElements(page, [element.copyWith(source: source)]);
  }

  Future<Exchanged> exchange() async {
    final done = await sync.exchange(handle.session, folder: folder);
    folder = done.folder;
    return done;
  }

  Future<Map<String, String>> texts([String? on]) async => {
    for (final element in (await handle.notebook.page(on ?? page)).elements)
      if (element is MarkdownElement) element.id: element.source,
  };
}

void main() {
  late Directory temp;
  late MemoryRemote remote;
  late Device ipad, linux;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('pin_sync_test_');
    remote = MemoryRemote();
    ipad = Device('iPad', remote, temp);
    linux = Device('Linux', remote, temp);
    await ipad.create();
    await ipad.add(text('el_a', 'one'));
  });
  tearDown(() async {
    remote
      ..failAt = null
      ..before = null;
    await ipad.handle.close();
    try {
      await linux.handle.close();
    } on Object {
      // Not every test opens it.
    }
    temp.deleteSync(recursive: true);
  });

  String id() => ipad.handle.notebook.outline.id;

  /// The notebook on both devices.
  Future<void> share() async {
    await ipad.exchange();
    await linux.open((await linux.sync.fetch(id(), linux.library))!);
  }

  test('sent, made on another device, and nothing more to do', () async {
    final image = await ipad.handle.session.directory.putAsset(
      Uint8List.fromList([1, 2, 3]),
      'png',
    );
    await ipad.add(
      ImageElement(id: 'el_i', asset: image, rect: const PinRect(0, 0, 10, 10)),
    );
    ipad.folder = 'School/Maths';
    expect((await ipad.exchange()).sent, isTrue);
    expect((await ipad.sync.ids()).keys, [id()]);
    final made = (await linux.sync.fetch(id(), linux.library))!;
    expect(
      p.equals(
        made.root.path,
        p.join(linux.library.path, 'School', 'Maths', 'Notes.ping'),
      ),
      isTrue,
    );
    await linux.open(made);
    linux.folder = 'School/Maths';
    expect(await linux.texts(), {'el_a': 'one'});
    expect(made.assetFile(image).readAsBytesSync(), [1, 2, 3]);
    for (final device in [ipad, linux]) {
      final before = remote.requests;
      final done = await device.exchange();
      expect(done.sent || done.received, isFalse);
      expect(remote.requests, before + 1, reason: 'one small request');
    }
  });

  test('only what changed travels', () async {
    await share();
    final written = <String>[];
    remote.before = (request) async {
      if (request.startsWith('write')) written.add(request);
    };
    await linux.add(text('el_b', 'two'));
    await linux.exchange();
    expect(written, hasLength(1));
    final done = await ipad.exchange();
    expect((done.sent, done.received), (false, true));
    expect(await ipad.texts(), {'el_a': 'one', 'el_b': 'two'});
    // It is on disk, not only on the screen.
    await ipad.reopen();
    expect(await ipad.texts(), {'el_a': 'one', 'el_b': 'two'});
  });

  test('both wrote: merged, and the same on both', () async {
    await share();
    await ipad.add(text('el_i', 'from the iPad', y: 100));
    await linux.add(text('el_l', 'from Linux', y: 200));
    await ipad.exchange();
    final done = await linux.exchange();
    expect((done.sent, done.received), (true, true));
    await ipad.exchange();
    expect(await ipad.texts(), await linux.texts());
    expect((await ipad.texts()).keys, {'el_a', 'el_i', 'el_l'});
    expect(ipad.handle.notebook.outline.conflicts, isEmpty);
    expect(
      sameContent(
        ipad.handle.session.saver.committed,
        linux.handle.session.saver.committed,
      ),
      isTrue,
    );
  });

  test('the same line: in doubt on both, solved on one', () async {
    await share();
    await ipad.write('el_a', 'from the iPad');
    await linux.write('el_a', 'from Linux');
    await ipad.exchange();
    await linux.exchange();
    await ipad.exchange();
    for (final device in [ipad, linux]) {
      final outline = device.handle.notebook.outline;
      expect(outline.conflicts.keys, [device.page]);
      // Both versions can be read, also where they were not written.
      for (final id in device.handle.session.versions.beside(device.page)) {
        await device.handle.notebook.page(id);
      }
    }
    linux.handle.notebook.resolveConflict(linux.page);
    await linux.exchange();
    await ipad.exchange();
    expect(ipad.handle.notebook.outline.conflicts, isEmpty);
  });

  test('somebody is faster while sending', () async {
    await share();
    await ipad.add(text('el_i', 'iPad', y: 100));
    await linux.add(text('el_l', 'Linux', y: 200));
    var once = true;
    remote.before = (request) async {
      if (!request.startsWith('replace') || !once) return;
      once = false;
      await linux.exchange();
    };
    await ipad.exchange();
    remote.before = null;
    await linux.exchange();
    expect((await ipad.texts()).keys, {'el_a', 'el_i', 'el_l'});
    expect(await ipad.texts(), await linux.texts());
  });

  test('the server takes two at the same moment: nothing is lost', () async {
    await share();
    for (var round = 0; round < 3; round++) {
      final old = {...await linux.texts()}.keys.last;
      await linux.add(text('el_l$round', 'Linux', y: 200));
      if (round == 2) {
        // A deletion that is lost on the way is done all the same.
        linux.handle.notebook.removeElements(linux.page, {old});
      }
      await ipad.add(text('el_i$round', 'iPad', y: 100));
      var once = true;
      remote.before = (request) async {
        if (!request.startsWith('replace') || !once) return;
        once = false;
        await linux.exchange();
        remote.careless = true;
      };
      await ipad.exchange();
      remote.before = null;
      // Linux thinks that what it wrote is there, and it is not.
      await linux.exchange();
      await ipad.exchange();
      expect(await ipad.texts(), await linux.texts());
      expect(
        (await ipad.texts()).keys,
        containsAll(['el_l$round', 'el_i$round']),
      );
      if (round == 2) expect((await ipad.texts()).keys, isNot(contains(old)));
    }
    expect(ipad.handle.notebook.outline.conflicts, isEmpty);
  });

  test('away for longer than the list of heads', () {
    SyncHead head(int generation, List<String> parents) => SyncHead(
      id: 'h$generation',
      parents: parents,
      generation: generation,
      manifest: ipad.handle.session.saver.committed,
      device: 'x',
      time: DateTime.utc(2027),
    );
    final now = head(900, [for (var i = 899; i >= 400; i--) 'h$i']);
    expect(now.comesFrom(head(450, const [])), isTrue);
    expect(now.comesFrom(head(3, const [])), isTrue);
    final other = SyncHead(
      id: 'lost',
      generation: 899,
      manifest: now.manifest,
      device: 'x',
      time: now.time,
    );
    expect(now.comesFrom(other), isFalse);
  });

  test('written here while receiving: nothing is lost', () async {
    await share();
    await linux.add(text('el_l', 'Linux', y: 200));
    await linux.exchange();
    var once = true;
    remote.before = (request) async {
      if (!request.contains('/pages/') || !once) return;
      once = false;
      await ipad.add(text('el_i', 'meanwhile', y: 100));
    };
    await ipad.exchange();
    expect((await ipad.texts()).keys, {'el_a', 'el_i', 'el_l'});
    await linux.exchange();
    expect(await linux.texts(), await ipad.texts());
  });

  test('not while the pen is down', () async {
    await share();
    await linux.add(text('el_l', 'Linux', y: 200));
    await linux.exchange();
    final done = await ipad.sync.exchange(
      ipad.handle.session,
      canApply: () => false,
    );
    expect((done.sent, done.received), (false, false));
    expect((await ipad.texts()).keys, {'el_a'});
    await ipad.exchange();
    expect((await ipad.texts()).keys, {'el_a', 'el_l'});
  });

  test('undo after receiving takes back only what was done here', () async {
    await share();
    await ipad.add(text('el_i', 'iPad', y: 100));
    await linux.add(text('el_l', 'Linux', y: 200));
    await linux.exchange();
    await ipad.exchange();
    ipad.handle.notebook.undo();
    expect((await ipad.texts()).keys, {'el_a', 'el_l'});
  });

  test('stopped at any request, then tried again', () async {
    await share();
    for (final failAfter in [false, true]) {
      for (var at = 0; at < 14; at++) {
        final key = '${failAfter ? 'x' : 'y'}$at';
        await ipad.add(text('el_i$key', 'i', y: 100));
        await linux.add(text('el_l$key', 'l', y: 200));
        await linux.exchange();
        remote
          ..failAt = remote.requests + at
          ..failAfter = failAfter;
        try {
          await ipad.exchange();
        } on SocketException {
          // No network.
        }
        remote.failAt = null;
        // Whatever head there is, all it names is there.
        final probe = Directory(p.join(temp.path, 'probe'))..createSync();
        expect(await linux.sync.fetch(id(), probe), isNotNull);
        probe.deleteSync(recursive: true);
        await ipad.reopen();
        await ipad.exchange();
        await linux.exchange();
        expect(await ipad.texts(), await linux.texts());
        expect(
          (await ipad.texts()).keys,
          containsAll(['el_i$key', 'el_l$key']),
        );
      }
    }
  });

  test('random changes on two devices: the same in the end', () async {
    for (var seed = 0; seed < 12; seed++) {
      final random = Random(seed);
      final here = Directory(p.join(temp.path, 'r$seed'))..createSync();
      final server = MemoryRemote();
      final a = Device('A', server, here), b = Device('B', server, here);
      await a.create();
      await a.exchange();
      await b.open(
        (await b.sync.fetch(a.handle.notebook.outline.id, b.library))!,
      );
      final added = <String>{}, removed = <String>{};
      for (var step = 0; step < 25; step++) {
        final device = random.nextBool() ? a : b;
        final notebook = device.handle.notebook;
        final ids = notebook.outline.pageIds.toList();
        final on = ids[random.nextInt(ids.length)];
        final now = await notebook.page(on);
        switch (random.nextInt(6)) {
          case 0 || 1:
            final key = 'el_$step';
            added.add(key);
            await device.add(text(key, key), on: on);
          case 2 when now.elements.isNotEmpty:
            final element = now.elements[random.nextInt(now.elements.length)];
            removed.add(element.id);
            notebook.removeElements(on, {element.id});
          case 3:
            final first = notebook.outline.positionOfPage(ids.first)!;
            notebook.insertPages([
              PageData(id: 'pg_$seed-$step', size: PageSize.a4Portrait),
            ], Position(first.chapterId, random.nextInt(ids.length + 1)));
          default:
            await device.exchange();
        }
      }
      await a.exchange();
      await b.exchange();
      await a.exchange();
      Future<List<Object>> content(Device device) async => [
        for (final id in device.handle.notebook.outline.pageIds)
          (await device.handle.notebook.page(id)).fileName,
      ];
      expect(await content(a), await content(b), reason: 'seed $seed');
      final left = {
        for (final id in a.handle.notebook.outline.pageIds)
          for (final e in a.handle.notebook.loadedPage(id)!.elements) e.id,
      };
      expect(left, containsAll(added.difference(removed)), reason: '$seed');
      await a.handle.close();
      await b.handle.close();
    }
  });

  test('moved to another folder on one device', () async {
    await share();
    linux.folder = 'School';
    await linux.exchange();
    expect((await ipad.exchange()).folder, 'School');
    expect((await ipad.exchange()).sent, isFalse);
  });

  test('the cleanup leaves what the next merge starts from', () async {
    await share();
    final base = (await ipad.texts())['el_a'];
    expect(base, 'one');
    await ipad.write('el_a', 'from the iPad');
    await ipad.handle.flush();
    await ipad.handle.session.saver.tidy();
    await linux.add(text('el_l', 'Linux', y: 200));
    await linux.exchange();
    await ipad.exchange();
    // Without it "one" and "from the iPad" would be in doubt.
    expect(ipad.handle.notebook.outline.conflicts, isEmpty);
    expect(await ipad.texts(), {'el_a': 'from the iPad', 'el_l': 'Linux'});
  });

  test('without the sync state nothing is deleted', () async {
    await share();
    await linux.add(text('el_l', 'Linux', y: 200));
    await linux.exchange();
    await ipad.add(text('el_i', 'iPad', y: 100));
    SyncState.fileIn(ipad.handle.session.directory.root).writeAsStringSync('{');
    await ipad.exchange();
    expect((await ipad.texts()).keys, {'el_a', 'el_i', 'el_l'});
  });

  group('a server with something wrong:', () {
    Future<void> leavesAll(Matcher error) async {
      final before = {...remote.files};
      await ipad.add(text('el_i', 'iPad', y: 100));
      await expectLater(ipad.exchange(), throwsA(error));
      expect(remote.files, before);
      expect((await ipad.texts()).keys, containsAll(['el_a', 'el_i']));
    }

    String head() => 'notebooks/${id()}/head.json';
    void changeHead(void Function(Json json) change) {
      final json = jsonDecode(utf8.decode(remote.files[head()]!.$1)) as Json;
      change(json);
      remote.files[head()] = (utf8.encode(jsonEncode(json)), 999);
    }

    test('a head that cannot be read', () async {
      await ipad.exchange();
      remote.files[head()] = ([1, 2, 3], 999);
      await leavesAll(isA<RemoteDamagedException>());
    });

    test('a newer Ping', () async {
      await ipad.exchange();
      changeHead((json) => (json['manifest']! as Json)['format'] = 99);
      await leavesAll(isA<NewerRemoteException>());
    });

    test('names that lead out of the notebook', () async {
      await ipad.exchange();
      changeHead((json) {
        final pages = (json['manifest']! as Json)['pages']! as Json;
        (pages.values.first! as Json)['file'] = '../../outside.json';
      });
      await leavesAll(isA<RemoteDamagedException>());
      expect(SyncHead.isSafeName('..'), isFalse);
      expect(SyncHead.isSafeName('a/b'), isFalse);
      expect(SyncHead.isSafeName(r'a\b'), isFalse);
    });

    test('a damaged page is not taken in', () async {
      await share();
      await linux.add(text('el_l', 'Linux', y: 200));
      await linux.exchange();
      final file = linux.handle.session.saver.committed.pages.values.first.file;
      remote.files['notebooks/${id()}/pages/$file.gz'] = (
        gzip.encode([1, 2]),
        999,
      );
      await leavesAll(isA<RemoteDamagedException>());
    });

    test('a page it lost is sent again', () async {
      await ipad.exchange();
      remote.files.removeWhere((path, _) => path.contains('/pages/'));
      await ipad.handle.notebook.page(ipad.page);
      ipad.handle.notebook.rename('Other');
      await ipad.exchange();
      expect(await linux.sync.fetch(id(), linux.library), isNotNull);
    });
  });
}
