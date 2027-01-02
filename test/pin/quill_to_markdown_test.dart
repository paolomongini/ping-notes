import 'package:flutter_test/flutter_test.dart';
import 'package:ping_notes/pin/import/quill_to_markdown.dart';

String md(List<Map<String, Object?>> delta) => quillToMarkdown(delta).markdown;

Map<String, Object?> t(String text, [Map<String, Object?>? attributes]) => {
  'insert': text,
  'attributes': ?attributes,
};

void main() {
  test('plain paragraphs are separated by a blank line', () {
    expect(md([t('Uno\nDue\n')]), 'Uno\n\nDue\n');
  });

  test('blank Quill lines do not pile up', () {
    expect(md([t('Uno\n\n\nDue\n')]), 'Uno\n\nDue\n');
  });

  test('headers', () {
    expect(
      md([
        t('Titolo'),
        t('\n', {'header': 1}),
        t('Sotto'),
        t('\n', {'header': 3}),
      ]),
      '# Titolo\n\n### Sotto\n',
    );
  });

  test('inline styles keep spaces outside the markers', () {
    expect(
      md([
        t('a '),
        t('grassetto ', {'bold': true}),
        t('e '),
        t('corsivo', {'italic': true}),
        t(' '),
        t('via', {'strike': true}),
        t(' '),
        t('sotto', {'underline': true}),
        t('\n'),
      ]),
      'a **grassetto** e *corsivo* ~~via~~ <u>sotto</u>\n',
    );
  });

  test('bold italic link and inline code', () {
    expect(
      md([
        t('tutto', {'bold': true, 'italic': true}),
        t(' '),
        t('sito', {'link': 'https://example.org'}),
        t(' '),
        t('x*y', {'code': true}),
        t('\n'),
      ]),
      '***tutto*** [sito](https://example.org) `x*y`\n',
    );
  });

  test('lists: bullets, numbering restarts, nesting, checkboxes', () {
    expect(
      md([
        t('a'),
        t('\n', {'list': 'bullet'}),
        t('b'),
        t('\n', {'list': 'bullet', 'indent': 1}),
        t('fra'),
        t('\n'),
        t('uno'),
        t('\n', {'list': 'ordered'}),
        t('dentro'),
        t('\n', {'list': 'ordered', 'indent': 1}),
        t('dentro due'),
        t('\n', {'list': 'ordered', 'indent': 1}),
        t('due'),
        t('\n', {'list': 'ordered'}),
        t('fatto'),
        t('\n', {'list': 'checked'}),
        t('da fare'),
        t('\n', {'list': 'unchecked'}),
      ]),
      '- a\n'
      '    - b\n'
      '\n'
      'fra\n'
      '\n'
      '1. uno\n'
      '    1. dentro\n'
      '    2. dentro due\n'
      '2. due\n'
      '- [x] fatto\n'
      '- [ ] da fare\n',
    );
  });

  test('quotes and code blocks', () {
    expect(
      md([
        t('citazione'),
        t('\n', {'blockquote': true}),
        t('x = 1'),
        t('\n', {'code-block': true}),
        t('y = *x'),
        t('\n', {'code-block': true}),
        t('dopo\n'),
      ]),
      '> citazione\n'
      '\n'
      '```\n'
      'x = 1\n'
      'y = *x\n'
      '```\n'
      '\n'
      'dopo\n',
    );
  });

  test('formulas become math', () {
    expect(
      md([
        t('Vale '),
        {
          'insert': {'formula': r'e^{i\pi}+1=0'},
        },
        t('\n'),
      ]),
      'Vale \$e^{i\\pi}+1=0\$\n',
    );
  });

  test('plain text that looks like Markdown or math is escaped', () {
    expect(
      md([t('# non titolo\n- non lista\n1. no\ncosta \$5 * 2_x\n')]),
      '\\# non titolo\n'
      '\n'
      '\\- non lista\n'
      '\n'
      '1\\. no\n'
      '\n'
      'costa \\\$5 \\* 2\\_x\n',
    );
  });

  test('formatting Markdown cannot express is reported', () {
    final result = quillToMarkdown([
      t('rosso', {'color': '#ff0000', 'size': 'large', 'bold': true}),
      t('\n', {'align': 'center'}),
      {
        'insert': {'image': 'x.png'},
      },
    ]);
    expect(result.markdown, '**rosso**\n');
    expect(result.lost, {'color', 'size', 'align', 'embed:image'});
  });

  test('inline formatting across a line break is not reported lost', () {
    final result = quillToMarkdown([
      t('a\nb', {'code': true}),
      t('\n'),
    ]);
    expect(result.markdown, '`a`\n\n`b`\n');
    expect(result.lost, isEmpty);
  });

  test('indented text stays a paragraph, not a code block', () {
    expect(
      md([t('Uno\n    rientrato *x*\n\tcon tab\n')]),
      'Uno\n\n\u00a0\u00a0\u00a0\u00a0rientrato \\*x\\*\n\n'
      '\u00a0\u00a0\u00a0\u00a0con tab\n',
    );
  });

  test('text without a final newline is kept', () {
    expect(md([t('ultima')]), 'ultima\n');
  });

  test('empty delta gives empty Markdown', () {
    expect(md([]), '');
    expect(md([t('\n')]), '');
  });
}
