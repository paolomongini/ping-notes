import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';

import '../utils/conflicted_notebook.dart';

void main() {
  late Directory temp;
  late NotebookDirectory notebook;
  late File file;
  late String pdf, image, unused;

  Directory at(String name) => Directory(p.join(temp.path, name));

  /// What is in the folder of a notebook, without what stays on the device.
  Map<String, String> contents(Directory root) => {
    for (final each in root.listSync(recursive: true).whereType<File>())
      p.split(p.relative(each.path, from: root.path)).join('/'): base64Encode(
        each.readAsBytesSync(),
      ),
  };

  Archive zip() => ZipDecoder().decodeBytes(file.readAsBytesSync());

  /// Writes again [file] with what [change] makes of its entries.
  void repack(void Function(Map<String, List<int>> entries) change) {
    final entries = <String, List<int>>{
      for (final entry in zip()) entry.name: entry.readBytes()!,
    };
    change(entries);
    final archive = Archive();
    entries.forEach(
      (name, bytes) => archive.add(ArchiveFile.bytes(name, bytes)),
    );
    file.writeAsBytesSync(ZipEncoder().encodeBytes(archive));
  }

  Future<({NotebookDirectory notebook, List<String> problems})> unpack([
    String name = 'unpacked',
  ]) => PingFile.unpack(file, at(name));

  void expectNothingLeft() => expect(
    temp.listSync().where((each) => each.path.endsWith('.tmp')),
    isEmpty,
  );

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('pin_file_test_');
    file = File(p.join(temp.path, 'Fisica è.ping'));
    notebook = await NotebookDirectory.create(at('folder'), title: 'Fisica è');
    pdf = await notebook.putAsset(
      Uint8List.fromList([
        ...ascii.encode('%PDF-1.7'),
        ...List.generate(700000, (i) => i * 31 % 251),
      ]),
      'pdf',
    );
    image = await notebook.putAsset(Uint8List.fromList([1, 2, 3]), 'png');
    unused = await notebook.putAsset(Uint8List.fromList([9, 9]), 'png');
    final before = await notebook.readManifest();
    final id = before.pageIds.single;
    final page = PageData(
      id: id,
      size: PageSize.a4Portrait,
      background: PdfBackground(asset: pdf, page: 0),
      elements: [
        const MarkdownElement(
          id: 'el_a',
          layout: MarkdownLayout.free,
          source: 'Perché *no*',
          rect: PinRect(50, 50, 200),
        ),
        ImageElement(
          id: 'el_b',
          asset: image,
          rect: const PinRect(50, 90, 200, 200),
        ),
      ],
    );
    await notebook.commit(
      before.copyWith(
        pages: {
          id: PageEntry(file: await notebook.writePage(page), size: page.size),
        },
      ),
      previous: before,
    );
    for (final name in ['history/old.json.gz', 'local/sync.json']) {
      File(p.join(notebook.root.path, name))
        ..createSync(recursive: true)
        ..writeAsStringSync('secret');
    }
  });
  tearDown(() => temp.deleteSync(recursive: true));

  String onlyPage(Manifest manifest) => manifest.pages.values.single.file;

  group('there and back', () {
    test('everything the notebook uses, and nothing else', () async {
      expect((await PingFile.write(notebook, file)).problems, isEmpty);
      final back = await unpack();
      expect(back.problems, isEmpty);
      final manifest = await notebook.readManifest();
      final before = contents(notebook.root);
      expect(contents(back.notebook.root), {
        for (final name in [
          'manifest.json',
          'pages/${onlyPage(manifest)}',
          'assets/$pdf',
          'assets/$image',
        ])
          name: before[name],
      });
      expect((await PingFile.readManifest(file)).id, manifest.id);
      expect(back.notebook.assetFile(unused).existsSync(), isFalse);
      expectNothingLeft();
    });

    test('a page in doubt, with its versions and post-its', () async {
      final source = at('conflict');
      await makeConflictedNotebook(source, title: 'Conflict');
      final from = NotebookDirectory(source);
      expect((await PingFile.write(from, file)).problems, isEmpty);
      final back = await unpack();
      expect(back.problems, isEmpty);
      final manifest = await from.readManifest();
      expect(
        (await back.notebook.readManifest()).revisionHash,
        manifest.revisionHash,
      );
      for (final page in manifest.pageFiles) {
        expect(
          back.notebook.pageFile(page).readAsBytesSync(),
          from.pageFile(page).readAsBytesSync(),
        );
      }
    });

    test('a notebook of a newer Ping, as it is', () async {
      final json = jsonDecode(notebook.manifestFile.readAsStringSync()) as Json;
      json['format'] = Manifest.currentFormat + 1;
      json['unknown'] = {'a': 1};
      notebook.manifestFile.writeAsStringSync(jsonEncode(json));
      await PingFile.write(notebook, file);
      final back = await unpack();
      expect(
        back.notebook.manifestFile.readAsStringSync(),
        notebook.manifestFile.readAsStringSync(),
      );
      expect((await PingFile.readManifest(file)).isNewerFormat, isTrue);
    });
  });

  group('for who opens it as a zip', () {
    test('there are texts, PDFs and images with names', () async {
      await PingFile.write(notebook, file);
      final entries = {for (final each in zip()) each.name: each};
      expect(
        entries.keys,
        unorderedEquals([
          'README.txt',
          'Fisica è.md',
          'files/Fisica è.pdf',
          'files/Image 1.png',
          'ping/files.json',
          'ping/manifest.json',
          'ping/pages/${onlyPage(await notebook.readManifest())}',
        ]),
      );
      expect(
        entries['files/Fisica è.pdf']!.readBytes(),
        notebook.assetFile(pdf).readAsBytesSync(),
      );
      final text = utf8.decode(entries['Fisica è.md']!.readBytes()!);
      expect(text, contains('Perché *no*'));
      final links = [
        for (final match in RegExp(r'\]\(([^)]+)\)').allMatches(text))
          Uri.decodeFull(match[1]!),
      ];
      expect(links, hasLength(2));
      expect(entries.keys, containsAll(links));
    });

    test(
      'other programs can read it',
      () async {
        await PingFile.write(notebook, file);
        final result = Process.runSync('unzip', ['-t', file.path]);
        expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      },
      skip:
          Platform.isWindows ||
          Process.runSync('which', ['unzip']).exitCode != 0,
    );

    test('packed again by hand, it still opens', () async {
      await PingFile.write(notebook, file);
      repack((entries) {
        // Inside a folder, as some programs do, and with another name.
        final all = {...entries};
        entries.clear();
        all.forEach((name, bytes) => entries['Fisica/$name'] = bytes);
        entries['Fisica/files/Other.pdf'] = entries.remove(
          'Fisica/files/Fisica è.pdf',
        )!;
        entries['__MACOSX/x'] = [0];
      });
      final back = await unpack();
      expect(back.problems, isEmpty);
      expect(
        back.notebook.assetFile(pdf).readAsBytesSync(),
        notebook.assetFile(pdf).readAsBytesSync(),
      );
    });
  });

  group('something missing or damaged in the notebook', () {
    test('does not stop the rest from being written', () async {
      final page = onlyPage(await notebook.readManifest());
      notebook.assetFile(image).writeAsBytesSync([5, 5]);
      notebook.assetFile(pdf).deleteSync();
      expect(
        (await PingFile.write(notebook, file)).problems,
        unorderedEquals([image, pdf]),
      );
      final back = await unpack();
      expect(back.problems, unorderedEquals([image, pdf]));
      // A wrong content must not take the name of the right one.
      expect(back.notebook.assetsDir.listSync(), isEmpty);

      notebook.pageFile(page).deleteSync();
      expect((await PingFile.write(notebook, file)).problems, [page]);
      expect((await unpack('again')).problems, [page]);
    });

    test('a damaged page is said, and its PDF is there', () async {
      final page = onlyPage(await notebook.readManifest());
      final source = notebook.pageFile(page);
      final text = source.readAsStringSync();
      source.writeAsStringSync(text.substring(0, text.length - 5));
      expect((await PingFile.write(notebook, file)).problems, [page]);
      expect([
        for (final each in zip()) each.name,
      ], contains('files/Fisica è.pdf'));
      expect((await unpack()).problems, [page]);
    });

    test('without a manifest nothing is written', () async {
      file.writeAsStringSync('before');
      notebook.manifestFile.writeAsStringSync('{');
      await expectLater(
        PingFile.write(notebook, file),
        throwsA(isA<NotebookFormatException>()),
      );
      expect(file.readAsStringSync(), 'before');
      expectNothingLeft();
    });
  });

  test('what was there stays if the new one cannot be written', () async {
    await PingFile.write(notebook, file);
    final before = file.readAsBytesSync();
    Process.runSync('chmod', ['555', temp.path]);
    addTearDown(() => Process.runSync('chmod', ['755', temp.path]));
    await expectLater(
      PingFile.write(notebook, file),
      throwsA(isA<FileSystemException>()),
    );
    expect(file.readAsBytesSync(), before);
    Process.runSync('chmod', ['755', temp.path]);
    await PingFile.write(notebook, file);
    expectNothingLeft();
  }, testOn: 'linux || mac-os');

  test('never over a folder that is there', () async {
    await PingFile.write(notebook, file);
    final before = contents(notebook.root);
    await expectLater(
      PingFile.unpack(file, notebook.root),
      throwsArgumentError,
    );
    expect(contents(notebook.root), before);
    expectNothingLeft();
  });

  group('a damaged file', () {
    /// Refused, or opened with the damage said and the rest right.
    Future<void> expectSafe(String reason) async {
      final target = at('damaged');
      final right = contents(notebook.root);
      try {
        final back = await PingFile.unpack(file, target);
        final found = contents(target);
        for (final MapEntry(key: name, value: bytes) in found.entries) {
          expect(bytes, right[name], reason: '$name, $reason');
        }
        final manifest = await back.notebook.readManifest();
        final expected = {
          'pages/${onlyPage(manifest)}',
          'assets/$pdf',
          'assets/$image',
        };
        for (final name in expected.difference(found.keys.toSet())) {
          // The assets of a page that is not there are not known.
          expect(back.problems, isNotEmpty, reason: '$name, $reason');
        }
        target.deleteSync(recursive: true);
      } on PingFileException {
        expect(target.existsSync(), isFalse, reason: reason);
      }
      expectNothingLeft();
    }

    test('cut anywhere', () async {
      await PingFile.write(notebook, file);
      final whole = file.readAsBytesSync();
      final random = Random(1);
      final ends = [
        0,
        1,
        30,
        whole.length - 1,
        for (var i = 0; i < 25; i++) random.nextInt(whole.length),
      ];
      for (final end in ends) {
        file.writeAsBytesSync(whole.sublist(0, end));
        await expectSafe('cut at $end of ${whole.length}');
      }
    });

    test('with wrong bytes anywhere', () async {
      await PingFile.write(notebook, file);
      final whole = file.readAsBytesSync();
      final random = Random(2);
      // The PDF is most of it: also near the end, where the rest is.
      for (var i = 0; i < 120; i++) {
        final bytes = Uint8List.fromList(whole);
        final at = i.isEven
            ? random.nextInt(whole.length)
            : whole.length - 1 - random.nextInt(4000);
        bytes[at] ^= 1 << random.nextInt(8);
        file.writeAsBytesSync(bytes);
        await expectSafe('byte $at of ${whole.length}');
      }
    });

    test('that is not a notebook at all', () async {
      for (final bytes in [
        <int>[],
        utf8.encode('hello'),
        ZipEncoder().encodeBytes(Archive()..add(ArchiveFile.string('a', 'b'))),
      ]) {
        file.writeAsBytesSync(bytes);
        await expectLater(unpack(), throwsA(isA<PingFileException>()));
      }
      await expectLater(
        PingFile.unpack(File('${file.path}x'), at('unpacked')),
        throwsA(isA<FileSystemException>()),
      );
      expectNothingLeft();
    });
  });

  group('a file made to do harm', () {
    setUp(() => PingFile.write(notebook, file));

    test('cannot write outside the folder', () async {
      for (final name in ['../../evil.json', '/evil.json', r'..\evil.json']) {
        repack((entries) {
          final json =
              jsonDecode(utf8.decode(entries['ping/manifest.json']!)) as Json;
          final page = (json['pages']! as Json).values.single! as Json;
          page['file'] = name;
          entries['ping/manifest.json'] = utf8.encode(jsonEncode(json));
          entries['ping/pages/$name'] = utf8.encode('{}');
        });
        await expectLater(unpack(), throwsA(isA<PingFileException>()));
      }
      expect(
        temp.parent.listSync().where((each) => each.path.contains('evil')),
        isEmpty,
      );
      expect(at('unpacked').existsSync(), isFalse);
    });

    test('cannot give a wrong content to a name', () async {
      repack((entries) => entries['files/Image 1.png'] = [6, 6, 6]);
      final back = await unpack();
      expect(back.problems, [image]);
      expect(back.notebook.assetFile(image).existsSync(), isFalse);
    });

    test('cannot grow more than it says', () async {
      final zeros = Uint8List(40 << 20);
      repack((entries) => entries['files/Image 1.png'] = zeros);
      // Says that it is small, in both places.
      final bytes = file.readAsBytesSync();
      final data = ByteData.sublistView(bytes);
      for (var i = 0; i < bytes.length - 4; i++) {
        if (data.getUint32(i, Endian.little) == zeros.length) {
          data.setUint32(i, 3, Endian.little);
        }
      }
      file.writeAsBytesSync(bytes);
      expect((await unpack()).problems, [image]);
    });
  });

  test('a file of a newer Ping is said to be so', () async {
    await PingFile.write(notebook, file);
    repack((entries) {
      entries['ping/files.json'] = utf8.encode('{"version": 2, "files": {}}');
    });
    await expectLater(unpack(), throwsA(isA<NewerPingFileException>()));
  });

  test('the pages read back are the same for the app', () async {
    await PingFile.write(notebook, file);
    final back = (await unpack()).notebook;
    final manifest = await back.readManifest();
    final page = await back.readPage(
      manifest.pageIds.single,
      manifest.pages.values.single,
      standardElements,
    );
    expect(page.elements, hasLength(2));
  });

  test('a PDF has the name it was imported with', () async {
    final before = await notebook.readManifest();
    final json = before.toJson()
      ..['settings'] = {
        PingFile.fileNamesKey: {
          pdf: 'Lecture 3.pdf',
          image: r'..\..\LECTURE 3.png',
        },
      };
    await notebook.commit(Manifest.fromJson(json), previous: before);
    await PingFile.write(notebook, file);
    final names = [
      for (final entry in zip())
        if (entry.name.startsWith('files/')) entry.name,
    ];
    expect(names, hasLength(2));
    expect(names, contains('files/Lecture 3.pdf'));
    expect(
      names.every((name) => name.split(RegExp(r'[/\\]')).length == 2),
      isTrue,
    );
  });

  test(
    'a PDF already checked is still compared with what was written',
    () async {
      final first = await PingFile.write(notebook, file);
      expect(first.assets, {pdf, image});
      final again = await PingFile.write(notebook, file, checked: first.assets);
      expect(again.problems, isEmpty);
      expect((await unpack()).problems, isEmpty);
    },
  );

  test('a file that somebody else wrote meanwhile is left alone', () async {
    await PingFile.write(notebook, file);
    final stat = file.statSync();
    file.writeAsStringSync('something else');
    await expectLater(
      PingFile.write(
        notebook,
        file,
        replacing: (size: stat.size, modified: stat.modified),
      ),
      throwsA(isA<PingFileChangedException>()),
    );
    expect(file.readAsStringSync(), 'something else');
    expectNothingLeft();
  });

  test('an id that leads out of a folder is refused', () async {
    final before = await notebook.readManifest();
    await notebook.commit(before.copyWith(id: '../../x'), previous: before);
    await PingFile.write(notebook, file).then((_) {}, onError: (_) {});
    await expectLater(
      PingFile.readManifest(file),
      throwsA(anyOf(isA<PingFileException>(), isA<FileSystemException>())),
    );
  });
}
