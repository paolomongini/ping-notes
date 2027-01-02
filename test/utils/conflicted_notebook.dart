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
/// merged: page 1 without doubts; page 2 with things in doubt, changed by one
/// only and as they were, in its text, strokes, texts and post-its; page 3
/// with a post-it moved by one and written by the other.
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
  MarkdownElement block(String id, double y, String source) => MarkdownElement(
    id: id,
    layout: MarkdownLayout.free,
    source: source,
    rect: PinRect(330, y, 200),
  );
  const black = 0xff222222, blue = 0xff1565c0, red = 0xffc62828;

  Future<Manifest> version({
    required String one,
    required String two,
    required String note,
    required double noteX,
    List<PinElement> onOne = const [],
    List<PinElement> onTwo = const [],
    required String todo,
    required String onlyOne,
    required String both,
    bool ipadNote = false,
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
        elements: [
          text('el_t2', two),
          wave('el_moved', 200, waveY, black),
          wave('el_same', 60, 420, black),
          block('el_todo', 400, todo),
          block('el_fixed', 450, '**Same on both:** room 12'),
          ...onTwo,
        ],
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
      for (final (id, color, source) in [
        ('pg_demo5', 0xffc8e6c9, 'The same on both'),
        ('pg_demo6', 0xfffff59d, onlyOne),
        ('pg_demo7', 0xffffccbc, both),
        if (ipadNote) ('pg_demo8', 0xffbbdefb, 'Added on the iPad'),
      ])
        PageData(
          id: id,
          size: const PageSize(140, 110),
          background: PatternBackground(color: color),
          elements: [text('el_$id', source)],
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
        'pg_demo2': [
          for (final (index, id) in [
            'pg_demo5',
            'pg_demo6',
            'pg_demo7',
          ].indexed)
            Attachment(
              pageId: id,
              kind: Attachment.postIt,
              x: 60 + index * 165,
              y: 700,
            ),
          if (ipadNote)
            const Attachment(
              pageId: 'pg_demo8',
              kind: Attachment.postIt,
              x: 400,
              y: 560,
            ),
        ],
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
  String second({
    String day = 'Monday',
    String chapters = '1 to 4',
    String added = '',
  }) =>
      '# 2. In doubt\n\nNotes of the same lesson, taken on both devices.\n\n'
      '- Room 12, second floor\n'
      '- The exam is on $day.\n'
      '- Bring the calculator\n'
      '- Study chapters $chapters\n'
      '- Results after one week$added\n\n'
      'Both also moved the long black line.';

  final base = await version(
    one: first,
    two: second(),
    note: 'Post-it',
    noteX: 60,
    todo: 'To do: call Anna',
    onlyOne: 'Books to return',
    both: 'Meet at 9',
  );
  final ipad = await version(
    one: '$first\n- milk (iPad)',
    two: second(
      day: 'Tuesday (iPad)',
      added: '\n- Ask for the old exams (iPad)',
    ),
    note: 'Post-it',
    noteX: 340,
    onOne: [wave('el_ipad', 80, 420, blue)],
    onTwo: [wave('el_ipad2', 60, 460, blue)],
    waveY: 520,
    todo: 'To do: call Anna at 5 (iPad)',
    onlyOne: 'Books to return',
    both: 'Meet at 10 (iPad)',
    ipadNote: true,
    revision: 2,
  );
  final computer = await version(
    one: '$first\n- coffee (computer)',
    two:
        '${second(day: 'Friday (computer)', chapters: '1 to 6 (computer)')}'
        '\n\nThis line was added only here.',
    note: 'Post-it\n\nwritten on the computer',
    noteX: 60,
    onOne: [wave('el_computer', 330, 420, red)],
    onTwo: [wave('el_computer2', 60, 500, red)],
    waveY: 640,
    todo: 'To do: write to Anna (computer)',
    onlyOne: 'Books to return\n\nby Thursday (computer)',
    both: 'Meet at 11 (computer)',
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
