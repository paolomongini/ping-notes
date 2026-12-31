import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/elements/standard_elements.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/manifest_repair.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/storage/notebook_directory.dart';
import 'package:saber/pin/storage/notebook_store.dart';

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
    root = Directory(p.join(temp.path, 'Analisi.pin'));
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

  test('a notebook of format 1 opens and is saved as 2', () async {
    final old = manifestJson()
      ..['format'] = 1
      ..remove('attachments');
    manifestFile().writeAsStringSync(jsonEncode(old));
    final handle = await NotebookStore().open(root);
    expect(handle.notebook.readOnly, isFalse);
    expect(handle.notebook.outline.attachments, isEmpty);
    await build(handle.notebook);
    await handle.close();
    expect(manifestJson()['format'], 2);
    expect((manifestJson()['pages']! as Json).keys, hasLength(5));
  });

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

  group('commands', () {
    /// [command] can be undone and redone exactly, contents included.
    Future<void> undoable(
      Future<void> Function(OpenNotebook notebook) command,
      void Function(OpenNotebook notebook) check,
    ) async {
      final handle = await NotebookStore().open(root);
      final notebook = handle.notebook;
      await build(notebook);
      final before = await snapshot(notebook);
      await command(notebook);
      check(notebook);
      final after = await snapshot(notebook);
      notebook.undo();
      expect(await snapshot(notebook), before);
      notebook.redo();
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
                    kind: random.nextInt(4) == 0 ? 'other' : Attachment.sheet,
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
