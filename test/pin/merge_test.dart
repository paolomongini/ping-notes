import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/merge/conflict_choice.dart';
import 'package:ping_notes/pin/merge/notebook_merge.dart';
import 'package:ping_notes/pin/merge/page_merge.dart';
import 'package:ping_notes/pin/merge/text_merge.dart';
import 'package:ping_notes/pin/merge/three_way.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';

StrokeElement stroke(String id, {double x = 0, int color = 0xff000000}) =>
    StrokeElement(
      id: id,
      tool: 'ballpointPen',
      color: color,
      size: 2,
      points: Float32List.fromList([x, 0, 0.5, x + 10, 10, 0.5]),
    );

MarkdownElement flow(String id, String source) =>
    MarkdownElement(id: id, layout: MarkdownLayout.flow, source: source);

MarkdownElement block(String id, String source, {double x = 0}) =>
    MarkdownElement(
      id: id,
      layout: MarkdownLayout.free,
      source: source,
      rect: PinRect(x, 0, 100, null),
    );

PageData page(List<PinElement> elements, {String id = 'pg_1', int? color}) =>
    PageData(
      id: id,
      size: PageSize.a4Portrait,
      background: PatternBackground(color: color),
      elements: elements,
    );

/// A notebook in memory: its manifest and the contents of its page files.
class Version {
  new(this.manifest, this.files);
  final Manifest manifest;
  final Map<String, PageData> files;
  PageData content(String id) => files[manifest.pages[id]!.file]!;
}

Version notebook(
  List<Chapter> chapters,
  List<PageData> pages, {
  Map<String, List<Attachment>> attachments = const {},
  List<Bookmark> bookmarks = const [],
  Map<String, Object?> settings = const {},
  String title = 'T',
}) => Version(
  Manifest(
    id: 'nb',
    title: title,
    chapters: chapters,
    pages: {
      for (final p in pages) p.id: PageEntry(file: p.fileName, size: p.size),
    },
    attachments: attachments,
    bookmarks: bookmarks,
    settings: settings,
  ),
  {for (final p in pages) p.fileName: p},
);

Chapter chapter(String id, List<Object> items, {String? title}) => Chapter(
  id: id,
  title: title ?? id,
  items: [
    for (final item in items)
      if (item is Chapter) item else PageRef(item as String),
  ],
);

final ipad = (device: 'iPad', time: DateTime.utc(2027, 1, 2, 14, 32));
final linux = (device: 'Linux', time: DateTime.utc(2027, 1, 2, 14, 30));

Future<Version> merge(Version? base, Version ours, Version theirs) async {
  final files = {...?base?.files, ...ours.files, ...theirs.files};
  final result = await mergeNotebooks(
    base: base?.manifest,
    ours: ours.manifest,
    theirs: theirs.manifest,
    oursFrom: linux,
    theirsFrom: ipad,
    now: DateTime.utc(2027, 1, 3),
    readPage: (id, file) async => files[file]!,
  );
  expect(result.manifest.problems(), isEmpty);
  // What is saved and read again is the same.
  expect(
    Manifest.decode(result.manifest.encode()).toJson(),
    result.manifest.toJson(),
  );
  return Version(result.manifest, {
    ...files,
    for (final p in result.pages) p.fileName: p,
  });
}

