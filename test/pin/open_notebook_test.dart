import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';

/// A notebook "on disk" (in memory) with nested chapters:
///
/// ```text
/// ch_a  "Limiti"      pg_1, ch_b "Notevoli" [pg_2, pg_3], pg_4
/// ch_c  "Derivate"    pg_5
/// ```
class Fixture {
  new({bool readOnly = false}) {
    notebook = OpenNotebook(
      outline: NotebookOutline(
        id: 'nb_test',
        title: 'Analisi',
        chapters: [
          Chapter(
            id: 'ch_a',
            title: 'Limiti',
            items: [
              const PageRef('pg_1'),
              Chapter(
                id: 'ch_b',
                title: 'Notevoli',
                items: [const PageRef('pg_2'), const PageRef('pg_3')],
              ),
              const PageRef('pg_4'),
            ],
          ),
          Chapter(
            id: 'ch_c',
            title: 'Derivate',
            items: [const PageRef('pg_5')],
          ),
        ],
        bookmarks: [
          const Bookmark(id: 'bm_1', pageId: 'pg_2', title: 'Teorema'),
          const Bookmark(id: 'bm_2', pageId: 'pg_5', title: 'Regole'),
        ],
        conflicts: {'pg_3'},
      ),
      loadPage: (id) async {
        loads.add(id);
        await Future<void>.delayed(Duration.zero);
        return disk[id]!;
      },
      readOnly: readOnly,
      // As a manifest would: sizes known before pages load.
      knownPageSizes: {
        for (var i = 1; i <= 5; i++) 'pg_$i': PageSize.a4Portrait,
      },
    );
  }

  final disk = {
    for (var i = 1; i <= 5; i++)
      'pg_$i': PageData(
        id: 'pg_$i',
        size: PageSize.a4Portrait,
        elements: [text('el_${i}a', 'pagina $i'), stroke('el_${i}b')],
      ),
  };
  final loads = <String>[];
  late final OpenNotebook notebook;

  /// Structure plus the content of every page, loading what is needed.
  Future<Json> snapshot() async => {
    'outline': notebook.outline.toJson(),
    'pages': {
      for (final id in notebook.outline.pageIds)
        id: (await notebook.page(id)).toJson(),
    },
  };
}

MarkdownElement text(String id, String source) =>
    MarkdownElement(id: id, layout: MarkdownLayout.flow, source: source);

StrokeElement stroke(String id) => StrokeElement(
  id: id,
  tool: 'fountainPen',
  color: 0xff000000,
  size: 2,
  points: Float32List.fromList([1, 2, 0.5, 3, 4, 0.5]),
);

PageData newPage(String id) => PageData(id: id, size: PageSize.slide16x9);

