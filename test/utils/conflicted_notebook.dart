import 'dart:io';
import 'dart:typed_data';

import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/merge/notebook_merge.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// Writes in [root] a notebook changed by an iPad and by a computer, already
/// merged: page 1 without doubts, page 2 in doubt (one line of its text, and
/// a stroke both moved), page 3 with a post-it moved by one and written by
/// the other.
Future<void> makeConflictedNotebook(
  Directory root, {
  required String title,
}) async {
  final directory = await NotebookDirectory.prepare(root);

  MarkdownElement text(String id, String source) =>
      MarkdownElement(id: id, layout: MarkdownLayout.flow, source: source);
  StrokeElement wave(String id, double x, double y, int color) => StrokeElement(
    id: id,
    tool: 'ballpointPen',
    color: color,
    size: 2.5,
    points: Float32List.fromList([
      for (var i = 0; i <= 30; i++) ...[
        x + i * 5,
        y + (i % 6 < 3 ? i % 6 : 6 - i % 6) * 5,
        0.5,
      ],
    ]),
  );
  const black = 0xff222222, blue = 0xff1565c0, red = 0xffc62828;

  Future<Manifest> version({
    required String one,
    required String two,
    required String note,
    required double noteX,
    List<PinElement> onOne = const [],
    double waveY = 420,
    int revision = 1,
  }) async {
    final pages = [
      PageData(
        id: 'pg_demo1',
        size: PageSize.a4Portrait,
        elements: [text('el_t1', one), ...onOne],
      ),
      PageData(
        id: 'pg_demo2',
        size: PageSize.a4Portrait,
        elements: [text('el_t2', two), wave('el_moved', 200, waveY, black)],
      ),
      PageData(
        id: 'pg_demo3',
        size: PageSize.a4Portrait,
        elements: [
          text(
            'el_t3',
            '# 3. Post-it\n\nThe iPad moved the post-it to the right, the '
                'computer wrote on it. Both stay, and nothing is in doubt.',
          ),
        ],
      ),
      PageData(
        id: 'pg_demo4',
        size: const PageSize(170, 150),
        background: const PatternBackground(color: 0xfffff59d),
        elements: [text('el_t4', note)],
      ),
    ];
    return Manifest(
      id: 'nb_${title.hashCode.toUnsigned(32).toRadixString(16)}',
      title: title,
      revision: revision,
      chapters: [
        Chapter(
          id: 'ch_demo',
          title: title,
          items: const [
            PageRef('pg_demo1'),
            PageRef('pg_demo2'),
            PageRef('pg_demo3'),
          ],
        ),
      ],
      pages: {
        for (final page in pages)
          page.id: PageEntry(
            file: await directory.writePage(page),
            size: page.size,
          ),
      },
      attachments: {
        'pg_demo3': [
          Attachment(
            pageId: 'pg_demo4',
            kind: Attachment.postIt,
            x: noteX,
            y: 260,
          ),
        ],
      },
    );
  }

  const first =
      '# 1. Merged by itself\n\nThe iPad drew in blue, the computer in red. '
      'Each added a line to the list.\n\n- bread';
  String second(String day) =>
      '# 2. In doubt\n\nThe two devices changed the same line:\n\n'
      'The exam is on $day.\n\nBoth also moved the black line.';

  final base = await version(
    one: first,
    two: second('Monday'),
    note: 'Post-it',
    noteX: 60,
  );
  final ipad = await version(
    one: '$first\n- milk (iPad)',
    two: second('Tuesday (iPad)'),
    note: 'Post-it',
    noteX: 340,
    onOne: [wave('el_ipad', 80, 420, blue)],
    waveY: 520,
    revision: 2,
  );
  final computer = await version(
    one: '$first\n- coffee (computer)',
    two: '${second('Friday (computer)')}\n\nThis line was added only here.',
    note: 'Post-it\n\nwritten on the computer',
    noteX: 60,
    onOne: [wave('el_computer', 330, 420, red)],
    waveY: 640,
    revision: 2,
  );

  final now = DateTime.now().toUtc();
  final merged = await mergeNotebooks(
    base: base,
    ours: computer,
    theirs: ipad,
    oursFrom: (
      device: 'Linux',
      time: now.subtract(const Duration(minutes: 12)),
    ),
    theirsFrom: (
      device: 'iPad',
      time: now.subtract(const Duration(minutes: 10)),
    ),
    now: now,
    readPage: (id, file) =>
        directory.readPage(id, PageEntry(file: file), standardElements),
  );
  for (final page in merged.pages) {
    await directory.writePage(page);
  }
  await directory.commit(merged.manifest);
}
