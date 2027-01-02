import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/editor/markdown_editing.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_parser.dart';
import 'package:ping_notes/pin/elements/markdown/md_source_style.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';

/// The visible (non-marker) runs of [source]'s first block, as
/// `text:styles` strings, for compact expectations.
List<String> runs(String source) {
  final doc = MdDocument.parse(source);
  final block = doc.blocks.first;
  final range = switch (block.kind) {
    MdBlockKind.list => block.items.first.line.content,
    _ => block.lines.first.content,
  };
  return [
    for (final run in doc.inline(range))
      if (!run.marker)
        '${doc.text(run.range)}'
            '${run.math ? ':math' : ''}'
            '${run.styles.isEmpty ? '' : ':${(run.styles.map((s) => s.name).toList()..sort()).join('+')}'}',
  ];
}

/// The marker runs, as text.
List<String> markers(String source) {
  final doc = MdDocument.parse(source);
  final block = doc.blocks.first;
  return [
    for (final run in doc.inline(block.lines.first.content))
      if (run.marker) doc.text(run.range),
  ];
}

void main() {
  group('blocks', () {
    test('kinds and exact ranges', () {
      const source =
          '# Titolo\n'
          '\n'
          'Primo paragrafo\n'
          'continua qui.\n'
          '\n'
          '- uno\n'
          '  - due\n'
          '1. primo\n'
          '\n'
          '> citazione\n'
          '> due righe\n'
          '\n'
          '```python\n'
          'print(1)\n'
          '```\n'
          '\n'
          r'$$'
          '\n'
          r'x^2'
          '\n'
          r'$$'
          '\n'
          '\n'
          '| a | b |\n'
          '|---|---|\n'
          '| 1 | 2 |\n'
          '\n'
          '---\n';
      final doc = MdDocument.parse(source);
      expect(doc.blocks.map((b) => b.kind), [
        MdBlockKind.heading,
        MdBlockKind.paragraph,
        MdBlockKind.list,
        MdBlockKind.quote,
        MdBlockKind.code,
        MdBlockKind.math,
        MdBlockKind.table,
        MdBlockKind.rule,
      ]);
      final heading = doc.blocks[0];
      expect(heading.level, 1);
      expect(doc.text(heading.lines.single.marker!), '# ');
      expect(doc.text(heading.lines.single.content), 'Titolo');
      expect(doc.text(doc.blocks[1].range), 'Primo paragrafo\ncontinua qui.');
      final list = doc.blocks[2];
      expect(list.items.map((i) => i.indent), [0, 1, 0]);
      expect(list.items.last.ordered, isTrue);
      expect(list.items.last.number, 1);
      expect(doc.text(doc.blocks[3].lines[1].content), 'due righe');
      expect(doc.blocks[4].language, 'python');
      expect(doc.text(doc.blocks[4].lines.single.content), 'print(1)');
      expect(doc.text(doc.blocks[5].lines.single.content), 'x^2');
      final table = doc.blocks[6];
      expect(table.rows, hasLength(2));
      expect(table.rows.first.map((c) => doc.text(c).trim()), ['a', 'b']);
      expect(table.rows.last.map((c) => doc.text(c).trim()), ['1', '2']);
      // Ranges are exact: every block is the text between its lines.
      for (final block in doc.blocks) {
        expect(
          source.substring(block.range.start, block.range.end).trim(),
          isNotEmpty,
        );
      }
    });

    test('tasks, one-line math, unclosed fences, CRLF', () {
      final doc = MdDocument.parse(
        '- [ ] da fare\n- [x] fatto\n\n\$\$ a+b \$\$\n\n```\nnon chiuso',
      );
      expect(doc.blocks[0].items.map((i) => i.task), [false, true]);
      expect(doc.text(doc.blocks[0].items.first.line.content), 'da fare');
      expect(doc.text(doc.blocks[1].lines.single.content).trim(), 'a+b');
      expect(doc.blocks[2].kind, MdBlockKind.code);
      expect(doc.text(doc.blocks[2].lines.single.content), 'non chiuso');

      final crlf = MdDocument.parse('# A\r\nB\r\n');
      expect(crlf.text(crlf.blocks[0].lines.single.content), 'A');
      expect(crlf.text(crlf.blocks[1].range), 'B');
    });

    test('headings for the sidebar', () {
      final doc = MdDocument.parse('# Uno\ntesto\n## Due ^abc\n### Tre');
      expect(doc.headings.map((h) => (h.level, h.title)), [
        (1, 'Uno'),
        (2, 'Due'),
        (3, 'Tre'),
      ]);
    });

    test('any text parses; empty text has no blocks', () {
      expect(MdDocument.parse('').blocks, isEmpty);
      expect(MdDocument.parse('\n\n  \n').blocks, isEmpty);
      for (final weird in [
        '#',
        '***',
        '|',
        '- ',
        '>',
        '\$\$',
        '`',
        '[[',
        '**',
      ]) {
        expect(() => MdDocument.parse(weird), returnsNormally, reason: weird);
      }
    });
  });

  group('blank lines and callouts', () {
    test('every blank line shows as a line of space', () {
      final doc = MdDocument.parse('a\n\n\n\nb\n\n\n');
      expect(doc.blocks, hasLength(2));
      // Lines: a(0) ''(2) ''(3) ''(4) b(5) ''(7) ''(8) ''(9): every
      // empty line is a line, as on a notebook page.
      expect(doc.blankLines.map((r) => r.start), [2, 3, 4, 7, 8, 9]);
      expect(MdDocument.parse('\n\nx').blankLines, hasLength(2));
    });

    test('callouts: type, color, title, Markdown content', () {
      final doc = MdDocument.parse(
        '> [!Teorema|rosso] Pitagora\n> \$a^2+b^2=c^2\$\n> - uno',
      );
      final block = doc.blocks.single;
      expect(block.kind, MdBlockKind.callout);
      expect(block.calloutType, 'teorema');
      expect(block.calloutColor, 'rosso');
      expect(doc.text(block.title!), 'Pitagora');
      expect(block.lines.map((l) => doc.text(l.content)), [
        '\$a^2+b^2=c^2\$',
        '- uno',
      ]);
      expect(
        MdDocument.parse('> [!nota]').blocks.single.kind,
        MdBlockKind.callout,
      );
      expect(
        MdDocument.parse('> citazione').blocks.single.kind,
        MdBlockKind.quote,
      );
    });
  });

  group('inline', () {
    test('emphasis, nested, with markers kept apart', () {
      expect(runs('a **b *c* d** e'), [
        'a ',
        'b :bold',
        'c:bold+italic',
        ' d:bold',
        ' e',
      ]);
      expect(markers('a **b** e'), ['**', '**']);
      expect(runs('~~via~~ e ==giallo=='), [
        'via:strike',
        ' e ',
        'giallo:highlight',
      ]);
    });

    test('not emphasis: spaces, snake_case, unclosed', () {
      expect(runs('2 * 3 * 4'), ['2 * 3 * 4']);
      expect(runs('nome_di_variabile'), ['nome_di_variabile']);
      expect(runs('**aperto'), ['**aperto']);
    });

    test('code and math hide what is inside', () {
      expect(runs('`**x**` e \$a*b*c\$'), ['**x**:code', ' e ', 'a*b*c:math']);
      expect(markers('\$x^2\$'), [r'$', r'$']);
    });

    test('a dollar that is not math', () {
      expect(runs('costa \$5 e \$10'), ['costa \$5 e \$10']);
      expect(runs('da \$ 5 a 6 \$'), ['da \$ 5 a 6 \$']);
    });

    test('links, wiki links, tags, escapes', () {
      final doc = MdDocument.parse(
        '[sito](https://x.org) [[Analisi|libro]] #fisica \\*no\\*',
      );
      final all = doc.inline(doc.blocks.first.lines.first.content);
      final link = all.firstWhere((r) => r.styles.contains(MdStyle.link));
      expect(doc.text(link.range), 'sito');
      expect(link.url, 'https://x.org');
      final wiki = all.firstWhere((r) => r.styles.contains(MdStyle.wikiLink));
      expect(doc.text(wiki.range), 'libro');
      expect(wiki.url, 'Analisi');
      final tag = all.firstWhere((r) => r.styles.contains(MdStyle.tag));
      expect(doc.text(tag.range), '#fisica');
      expect(runs('\\*no\\*'), ['*', 'no', '*']);
      expect(runs('il #1 in classifica'), ['il #1 in classifica']);
    });

    test('a block id at the end is hidden syntax', () {
      expect(runs('Un paragrafo ^abc123'), ['Un paragrafo']);
      expect(markers('Un paragrafo ^abc123'), [' ^abc123']);
    });

    test('runs cover the range exactly, in order', () {
      const source = 'a **b** `c` \$d\$ [[e]] #f [g](h) ==i== ^j1';
      final doc = MdDocument.parse(source);
      final all = doc.inline(doc.blocks.first.lines.first.content);
      var at = 0;
      for (final run in all) {
        expect(run.range.start, at, reason: 'gap or overlap at $at');
        at = run.range.end;
      }
      expect(at, source.length);
    });
  });

  group('element', () {
    test('font size: saved, read back, optional', () {
      const element = MarkdownElement(
        id: 'el_1',
        layout: MarkdownLayout.flow,
        source: '# A',
        fontSize: 14,
      );
      final json = element.toJson();
      expect(json['fontSize'], 14);
      final back = standardElements.decode(json) as MarkdownElement;
      expect(back.fontSize, 14);
      expect(back.toJson(), json);
      final plain = standardElements.decode(
        const MarkdownElement(
          id: 'el_2',
          layout: MarkdownLayout.flow,
          source: 'x',
        ).toJson(),
      ) as MarkdownElement;
      expect(plain.fontSize, isNull);
      expect(plain.effectiveFontSize, 11);
      expect(plain.copyWith(source: 'y').fontSize, isNull);
      expect(back.copyWith(source: 'y').fontSize, 14);
    });

    test('a font size out of range keeps the element unchanged', () {
      for (final bad in [0, -3, 500, 'grande']) {
        final json = {
          ...const MarkdownElement(
            id: 'el_1',
            layout: MarkdownLayout.flow,
            source: 'x',
          ).toJson(),
          'fontSize': bad,
        };
        final decoded = standardElements.decode(json);
        expect(decoded, isA<UnknownElement>(), reason: '$bad');
        expect(decoded.toJson(), json);
      }
    });
  });

  group('editor regressions', () {
    testWidgets('a table starting with "-" can be written', (tester) async {
      final controller = MarkdownSourceController(text: '--|--\n--|--');
      addTearDown(controller.dispose);
      late TextSpan span;
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            span = controller.buildTextSpan(
              context: context,
              withComposing: false,
            );
            return const SizedBox();
          },
        ),
      );
      expect(span.toPlainText(), '--|--\n--|--');
    });

    test('a free block fits on a page narrower than a block', () async {
      final notebook = OpenNotebook(
        outline: NotebookOutline(
          id: 'nb',
          title: 't',
          chapters: [
            Chapter(id: 'ch', title: 't', items: [const PageRef('pg')]),
          ],
        ),
        loadPage: (id) async =>
            PageData(id: id, size: const PageSize(150, 200)),
        knownPageSizes: {'pg': const PageSize(150, 200)},
      );
      await notebook.page('pg');
      final editing = MarkdownEditing(notebook: notebook);
      editing.create('pg', at: const Offset(100, 100));
      final block =
          notebook.loadedPage('pg')!.elements.single as MarkdownElement;
      expect(block.rect!.width, lessThanOrEqualTo(150));
      expect(block.rect!.x + block.rect!.width, lessThanOrEqualTo(150));
      editing.dispose();
    });
  });
}
