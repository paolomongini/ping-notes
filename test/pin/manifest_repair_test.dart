import 'package:flutter_test/flutter_test.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/manifest_repair.dart';
import 'package:ping_notes/pin/model/outline.dart';

Manifest manifestWith({
  required List<ChapterItem> items,
  required List<String> entries,
  List<Bookmark> bookmarks = const [],
}) => Manifest(
  id: 'nb',
  title: 'x',
  chapters: [Chapter(id: 'ch', title: 'x', items: items)],
  pages: {for (final id in entries) id: PageEntry(file: '$id.0.json')},
  bookmarks: bookmarks,
);

void main() {
  test('a consistent manifest is returned as is', () {
    final manifest = manifestWith(
      items: [const PageRef('pg_1')],
      entries: ['pg_1'],
    );
    final (repaired, repairs) = repairManifest(manifest);
    expect(identical(repaired, manifest), isTrue);
    expect(repairs, isEmpty);
  });

  test('references to missing pages and duplicates are dropped', () {
    final (repaired, repairs) = repairManifest(
      manifestWith(
        items: [
          const PageRef('pg_1'),
          const PageRef('pg_ghost'),
          Chapter(
            id: 'ch_sub',
            title: 'sub',
            items: [const PageRef('pg_1'), const PageRef('pg_2')],
          ),
        ],
        entries: ['pg_1', 'pg_2'],
      ),
    );
    expect(repaired.pageIds, ['pg_1', 'pg_2']);
    expect(repaired.problems(), isEmpty);
    expect(repairs, hasLength(2));
  });

  test('pages in no chapter are recovered, never dropped', () {
    final (repaired, repairs) = repairManifest(
      manifestWith(
        items: [const PageRef('pg_1')],
        entries: ['pg_1', 'pg_lost_a', 'pg_lost_b'],
      ),
    );
    expect(repaired.pageIds, ['pg_1', 'pg_lost_a', 'pg_lost_b']);
    expect(repaired.chapters.last.title, recoveredChapterTitle);
    expect(repaired.problems(), isEmpty);
    expect(repairs.single, contains('pg_lost_a'));

    // The repaired manifest survives being rebuilt from its outline (as a
    // save does) with every page.
    final outline = NotebookOutline.fromManifest(repaired);
    final rebuilt = outline.toManifest(
      files: {for (final e in repaired.pages.entries) e.key: e.value.file},
      revision: 1,
    );
    expect(rebuilt.pages.keys, unorderedEquals(repaired.pages.keys));
  });

  test('bookmarks to missing pages are dropped', () {
    final (repaired, _) = repairManifest(
      manifestWith(
        items: [const PageRef('pg_1')],
        entries: ['pg_1'],
        bookmarks: [
          const Bookmark(id: 'bm_ok', pageId: 'pg_1', title: 'ok'),
          const Bookmark(id: 'bm_bad', pageId: 'pg_ghost', title: 'no'),
        ],
      ),
    );
    expect(repaired.bookmarks.map((b) => b.id), ['bm_ok']);
  });

  test('page entry extras survive the outline round trip', () {
    final manifest = Manifest(
      id: 'nb',
      title: 'x',
      chapters: [
        Chapter(id: 'ch', title: 'x', items: [const PageRef('pg_1')]),
      ],
      pages: {
        'pg_1': const PageEntry(file: 'f', extra: {'syncedHash': 'abc'}),
      },
    );
    final rebuilt = NotebookOutline.fromManifest(manifest)
        .toManifest(files: {'pg_1': 'g'}, revision: 2);
    expect(rebuilt.pages['pg_1']!.extra, {'syncedHash': 'abc'});
  });
}