void main() {
  group('every command can be undone and redone exactly', () {
    final commands = <String, FutureOr<void> Function(OpenNotebook nb)>{
      'addElements': (nb) async {
        await nb.page('pg_2');
        nb.addElements('pg_2', [stroke('el_new')]);
      },
      'removeElements': (nb) async {
        await nb.page('pg_2');
        nb.removeElements('pg_2', {'el_2a'});
      },
      'updateElements': (nb) async {
        await nb.page('pg_2');
        nb.updateElements('pg_2', [text('el_2a', 'cambiato')]);
      },
      'moveElements': (nb) async {
        await nb.page('pg_1');
        await nb.page('pg_2');
        nb.moveElements('pg_2', 'pg_1', [text('el_2a', 'spostato')]);
      },
      'updatePages': (nb) async {
        nb.updatePages(
          [
            for (final id in ['pg_1', 'pg_5'])
              (await nb.page(id)).copyWith(
                background: const PatternBackground(
                  pattern: 'grid',
                  spacing: 9,
                ),
              ),
          ],
          settings: {
            'paper': {'pattern': 'grid', 'color': null},
          },
        );
      },
      'updatePage': (nb) async {
        await nb.page('pg_2');
        nb.updatePage('pg_2', (p) => p.copyWith(size: PageSize.a5Portrait));
      },
      'insertPages': (nb) => nb.insertPages([
        newPage('pg_x'),
        newPage('pg_y'),
      ], const Position('ch_b', 1)),
      'deletePages': (nb) => nb.deletePages({'pg_2', 'pg_3', 'pg_5'}),
      'movePages': (nb) =>
          nb.movePages(['pg_5', 'pg_1'], const Position('ch_b', 1)),
      'setConflict': (nb) => nb.setConflict('pg_1', conflict: true),
      'clearConflict': (nb) => nb.setConflict('pg_3', conflict: false),
      'addChapter top level': (nb) => nb.addChapter('Integrali'),
      'addChapter nested': (nb) =>
          nb.addChapter('Sotto', at: const Position('ch_b', 0)),
      'renameChapter': (nb) => nb.renameChapter('ch_b', 'Speciali'),
      'deleteChapter nested': (nb) => nb.deleteChapter('ch_b'),
      'deleteChapter top level': (nb) => nb.deleteChapter('ch_a'),
      'rename': (nb) => nb.rename('Analisi II'),
      'addBookmark': (nb) => nb.addBookmark(
        const Bookmark(id: 'bm_3', pageId: 'pg_4', title: 'Nuovo', y: 12),
      ),
      'removeBookmark': (nb) => nb.removeBookmark('bm_1'),
    };

    for (final MapEntry(key: name, value: command) in commands.entries) {
      test(name, () async {
        final f = Fixture();
        final before = await f.snapshot();

        await command(f.notebook);
        final after = await f.snapshot();
        expect(after, isNot(before), reason: 'the command changed nothing');

        expect(f.notebook.undo(), isTrue);
        expect(await f.snapshot(), before);

        expect(f.notebook.redo(), isTrue);
        expect(await f.snapshot(), after);
      });
    }

    test('a long sequence undoes back to the start', () async {
      final f = Fixture();
      final start = await f.snapshot();
      // Later commands may target things earlier ones removed. Those must be
      // rejected before changing anything.
      var rejected = 0;
      for (final command in commands.values) {
        final before = await f.snapshot();
        try {
          await command(f.notebook);
        } on ArgumentError {
          rejected++;
          expect(await f.snapshot(), before);
        }
      }
      expect(rejected, lessThan(commands.length ~/ 2));
      while (f.notebook.undo()) {}
      expect(await f.snapshot(), start);
    });
  });

  group('pages', () {
    test('load lazily, once, even when requested concurrently', () async {
      final f = Fixture();
      expect(f.notebook.loadedPage('pg_1'), isNull);
      final pages = await Future.wait([
        f.notebook.page('pg_1'),
        f.notebook.page('pg_1'),
      ]);
      expect(identical(pages[0], pages[1]), isTrue);
      expect(f.loads, ['pg_1']);
      expect(f.notebook.loadedPage('pg_1'), isNotNull);
    });

    test('a page not in the notebook cannot be loaded', () {
      expect(Fixture().notebook.page('pg_nope'), throwsArgumentError);
    });

    test('content commands need the page loaded', () {
      final f = Fixture();
      expect(
        () => f.notebook.addElements('pg_1', [stroke('el_x')]),
        throwsStateError,
      );
    });

    test('duplicate or missing element ids are rejected', () async {
      final f = Fixture();
      await f.notebook.page('pg_1');
      expect(
        () => f.notebook.addElements('pg_1', [stroke('el_1b')]),
        throwsArgumentError,
      );
      expect(
        () => f.notebook.removeElements('pg_1', {'el_missing'}),
        throwsArgumentError,
      );
      expect(
        () => f.notebook.updateElements('pg_1', [stroke('el_missing')]),
        throwsArgumentError,
      );
      await f.notebook.page('pg_2');
      expect(
        () => f.notebook.moveElements('pg_2', 'pg_1', [stroke('el_1b')]),
        throwsArgumentError,
      );
      expect(
        () => f.notebook.moveElements('pg_1', 'pg_1', [stroke('el_1b')]),
        throwsArgumentError,
      );
    });

    test('inserting an existing page id is rejected', () {
      final f = Fixture();
      expect(
        () => f.notebook.insertPages([newPage('pg_1')], const Position('ch_c')),
        throwsArgumentError,
      );
    });

    test('insert puts pages at the position, in order', () {
      final f = Fixture();
      f.notebook.insertPages([
        newPage('pg_x'),
        newPage('pg_y'),
      ], const Position('ch_b', 1));
      expect(f.notebook.outline.pageIds, [
        'pg_1',
        'pg_2',
        'pg_x',
        'pg_y',
        'pg_3',
        'pg_4',
        'pg_5',
      ]);
    });

    test('move takes pages out, then inserts them in the given order', () {
      final f = Fixture();
      f.notebook.movePages(['pg_5', 'pg_1'], const Position('ch_b', 1));
      expect(f.notebook.outline.pageIds, [
        'pg_2',
        'pg_5',
        'pg_1',
        'pg_3',
        'pg_4',
      ]);
    });

    test('delete removes bookmarks and conflict flags of the pages', () async {
      final f = Fixture();
      await f.notebook.deletePages({'pg_2', 'pg_3'});
      expect(f.notebook.outline.pageIds, ['pg_1', 'pg_4', 'pg_5']);
      expect(f.notebook.outline.bookmarks.map((b) => b.id), ['bm_2']);
      expect(f.notebook.outline.conflicts, isEmpty);
    });

    test('deleting a chapter deletes its sub-chapters and pages', () async {
      final f = Fixture();
      await f.notebook.deleteChapter('ch_a');
      expect(f.notebook.outline.pageIds, ['pg_5']);
      expect(f.notebook.outline.findChapter('ch_b'), isNull);
    });
  });

  group('bookmarks and copies', () {
    /// Runs [command], then checks that undo and redo give back exactly the
    /// states before and after it.
    Future<void> undoable(Fixture f, FutureOr<void> Function() command) async {
      final before = await f.snapshot();
      await command();
      final after = await f.snapshot();
      expect(after, isNot(before));
      f.notebook.undo();
      expect(await f.snapshot(), before);
      f.notebook.redo();
      expect(await f.snapshot(), after);
    }

    test('renaming a bookmark keeps its place', () async {
      final f = Fixture(), n = f.notebook;
      await undoable(f, () => n.renameBookmark('bm_1', 'Lemma'));
      expect(n.outline.bookmarks.first.title, 'Lemma');
      expect(n.outline.bookmarks.first.pageId, 'pg_2');
      expect(() => n.renameBookmark('bm_x', ''), throwsArgumentError);
    });

    test('bookmark levels change together, and are saved', () async {
      final f = Fixture(), n = f.notebook;
      await undoable(f, () => n.setBookmarkLevels({'bm_1': 1, 'bm_2': 2}));
      expect(n.outline.bookmarks.map((b) => b.level), [1, 2]);
      expect(
        n.outline.bookmarks.map((b) => Bookmark.fromJson(b.toJson()).level),
        [1, 2],
      );
      await undoable(f, () => n.removeBookmark('bm_1', levels: {'bm_2': 1}));
      expect(n.outline.bookmarks.single.level, 1);
      expect(() => n.setBookmarkLevels({'bm_x': 1}), throwsArgumentError);
    });

    test('bookmarks without a level, or with a bad one, are outermost', () {
      final json = {'id': 'bm', 'page': 'pg_1', 'title': 'x', 'y': 1.0};
      expect(Bookmark.fromJson(json).level, 0);
      expect(Bookmark.fromJson(json).toJson(), json);
      for (final bad in [-1, 'x', 1.5, null, <Object>[]]) {
        expect(Bookmark.fromJson({...json, 'level': bad}).level, 0);
      }
    });

    test('duplicated pages get new ids and the same content', () async {
      final f = Fixture(), n = f.notebook;
      // An element this Pin does not know must be copied too.
      f.disk['pg_1'] = f.disk['pg_1']!.copyWith(
        elements: [
          ...f.disk['pg_1']!.elements,
          standardElements.decode({
            'id': 'el_future',
            'type': 'future',
            'v': 9,
            'data': [1, 2],
          }),
        ],
      );
      late List<String> copies;
      await undoable(
        f,
        () async =>
            copies = await n.duplicatePages({'pg_3', 'pg_1'}, standardElements),
      );
      expect(n.outline.pageIds, [
        'pg_1',
        'pg_2',
        'pg_3',
        ...copies,
        'pg_4',
        'pg_5',
      ]);
      Json withoutIds(PageData page) => {
        ...page.toJson()..remove('id'),
        'elements': [
          for (final e in page.elements) {...e.toJson()}..remove('id'),
        ],
      };
      final original = await n.page('pg_1'), copy = await n.page(copies.first);
      expect(withoutIds(copy), withoutIds(original));
      expect(
        {for (final e in copy.elements) e.id}
            .intersection({for (final e in original.elements) e.id}),
        isEmpty,
      );
    });
  });

  group('history', () {
    test('a new command drops what could be redone', () async {
      final f = Fixture();
      f.notebook.rename('A');
      f.notebook.undo();
      expect(f.notebook.history.canRedo, isTrue);
      f.notebook.rename('B');
      expect(f.notebook.history.canRedo, isFalse);
      expect(f.notebook.redo(), isFalse);
    });

    test('edits with the same merge key are one undo step', () async {
      final f = Fixture();
      await f.notebook.page('pg_1');
      final typing = Object();
      final before = f.notebook.loadedPage('pg_1')!;
      f.notebook.addElements('pg_1', [text('el_new', '')], mergeKey: typing);
      for (final source in ['C', 'Ci', 'Cia', 'Ciao']) {
        f.notebook.updateElements('pg_1', [
          text('el_new', source),
        ], mergeKey: typing);
      }
      expect(f.notebook.undo(), isTrue);
      // Created and typed: one undo removes it all.
      expect(f.notebook.loadedPage('pg_1')!.toJson(), before.toJson());
      expect(f.notebook.history.canUndo, isFalse);
      expect(f.notebook.redo(), isTrue);
      final redone = f.notebook.loadedPage('pg_1')!.elements.last;
      expect((redone as MarkdownElement).source, 'Ciao');
    });

    test('seal, undo and other keys end a group', () async {
      final f = Fixture();
      await f.notebook.page('pg_1');
      final typing = Object();
      void type(String source, [Object? key]) => f.notebook.updateElements(
        'pg_1',
        [text('el_1a', source)],
        mergeKey: key ?? typing,
      );
      String current() =>
          (f.notebook.loadedPage('pg_1')!.elements.first as MarkdownElement)
              .source;

      type('a');
      type('ab');
      f.notebook.history.seal();
      type('abc');
      type('abcd');
      f.notebook.undo();
      expect(current(), 'ab');
      // After an undo, typing again with the same key is a new step.
      type('abX');
      f.notebook.undo();
      expect(current(), 'ab');
      // Another key, or none, never joins.
      type('k1', Object());
      type('k2', Object());
      f.notebook.undo();
      expect(current(), 'k1');
      f.notebook.updateElements('pg_1', [text('el_1a', 'n1')]);
      f.notebook.updateElements('pg_1', [text('el_1a', 'n2')]);
      f.notebook.undo();
      expect(current(), 'n1');
    });

    test('a merged step keeps the state from before its first edit', () async {
      final f = Fixture();
      await f.notebook.page('pg_1');
      await f.notebook.page('pg_2');
      final key = Object();
      f.notebook.updateElements('pg_1', [text('el_1a', 'x')], mergeKey: key);
      f.notebook.updateElements('pg_2', [text('el_2a', 'y')], mergeKey: key);
      f.notebook.updateElements('pg_1', [text('el_1a', 'z')], mergeKey: key);
      f.notebook.undo();
      expect(f.notebook.loadedPage('pg_1')!.toJson(), f.disk['pg_1']!.toJson());
      expect(f.notebook.loadedPage('pg_2')!.toJson(), f.disk['pg_2']!.toJson());
    });

    test('undo with an empty history does nothing', () {
      final f = Fixture();
      expect(f.notebook.undo(), isFalse);
      expect(f.notebook.hasUnsavedChanges, isFalse);
    });

    test('labels describe the next undo and redo', () {
      final f = Fixture();
      f.notebook.renameChapter('ch_a', 'X');
      expect(f.notebook.history.undoLabel, 'Rename chapter');
      f.notebook.undo();
      expect(f.notebook.history.redoLabel, 'Rename chapter');
    });

    test('keeps at most the configured number of edits', () {
      final notebook = OpenNotebook(
        outline: NotebookOutline(id: 'nb', title: '0'),
        loadPage: (_) => throw UnimplementedError(),
        historyLimit: 3,
      );
      for (var i = 1; i <= 5; i++) {
        notebook.rename('$i');
      }
      var undone = 0;
      while (notebook.undo()) {
        undone++;
      }
      expect(undone, 3);
      expect(notebook.outline.title, '2');
    });
  });

  group('notifications and saving state', () {
    test(
      'listeners hear structure changes, page watchers hear their page',
      () async {
        final f = Fixture();
        var outlineNotifications = 0;
        f.notebook.addListener(() => outlineNotifications++);
        final seen = <PageData?>[];
        f.notebook
            .watchPage('pg_2')
            .addListener(() => seen.add(f.notebook.watchPage('pg_2').value));

        await f.notebook.page('pg_2');
        f.notebook.addElements('pg_2', [stroke('el_new')]);
        await f.notebook.deletePages({'pg_2'});
        f.notebook.undo();

        expect(outlineNotifications, 3);
        expect(seen.map((p) => p?.elements.length), [2, 3, null, 3]);
      },
    );

    test('commands mark pages and structure dirty', () async {
      final f = Fixture();
      expect(f.notebook.hasUnsavedChanges, isFalse);
      await f.notebook.page('pg_1');
      f.notebook.removeElements('pg_1', {'el_1a'});
      expect(f.notebook.dirtyPages, {'pg_1'});
      expect(f.notebook.outlineDirty, isFalse);
      f.notebook.rename('X');
      expect(f.notebook.outlineDirty, isTrue);
    });

    test('a page changed during a save stays dirty', () async {
      final f = Fixture();
      await f.notebook.page('pg_1');
      f.notebook.removeElements('pg_1', {'el_1a'});
      final beingSaved = f.notebook.loadedPage('pg_1')!;
      final outlineBeingSaved = f.notebook.outline;

      // While the saver writes, the user keeps drawing.
      f.notebook.addElements('pg_1', [stroke('el_more')]);
      f.notebook.markSaved(
        savedPages: {'pg_1': beingSaved},
        savedOutline: outlineBeingSaved,
      );
      expect(f.notebook.dirtyPages, {'pg_1'});

      f.notebook.markSaved(
        savedPages: {'pg_1': f.notebook.loadedPage('pg_1')!},
        savedOutline: null,
      );
      expect(f.notebook.hasUnsavedChanges, isFalse);
    });

    test('a read-only notebook refuses every command', () async {
      final f = Fixture(readOnly: true);
      await f.notebook.page('pg_1');
      expect(() => f.notebook.rename('X'), throwsStateError);
      expect(
        () => f.notebook.addElements('pg_1', [stroke('el_x')]),
        throwsStateError,
      );
      expect(f.notebook.deletePages({'pg_1'}), throwsStateError);
      expect(f.notebook.undo, throwsStateError);
    });
  });

  group('outline and manifest', () {
    test('converting to a manifest and back keeps everything', () {
      final f = Fixture();
      final outline = f.notebook.outline;
      final manifest = outline.toManifest(
        files: {for (final id in outline.pageIds) id: '$id.0.json'},
        revision: 3,
      );
      expect(manifest.problems(), isEmpty);
      expect(manifest.pages['pg_3']!.conflict, isTrue);
      expect(NotebookOutline.fromManifest(manifest).toJson(), outline.toJson());
    });

    test('a manifest needs a file for every page', () {
      final outline = Fixture().notebook.outline;
      expect(
        () => outline.toManifest(files: {'pg_1': 'x'}, revision: 1),
        throwsStateError,
      );
    });

    test('positionOfPage finds pages in nested chapters', () {
      final outline = Fixture().notebook.outline;
      final position = outline.positionOfPage('pg_3')!;
      expect((position.chapterId, position.index), ('ch_b', 1));
      expect(outline.positionOfPage('pg_nope'), isNull);
    });

    test('inserting into a missing chapter is rejected', () {
      final outline = Fixture().notebook.outline;
      expect(
        () => outline.insertItems(const Position('ch_nope'), []),
        throwsArgumentError,
      );
    });
  });
}