void main() {
  group('text', () {
    MergedText both(String base, String ours, String theirs) =>
        mergeText(base, ours, theirs, prefer: Side.ours);

    test('different lines: both', () {
      expect(both('a\nb\nc', 'A\nb\nc', 'a\nb\nC'), (
        text: 'A\nb\nC',
        conflict: false,
      ));
      expect(both('a\nb\nc', 'b\nc', 'a\nb\nc\nd').text, 'b\nc\nd');
      expect(both('a\nb\nc', 'a\nx\nb\nc', 'a\nb').text, 'a\nx\nb');
    });

    test('both added at the same place: all kept', () {
      expect(both('- a', '- a\n- ours', '- a\n- theirs'), (
        text: '- a\n- theirs\n- ours',
        conflict: false,
      ));
      expect(both('', 'ours', 'theirs').text, 'theirs\nours');
    });

    test('the same lines: in doubt, the other changes stay', () {
      final merged = both('a\nb\nc\nd', 'a1\nb\nc\nD', 'a2\nb\nc\nd\ne');
      expect(merged.conflict, isTrue);
      expect(merged.text, startsWith('a1\nb\nc\n'));
      expect(
        mergeText('a\nb\nc', 'a1\nb\nc', 'a2\nb\nC', prefer: Side.theirs),
        (text: 'a2\nb\nC', conflict: true),
      );
    });

    test('the same change twice is one', () {
      expect(both('a\nb', 'a\nX', 'a\nX'), (text: 'a\nX', conflict: false));
      expect(both('a\nb\nc', 'X\nb\nc', 'X\nb\nY').text, 'X\nb\nY');
    });
  });

  group('page', () {
    MergedPage both(
      PageData? base,
      PageData ours,
      PageData theirs, {
      Side prefer = Side.theirs,
    }) => mergePages(base, ours, theirs, prefer: prefer);
    List<String> ids(MergedPage merged) => [
      for (final e in merged.page.elements) e.id,
    ];

    test('strokes of both, and deletions of both', () {
      final merged = both(
        page([stroke('a'), stroke('b'), stroke('c')]),
        page([stroke('b'), stroke('c'), stroke('o')]),
        page([stroke('a'), stroke('t'), stroke('b')]),
      );
      expect(merged.doubts, isEmpty);
      expect(ids(merged), unorderedEquals(['b', 'o', 't']));
    });

    test('deleted by one and changed by the other: kept, no doubt', () {
      for (final (ours, theirs) in [
        (page([]), page([stroke('a', x: 5)])),
        (page([stroke('a', x: 5)]), page([])),
      ]) {
        final merged = both(page([stroke('a')]), ours, theirs);
        expect(merged.doubts, isEmpty);
        expect(
          merged.page.elements.single.toJson(),
          stroke('a', x: 5).toJson(),
        );
      }
    });

    test('moved by one and recolored by the other: both', () {
      final merged = both(
        page([stroke('a')]),
        page([stroke('a', x: 5)]),
        page([stroke('a', color: 0xffff0000)]),
      );
      expect(merged.doubts, isEmpty);
      expect(
        merged.page.elements.single.toJson(),
        stroke('a', x: 5, color: 0xffff0000).toJson(),
      );
    });

    test('moved by both: in doubt, one of the two', () {
      final base = page([stroke('a'), stroke('b')]);
      final ours = page([stroke('a', x: 5), stroke('b')]);
      final theirs = page([stroke('a', x: 9), stroke('b')]);
      for (final side in Side.values) {
        final merged = both(base, ours, theirs, prefer: side);
        expect(merged.doubts, {'a'});
        expect(
          merged.page.elements.first.toJson(),
          side.of(ours, theirs).elements.first.toJson(),
        );
      }
    });

    test('a block moved by one and written by the other: both', () {
      final merged = both(
        page([block('m', 'text')]),
        page([block('m', 'text', x: 50)]),
        page([block('m', 'new text')]),
      );
      expect(merged.doubts, isEmpty);
      final element = merged.page.elements.single as MarkdownElement;
      expect((element.source, element.rect!.x), ('new text', 50));
    });

    test('each started the text of a blank page: one text with both', () {
      final merged = both(
        page([]),
        page([flow('o', 'ours')]),
        page([flow('t', 'theirs')]),
      );
      expect(merged.doubts, isEmpty);
      final element = merged.page.elements.single as MarkdownElement;
      expect(element.source, 'theirs\n\nours');
    });

    test('paper changed by both is in doubt, by one is not', () {
      expect(
        both(page([]), page([], color: 1), page([stroke('a')])).page.background,
        const PatternBackground(color: 1),
      );
      final merged = both(
        page([]),
        page([], color: 1),
        page([], color: 2),
        prefer: Side.ours,
      );
      expect(merged.doubts, {PageConflict.pageItself});
      expect(merged.page.background, const PatternBackground(color: 1));
    });

    test('elements of a newer Ping are not taken apart', () {
      PageData unknown(Json fields) => page([
        standardElements.decode({'id': 'u', 'type': 'new', 'v': 1, ...fields}),
      ]);
      final merged = both(
        unknown({'a': 1, 'b': 1}),
        unknown({'a': 2, 'b': 1}),
        unknown({'a': 1, 'b': 2}),
      );
      expect(merged.doubts, {'u'});
      expect(merged.page.elements.single.toJson()['b'], 2);
    });

    test('without a base nothing is deleted', () {
      final merged = both(
        null,
        page([stroke('a'), stroke('b')]),
        page([stroke('a', x: 3), stroke('c')]),
      );
      expect(ids(merged), unorderedEquals(['a', 'b', 'c']));
      expect(merged.doubts, {'a'});
    });

    test('choosing a version changes only what was in doubt', () {
      final base = page([flow('m', 'title\n\none\n\ntwo'), stroke('s')]);
      final ours = page([flow('m', 'title\n\nours\n\ntwo'), stroke('s')]);
      final theirs = page([
        flow('m', 'title\n\ntheirs\n\ntwo\n\nadded'),
        stroke('s'),
        stroke('t'),
      ]);
      final merged = both(base, ours, theirs);
      expect(merged.doubts, {'m'});
      // Something written after the merge.
      final now = merged.page.copyWith(
        elements: [...merged.page.elements, stroke('later')],
      );
      final conflict = PageConflict(
        base: 'b',
        versions: [
          for (final file in ['o', 't'])
            PageVersion(file: file, device: '', time: DateTime(2027)),
        ],
        doubts: merged.doubts,
      );
      PageData choose(int chosen, {PageData? base}) => chooseVersion(
        now: now,
        conflict: conflict,
        versions: [ours, theirs],
        base: base,
        chosen: chosen,
      );
      String text(PageData page) =>
          (page.elements.first as MarkdownElement).source;
      expect(text(choose(0, base: base)), 'title\n\nours\n\ntwo\n\nadded');
      expect(text(choose(1, base: base)), 'title\n\ntheirs\n\ntwo\n\nadded');
      expect(text(choose(0)), 'title\n\nours\n\ntwo');
      for (final chosen in [0, 1]) {
        expect(
          choose(chosen, base: base).elements.map((e) => e.id),
          unorderedEquals(['m', 's', 't', 'later']),
        );
      }
    });
  });

  group('notebook', () {
    final p = {
      for (final id in ['pg_1', 'pg_2', 'pg_3', 'pg_4', 'pg_5'])
        id: page([stroke('${id}_s')], id: id),
    };
    PageData edited(String id, [double x = 7]) =>
        page([stroke('${id}_s', x: x)], id: id);
    List<String> order(Version v) => [...v.manifest.pageIds];

    test('pages added, moved and deleted on both sides', () async {
      final base = notebook(
        [
          chapter('c', ['pg_1', 'pg_2', 'pg_3']),
        ],
        [p['pg_1']!, p['pg_2']!, p['pg_3']!],
      );
      final ours = notebook(
        [
          chapter('c', ['pg_3', 'pg_1', 'pg_2', 'pg_4']),
        ],
        [p['pg_1']!, p['pg_2']!, p['pg_3']!, p['pg_4']!],
      );
      final theirs = notebook(
        [
          chapter('c', ['pg_1', 'pg_5', 'pg_3']),
        ],
        [p['pg_1']!, p['pg_3']!, p['pg_5']!],
      );
      final merged = await merge(base, ours, theirs);
      expect(order(merged), ['pg_3', 'pg_1', 'pg_5', 'pg_4']);
    });

    test('a page deleted by one and written by the other stays', () async {
      final base = notebook(
        [
          chapter('c', ['pg_1']),
          chapter('d', ['pg_2', 'pg_3']),
        ],
        [p['pg_1']!, p['pg_2']!, p['pg_3']!],
      );
      // The whole chapter goes here; there one of its pages is written on.
      final ours = notebook(
        [
          chapter('c', ['pg_1']),
        ],
        [p['pg_1']!],
      );
      final theirs = notebook(
        [
          chapter('c', ['pg_1']),
          chapter('d', ['pg_2', 'pg_3']),
        ],
        [p['pg_1']!, edited('pg_2'), p['pg_3']!],
      );
      for (final merged in [
        await merge(base, ours, theirs),
        await merge(base, theirs, ours),
      ]) {
        expect(order(merged), ['pg_1', 'pg_2']);
        expect(merged.manifest.chapters.last.id, 'd');
        expect(merged.content('pg_2').toJson(), edited('pg_2').toJson());
      }
    });

    test('a post-it moved by one and written by the other', () async {
      Version version(PageData note, double x, double y) => notebook(
        [
          chapter('c', ['pg_1']),
        ],
        [p['pg_1']!, note],
        attachments: {
          'pg_1': [
            Attachment(pageId: 'pg_2', kind: Attachment.postIt, x: x, y: y),
          ],
        },
      );
      final merged = await merge(
        version(p['pg_2']!, 1, 1),
        version(p['pg_2']!, 9, 1),
        version(edited('pg_2'), 1, 1),
      );
      expect(merged.manifest.attachments['pg_1']!.single.x, 9);
      expect(merged.content('pg_2').toJson(), edited('pg_2').toJson());
      expect(merged.manifest.pages['pg_2']!.conflict, isNull);
      // Moved by both: a place of one of them, not half and half.
      final moved = await merge(
        version(p['pg_2']!, 1, 1),
        version(p['pg_2']!, 9, 1),
        version(p['pg_2']!, 1, 8),
      );
      final at = moved.manifest.attachments['pg_1']!.single;
      expect((at.x, at.y), (1, 8));
    });

    test('a post-it written on a page the other deleted: both stay', () async {
      Version version(List<PageData> pages) => notebook(
        [
          chapter('c', ['pg_3', if (pages.length > 1) 'pg_1']),
        ],
        pages,
        attachments: {
          if (pages.length > 1)
            'pg_1': [const Attachment(pageId: 'pg_2', kind: Attachment.postIt)],
        },
      );
      final merged = await merge(
        version([p['pg_3']!, p['pg_1']!, p['pg_2']!]),
        version([p['pg_3']!]),
        version([p['pg_3']!, p['pg_1']!, edited('pg_2')]),
      );
      expect(merged.manifest.pages.keys, {'pg_1', 'pg_2', 'pg_3'});
    });

    test('chapters put one inside the other do not make a circle', () async {
      final pages = [p['pg_1']!, p['pg_2']!];
      final merged = await merge(
        notebook([
          chapter('a', ['pg_1']),
          chapter('b', ['pg_2']),
        ], pages),
        notebook([
          chapter('b', [
            'pg_2',
            chapter('a', ['pg_1']),
          ]),
        ], pages),
        notebook([
          chapter('a', [
            'pg_1',
            chapter('b', ['pg_2']),
          ]),
        ], pages),
      );
      expect(merged.manifest.chapters.single.id, 'a');
      expect(order(merged), ['pg_1', 'pg_2']);
    });

    test('names, bookmarks and settings, field by field', () async {
      Version version({
        String title = 'T',
        String name = 'c',
        List<Bookmark> bookmarks = const [
          Bookmark(id: 'b1', pageId: 'pg_1', title: 'one'),
        ],
        Map<String, Object?> settings = const {'text': 11, 'paper': 'grid'},
      }) => notebook(
        [
          chapter('c', ['pg_1'], title: name),
        ],
        [p['pg_1']!],
        title: title,
        bookmarks: bookmarks,
        settings: settings,
      );
      final merged = await merge(
        version(),
        version(
          title: 'Ours',
          name: 'ours',
          bookmarks: const [
            Bookmark(id: 'b1', pageId: 'pg_1', title: 'one', level: 1),
            Bookmark(id: 'b2', pageId: 'pg_1', title: 'two'),
          ],
          settings: const {'text': 14, 'paper': 'grid'},
        ),
        version(
          name: 'theirs',
          bookmarks: const [Bookmark(id: 'b1', pageId: 'pg_1', title: 'ONE')],
          settings: const {'text': 11, 'new': true},
        ),
      );
      expect(merged.manifest.title, 'Ours');
      expect(merged.manifest.chapters.single.title, 'theirs');
      expect(
        [for (final b in merged.manifest.bookmarks) (b.id, b.title, b.level)],
        [('b1', 'ONE', 1), ('b2', 'two', 0)],
      );
      expect(merged.manifest.settings, {'text': 14, 'new': true});
    });

    test('in doubt: marked, both versions kept; solved is solved', () async {
      Version version(PageData page) => notebook(
        [
          chapter('c', ['pg_1']),
        ],
        [page],
      );
      final base = version(p['pg_1']!);
      final ours = version(edited('pg_1', 5));
      final theirs = version(edited('pg_1', 9));
      final merged = await merge(base, ours, theirs);
      final conflict = merged.manifest.pages['pg_1']!.conflict!;
      expect(conflict.doubts, {'pg_1_s'});
      expect(conflict.base, base.manifest.pages['pg_1']!.file);
      expect([for (final v in conflict.versions) v.device], ['Linux', 'iPad']);
      // The newest is shown, and no file it needs is cleaned up.
      expect(merged.content('pg_1').toJson(), edited('pg_1', 9).toJson());
      expect(merged.manifest.pageFiles, containsAll(conflict.files));

      // One side solves it, the other meanwhile changes the order of things.
      final outline = NotebookOutline.fromManifest(merged.manifest);
      Version saved(NotebookOutline outline) => Version(
        outline.toManifest(
          files: {'pg_1': merged.manifest.pages['pg_1']!.file},
          revision: 9,
        ),
        merged.files,
      );
      final solved = saved(outline.copyWith(conflicts: const {}));
      final renamed = saved(outline.copyWith(title: 'New'));
      for (final again in [
        await merge(merged, solved, renamed),
        await merge(merged, renamed, solved),
      ]) {
        expect(again.manifest.pages['pg_1']!.conflict, isNull);
        expect(again.manifest.title, 'New');
      }
    });

    test('random changes: nothing is lost, and a merge is stable', () async {
      for (var seed = 0; seed < 300; seed++) {
        final random = Random(seed);
        var next = 0;
        final ids = [for (var i = 0; i < 4; i++) 'pg_$i'];
        final base = notebook(
          [chapter('c0', ids.sublist(0, 2)), chapter('c1', ids.sublist(2, 3))],
          [
            for (final id in ids)
              page([
                for (var i = 0; i < 3; i++) stroke('${id}_$i'),
                flow('${id}_t', 'a\nb\nc\nd'),
              ], id: id),
          ],
          attachments: {
            ids[0]: [Attachment(pageId: ids[3], kind: Attachment.postIt)],
          },
        );

        Version change(String who) {
          final contents = {
            for (final id in base.manifest.pages.keys) id: base.content(id),
          };
          final chapters = {
            'c0': [...ids.sublist(0, 2)],
            'c1': [ids[2]],
          };
          final notes = {
            ids[0]: [ids[3]],
          };
          for (var i = 0; i < 6; i++) {
            final id = contents.keys.elementAt(random.nextInt(contents.length));
            final now = contents[id]!;
            final elements = [...now.elements];
            switch (random.nextInt(7)) {
              case 0:
                elements.add(stroke('${who}_${next++}'));
              case 1 when elements.isNotEmpty:
                elements.removeAt(random.nextInt(elements.length));
              case 2 when elements.isNotEmpty:
                final at = random.nextInt(elements.length);
                final element = elements[at];
                elements[at] = element is StrokeElement
                    ? stroke(element.id, x: random.nextDouble() * 100)
                    : flow(element.id, 'a\n$who ${next++}\nc\nd');
              case 3:
                final list = chapters.values.elementAt(random.nextInt(2));
                final other = chapters.values.elementAt(random.nextInt(2));
                if (list.isNotEmpty) {
                  final moved = list.removeAt(random.nextInt(list.length));
                  other.insert(random.nextInt(other.length + 1), moved);
                }
              case 4:
                final added = 'pg_${who}_${next++}';
                contents[added] = page([stroke('${added}_s')], id: added);
                chapters.values.elementAt(random.nextInt(2)).add(added);
              case 5 when contents.length > 2:
                for (final list in chapters.values) {
                  list.remove(id);
                }
                for (final list in notes.values) {
                  list.remove(id);
                }
                contents.remove(id);
                for (final child in notes.remove(id) ?? const <String>[]) {
                  contents.remove(child);
                }
            }
            if (contents.containsKey(id)) {
              contents[id] = now.copyWith(elements: elements);
            }
          }
          return notebook(
            [for (final e in chapters.entries) chapter(e.key, e.value)],
            [...contents.values],
            attachments: {
              for (final e in notes.entries)
                if (e.value.isNotEmpty)
                  e.key: [
                    for (final child in e.value)
                      Attachment(pageId: child, kind: Attachment.postIt),
                  ],
            },
          );
        }

        final ours = change('o'), theirs = change('t');
        final reason = 'seed $seed';
        final merged = await merge(base, ours, theirs);
        Map<String, Json> all(Version v) => {
          for (final id in v.manifest.pages.keys)
            for (final e in v.content(id).elements) e.id: e.toJson(),
        };
        final was = all(base), our = all(ours), their = all(theirs);
        final result = all(merged);
        final versions = [
          for (final entry in merged.manifest.pages.values)
            for (final file in entry.conflict?.files ?? const <String>[])
              for (final e in merged.files[file]!.elements) e.toJson(),
        ];
        for (final side in [our, their]) {
          final other = identical(side, our) ? their : our;
          for (final MapEntry(key: id, value: element) in side.entries) {
            if (sameJson(element, was[id])) continue; // not changed here
            final kept = result[id];
            final ok =
                sameJson(kept, element) ||
                versions.any((v) => sameJson(v, element)) ||
                (kept != null && other.containsKey(id)); // merged with theirs
            expect(ok, isTrue, reason: '$reason: $id of a side is lost');
          }
        }
        for (final id in was.keys) {
          if (our.containsKey(id) && their.containsKey(id)) {
            expect(result, contains(id), reason: reason);
          }
        }
        // Who already has the result gets nothing new from either side.
        expect(
          NotebookOutline.fromManifest(
            (await merge(ours, ours, merged)).manifest,
          ).toJson(),
          NotebookOutline.fromManifest(merged.manifest).toJson(),
          reason: reason,
        );
        expect(
          NotebookOutline.fromManifest(
            (await merge(theirs, merged, theirs)).manifest,
          ).toJson(),
          NotebookOutline.fromManifest(merged.manifest).toJson(),
          reason: reason,
        );
      }
    });
  });

  group('undo after changes from outside', () {
    late OpenNotebook notebook;

    setUp(() async {
      notebook = OpenNotebook(
        outline: NotebookOutline(
          id: 'nb',
          title: 'T',
          chapters: [
            chapter('c', ['pg_1']),
          ],
        ),
        loadPage: (id) async => page([stroke('a')]),
      );
      await notebook.page('pg_1');
    });

    List<String> ids() => [
      for (final e in notebook.loadedPage('pg_1')!.elements) e.id,
    ];

    /// Another device adds a stroke to the page.
    void outside(String id) => notebook.applyOutside(
      outline: notebook.outline,
      pages: {
        'pg_1': page([...notebook.loadedPage('pg_1')!.elements, stroke(id)]),
      },
    );

    test('takes back only what was done here', () {
      notebook.addElements('pg_1', [stroke('mine')]);
      outside('other');
      notebook.removeElements('pg_1', {'a'});
      outside('other2');
      notebook.undo();
      expect(ids(), unorderedEquals(['a', 'mine', 'other', 'other2']));
      notebook.undo();
      expect(ids(), unorderedEquals(['a', 'other', 'other2']));
      expect(notebook.undo(), isFalse);
      notebook
        ..redo()
        ..redo();
      expect(ids(), unorderedEquals(['mine', 'other', 'other2']));
    });

    test('a page from outside stays when a page added here goes', () {
      final at = Position(notebook.outline.chapters.single.id);
      notebook.insertPages([page([], id: 'pg_mine')], at);
      notebook.applyOutside(
        outline: notebook.outline.insertItems(at, const [PageRef('pg_other')]),
        pages: {'pg_other': page([], id: 'pg_other')},
      );
      notebook.undo();
      expect(notebook.outline.pageIds, ['pg_1', 'pg_other']);
      expect(notebook.loadedPage('pg_mine'), isNull);
      notebook.redo();
      expect(notebook.outline.allPageIds, {'pg_1', 'pg_mine', 'pg_other'});
      expect(notebook.loadedPage('pg_mine'), isNotNull);
    });

    test('a page added here and written outside stays', () {
      final at = Position(notebook.outline.chapters.single.id);
      notebook.insertPages([page([], id: 'pg_mine')], at);
      notebook.applyOutside(
        outline: notebook.outline,
        pages: {
          'pg_mine': page([stroke('x')], id: 'pg_mine'),
        },
      );
      notebook.undo();
      expect(notebook.outline.containsPage('pg_mine'), isTrue);
      expect(notebook.loadedPage('pg_mine')!.elements, hasLength(1));
    });
  });
}
