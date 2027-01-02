import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/manifest_repair.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';

const _a6 = PageSize(297.6, 419.5);

PageData _page(String id, [PageSize size = _a6]) => PageData(
  id: id,
  size: size,
  elements: [
    MarkdownElement(
      id: 'el_$id',
      layout: MarkdownLayout.flow,
      source: 'testo di $id',
    ),
  ],
);

Manifest _manifest(
  List<String> listed,
  Map<String, List<Attachment>> attachments, {
  List<String> entries = const [],
}) => Manifest(
  id: 'nb',
  title: 'x',
  chapters: [
    Chapter(
      id: 'ch',
      title: 'x',
      items: [for (final id in listed) PageRef(id)],
    ),
  ],
  pages: {
    for (final id in {...listed, ...entries}) id: PageEntry(file: '$id.json'),
  },
  attachments: attachments,
);

void main() {
  late Directory temp, root;

  /// pg_1 with sheets a (which has its own, b) and c, then pg_2.
  Future<void> build(OpenNotebook notebook) async {
    final first = notebook.outline.pageIds.first;
    notebook
      ..addSheet(first, SheetSide.right, _page('pg_a'))
      // On the side of its mother, whatever is asked.
      ..addSheet('pg_a', SheetSide.left, _page('pg_b'))
      ..addSheet(first, SheetSide.left, _page('pg_c'))
      ..insertPages([
        _page('pg_2', PageSize.a4Portrait),
      ], Position(notebook.outline.chapters.first.id));
  }

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('pin_attach_test_');
    root = Directory(p.join(temp.path, 'Analisi.ping'));
    await NotebookDirectory.create(root, title: 'Analisi');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  Future<Json> snapshot(OpenNotebook notebook) async => {
    'outline': notebook.outline.toJson(),
    'pages': {
      for (final id in notebook.outline.allPageIds)
        id: (await notebook.page(id)).toJson(),
    },
  };

  File manifestFile() => File(p.join(root.path, 'manifest.json'));
  Json manifestJson() => jsonDecode(manifestFile().readAsStringSync()) as Json;

  test('sheets are saved and read back, with what is on them', () async {
    var handle = await NotebookStore().open(root);
    await build(handle.notebook);
    final outline = handle.notebook.outline;
    final first = outline.pageIds.first;
    expect(outline.pageIds, [first, 'pg_2'], reason: 'sheets have no number');
    expect(outline.allPageIds, {first, 'pg_a', 'pg_b', 'pg_c', 'pg_2'});
    expect(outline.sheetsOf('pg_a', SheetSide.right).single.pageId, 'pg_b');
    final before = await snapshot(handle.notebook);
    await handle.close();

    // Twice: opening cleans up unused files, and must not take these.
    for (var i = 0; i < 2; i++) {
      handle = await NotebookStore().open(root);
      expect(await snapshot(handle.notebook), before);
      handle.notebook.rename('Analisi'); // saves the manifest again
      await handle.close();
    }
  });

  test('a change on a sheet alone is saved', () async {
    var handle = await NotebookStore().open(root);
    await build(handle.notebook);
    await handle.close();
    handle = await NotebookStore().open(root);
    await handle.notebook.page('pg_b');
    handle.notebook.updatePage(
      'pg_b',
      (page) => page.copyWith(size: const PageSize(200, 100)),
    );
    await handle.close();
    handle = await NotebookStore().open(root);
    expect(handle.notebook.pageSize('pg_b'), const PageSize(200, 100));
    expect((await handle.notebook.page('pg_b')).elements, hasLength(1));
    await handle.close();
  });

  test(
    'a notebook of format 1 opens and is saved as the current one',
    () async {
      final old = manifestJson()
        ..['format'] = 1
        ..remove('attachments');
      manifestFile().writeAsStringSync(jsonEncode(old));
      final handle = await NotebookStore().open(root);
      expect(handle.notebook.readOnly, isFalse);
      expect(handle.notebook.outline.attachments, isEmpty);
      await build(handle.notebook);
      await handle.close();
      expect(manifestJson()['format'], Manifest.currentFormat);
      expect((manifestJson()['pages']! as Json).keys, hasLength(5));
    },
  );

  test('unreadable attachments never lose the pages', () async {
    final handle = await NotebookStore().open(root);
    await build(handle.notebook);
    await handle.close();
    final good = manifestJson();
    final all = (good['pages']! as Json).keys.toSet();
    for (final bad in <Object?>[
      null,
      7,
      [],
      {'pg_2': 'x'},
      {
        'pg_2': [
          null,
          {'kind': 'sheet'},
          {'page': 'pg_a'},
          {'page': 'pg_b', 'kind': 'sheet', 'side': 12},
        ],
      },
    ]) {
      manifestFile().writeAsStringSync(
        jsonEncode({...good, 'attachments': bad}),
      );
      final handle = await NotebookStore().open(root);
      expect(handle.notebook.outline.allPageIds, all, reason: '$bad');
      for (final id in all) {
        await handle.notebook.page(id);
      }
      await handle.close();
    }
  });

  test('a kind from a newer Pin is kept as it is', () {
    const json = {
      'page': 'pg_a',
      'kind': 'balloon',
      'side': 'up',
      'x': [1, 2],
    };
    expect(Attachment.tryParse(json)!.toJson(), json);
    const sheet = {'page': 'pg_a', 'kind': 'sheet', 'side': 'left', 'new': 1};
    expect(Attachment.tryParse(sheet)!.toJson(), sheet);
  });

  test('a post-it is saved as it is, and bad values never lose it', () {
    const json = {
      'page': 'pg_a',
      'kind': 'postit',
      'x': 320.5,
      'y': 140.0,
      'stick': 'left',
      'opacity': 0.85,
      'new': 1,
    };
    final note = Attachment.tryParse(json)!;
    expect(note.toJson(), json);
    expect(note.isPostIt, isTrue);
    expect(note.copyWith(stick: note.stick.next).toJson(), {
      ...json,
      'stick': 'top',
    });
    for (final bad in <Object?>[null, 'x', [], double.nan, double.infinity]) {
      final read = Attachment.tryParse({
        'page': 'pg_a',
        'kind': 'postit',
        for (final key in ['x', 'y', 'stick', 'opacity']) key: bad,
      })!;
      expect(read.pageId, 'pg_a');
      expect((read.x, read.y, read.opacity), (0, 0, 1));
      expect(read.stick, StickSide.top);
    }
    // Never so transparent that it cannot be found.
    expect(Attachment.tryParse({...json, 'opacity': -3})!.opacity, 0.1);
    expect(Attachment.tryParse({...json, 'opacity': 9})!.opacity, 1);
  });

  group('commands', () {
    /// [command] can be undone and redone exactly, contents included.
    Future<void> undoable(
      Future<void> Function(OpenNotebook notebook) command,
      void Function(OpenNotebook notebook) check, {
      void Function(OpenNotebook notebook)? prepare,
      int steps = 1,
    }) async {
      final handle = await NotebookStore().open(root);
      final notebook = handle.notebook;
      await build(notebook);
      prepare?.call(notebook);
      final before = await snapshot(notebook);
      await command(notebook);
      check(notebook);
      final after = await snapshot(notebook);
      for (var i = 0; i < steps; i++) {
        notebook.undo();
      }
      expect(await snapshot(notebook), before);
      for (var i = 0; i < steps; i++) {
        notebook.redo();
      }
      expect(await snapshot(notebook), after);
      await handle.close();
      final again = await NotebookStore().open(root);
      expect(await snapshot(again.notebook), after);
      await again.close();
    }

    test('deleting a page deletes its sheets', () async {
      await undoable((n) => n.deletePages({n.outline.pageIds.first}), (n) {
        expect(n.outline.allPageIds, {'pg_2'});
        expect(n.outline.attachments, isEmpty);
      });
    });

    test('deleting a sheet deletes only it and its own', () async {
      await undoable((n) => n.deletePages({'pg_a'}), (n) {
        expect(n.outline.allPageIds, isNot(contains('pg_b')));
        expect(n.outline.allPageIds, contains('pg_c'));
        expect(n.outline.pageIds, hasLength(2));
      });
    });

    /// Two post-its on the first page, n_1 below n_2.
    void stick(OpenNotebook notebook) {
      final first = notebook.outline.pageIds.first;
      notebook
        ..addPostIt(first, _page('n_1'), x: 10, y: 20, opacity: 0.5)
        ..addPostIt(first, _page('n_2'), x: 30, y: 40);
    }

    /// One on n_1, and one on the sheet pg_a.
    void stickMore(OpenNotebook notebook) {
      stick(notebook);
      notebook
        ..addPostIt('n_1', _page('n_3'), x: -15, y: 25)
        ..addPostIt('pg_a', _page('n_4'), x: 5, y: 6);
    }

    List<Attachment> notes(OpenNotebook notebook, [String? mother]) => [
      for (final child
          in notebook.outline.attachments[mother ??
                  notebook.outline.pageIds.first] ??
              const <Attachment>[])
        if (child.isPostIt) child,
    ];

    test('post-its: in front of the others, and undone', () async {
      final handle = await NotebookStore().open(root);
      final notebook = handle.notebook;
      await build(notebook);
      stick(notebook);
      expect(notes(notebook).map((n) => n.pageId), ['n_1', 'n_2']);
      expect(notebook.outline.pageIds, hasLength(2), reason: 'no number');
      final first = notebook.outline.pageIds.first;
      expect(
        [for (final p in notebook.outline.readingOrder) (p.pageId, p.number)],
        [
          (first, 1),
          ('n_1', 1),
          ('n_2', 1),
          ('pg_a', 1),
          ('pg_b', 1),
          ('pg_c', 1),
          ('pg_2', 2),
        ],
      );
      notebook.undo();
      expect(notes(notebook).single.pageId, 'n_1');
      await handle.close();
    });

    test('a post-it is moved, turned and brought to the front', () async {
      await undoable(
        (n) async {
          stick(n);
          n.history.seal();
        },
        (n) => expect(notes(n), hasLength(2)),
        steps: 2,
      );
      final handle = await NotebookStore().open(root);
      final notebook = handle.notebook;
      final before = notebook.outline.toJson();
      notebook.updateAttachment(
        'n_1',
        (a) => a.copyWith(x: 99, stick: a.stick.next),
        toFront: true,
      );
      expect(notes(notebook).map((n) => n.pageId), ['n_2', 'n_1']);
      final moved = notes(notebook).last;
      expect((moved.x, moved.y, moved.stick), (99, 20, StickSide.right));
      expect(moved.opacity, 0.5);
      expect(
        notebook.outline.attachments.values.expand((a) => a),
        hasLength(5),
        reason: 'the sheets stay',
      );
      notebook.undo();
      expect(notebook.outline.toJson(), before);
      expect(
        () => notebook.updateAttachment('pg_2', (a) => a),
        throwsArgumentError,
      );
      await handle.close();
    });

    test('post-its are deleted and copied with their page', () async {
      await undoable(
        (n) async {
          await n.duplicatePages({n.outline.pageIds.first}, standardElements);
        },
        (n) {
          final copy = notes(n, n.outline.pageIds.elementAt(1));
          expect(copy.map((a) => (a.x, a.y, a.opacity)), [
            (10, 20, 0.5),
            (30, 40, 1),
          ]);
          expect(copy.map((a) => a.pageId), isNot(contains('n_1')));
        },
        prepare: stick,
      );
    });

    test(
      'post-its on post-its and sheets are saved, copied, deleted',
      () async {
        await undoable(
          (n) => n.duplicatePages({n.outline.pageIds.first}, standardElements),
          (n) {
            expect([for (final p in n.outline.readingOrder) p.pageId].take(7), [
              n.outline.pageIds.first,
              'n_1',
              'n_3',
              'n_2',
              'pg_a',
              'n_4',
              'pg_b',
            ]);
            final copy = notes(n, n.outline.pageIds.elementAt(1));
            final nested = notes(n, copy.first.pageId).single;
            expect((nested.x, nested.y), (-15, 25));
            expect(nested.pageId, isNot('n_3'));
          },
          prepare: stickMore,
        );
        final handle = await NotebookStore().open(root);
        await handle.notebook.deletePages({'n_1', 'pg_a'});
        final left = handle.notebook.outline.allPageIds;
        expect(left, isNot(contains('n_3')));
        expect(left, isNot(contains('n_4')));
        expect(left, contains('n_2'));
        await handle.close();
      },
    );

    test('a post-it goes to another page, with what is on it', () async {
      await undoable(
        (n) async =>
            n.updateAttachment('n_1', (a) => a.copyWith(x: -8), to: 'pg_a'),
        (n) {
          expect(notes(n).map((a) => a.pageId), ['n_2']);
          expect(notes(n, 'pg_a').map((a) => a.pageId), ['n_4', 'n_1']);
          expect(notes(n, 'pg_a').last.x, -8);
          expect(notes(n, 'n_1').single.pageId, 'n_3');
          for (final bad in ['n_1', 'n_3', 'ghost']) {
            expect(
              () => n.updateAttachment('n_1', (a) => a, to: bad),
              throwsArgumentError,
            );
          }
        },
        prepare: stickMore,
      );
    });

    test('deleting a page deletes its post-its', () async {
      await undoable(
        (n) => n.deletePages({n.outline.pageIds.first}),
        (n) => expect(n.outline.allPageIds, {'pg_2'}),
        prepare: stick,
      );
    });

    test('duplicating a page copies its sheets with new ids', () async {
      await undoable(
        (n) => n.duplicatePages({n.outline.pageIds.first}, standardElements),
        (n) {
          final copy = n.outline.pageIds.elementAt(1);
          expect(n.outline.allPageIds, hasLength(9));
          final sheet = n.outline.sheetsOf(copy, SheetSide.right).single.pageId;
          expect(sheet, isNot('pg_a'));
          expect(n.outline.sheetsOf(sheet, SheetSide.right), hasLength(1));
          expect(n.outline.sheetsOf(copy, SheetSide.left), hasLength(1));
        },
      );
    });

    test('moving a page takes its sheets along', () async {
      await undoable(
        (n) async => n.movePages([
          n.outline.pageIds.first,
        ], Position(n.outline.chapters.first.id)),
        (n) => expect(
          n.outline.sheetsOf(n.outline.pageIds.last, SheetSide.right),
          hasLength(1),
        ),
      );
    });

    test('a sheet is not moved among the numbered pages', () async {
      final handle = await NotebookStore().open(root);
      await build(handle.notebook);
      expect(
        () => handle.notebook.movePages([
          'pg_a',
        ], Position(handle.notebook.outline.chapters.first.id)),
        throwsArgumentError,
      );
      await handle.close();
    });
  });

  group('repair', () {
    test('a consistent notebook with sheets is left as it is', () {
      final manifest = _manifest(
        ['1'],
        {
          '1': const [Attachment(pageId: 'a')],
          'a': const [Attachment(pageId: 'b')],
        },
        entries: ['a', 'b'],
      );
      expect(identical(repairManifest(manifest).$1, manifest), isTrue);
    });

    test('sheets of a missing page are recovered with their own', () {
      final (repaired, _) = repairManifest(
        _manifest(
          ['1'],
          {
            'ghost': const [Attachment(pageId: 'a')],
            'a': const [Attachment(pageId: 'b')],
          },
          entries: ['b', 'a'],
        ),
      );
      expect(repaired.pageIds, ['1', 'a']);
      expect(repaired.attachments['a']!.single.pageId, 'b');
    });

    test('a sheet of a sheet follows its side', () {
      final (repaired, _) = repairManifest(
        _manifest(
          ['1'],
          {
            '1': const [Attachment(pageId: 'a', side: SheetSide.left)],
            'a': const [Attachment(pageId: 'b')],
          },
          entries: ['a', 'b'],
        ),
      );
      expect(repaired.attachments['a']!.single.side, SheetSide.left);
    });

    test('whatever the attachments, no page is lost or shown twice', () {
      final random = Random(1);
      const ids = ['1', '2', 'a', 'b', 'c', 'd', 'e'];
      for (var i = 0; i < 3000; i++) {
        String any() =>
            random.nextInt(9) == 0 ? 'ghost' : ids[random.nextInt(ids.length)];
        final manifest = _manifest(
          [any(), any()],
          {
            for (var m = random.nextInt(5); m > 0; m--)
              any(): [
                for (var c = random.nextInt(4); c > 0; c--)
                  Attachment(
                    pageId: any(),
                    kind: const [
                      'other',
                      Attachment.postIt,
                      Attachment.sheet,
                      Attachment.sheet,
                    ][random.nextInt(4)],
                    side: SheetSide.values[random.nextInt(2)],
                  ),
              ],
          },
          entries: ids,
        );
        // A page listed in a chapter always has its entry here, except
        // "ghost": drop that one.
        final (repaired, _) = repairManifest(
          manifest.copyWith(
            pages: {
              for (final e in manifest.pages.entries)
                if (e.key != 'ghost') e.key: e.value,
            },
          ),
        );
        expect(repaired.problems(), isEmpty);
        final outline = NotebookOutline.fromManifest(repaired);
        expect(outline.allPageIds, ids.toSet());
        final places = [
          ...outline.pageIds,
          for (final children in outline.attachments.values)
            for (final child in children) child.pageId,
        ];
        expect(places, unorderedEquals(ids));
      }
    });
  });
}
