/// Pin's Markdown parser ("like Obsidian": CommonMark plus `==highlight==`,
/// `$math$`, `[[wiki links]]`, `#tags`, `- [ ]` tasks, `^block-ids`).
///
/// Unlike a general Markdown library it keeps the exact source range of
/// every piece, including the syntax markers, which the live preview needs
/// to show or hide them. It never throws: any text is some Markdown.
library;

/// A source range `[start, end)`.
typedef MdRange = ({int start, int end});

enum MdBlockKind {
  heading,
  paragraph,
  list,
  quote,
  code,
  math,
  table,
  rule,

  /// `> [!teorema] Titolo` (Obsidian callout): a colored box with a name;
  /// its content is Markdown ([MdBlock.lines] without the `> `).
  callout,
}

/// One line of a block's content: the [content] range holds inline
/// Markdown; [marker] is the line's own syntax (`# `, `- `, `> `…).
final class MdLine {
  const new({required this.content, this.marker});
  final MdRange content;
  final MdRange? marker;
}

/// A list item line.
final class MdListItem {
  const new({
    required this.line,
    required this.indent,
    required this.ordered,
    this.number,
    this.task,
  });

  final MdLine line;

  /// Nesting level (0 = outermost), from the leading spaces.
  final int indent;
  final bool ordered;
  final int? number;

  /// `- [ ]` false, `- [x]` true, otherwise null.
  final bool? task;
}

final class MdBlock {
  const new({
    required this.kind,
    required this.range,
    this.lines = const [],
    this.level = 0,
    this.language,
    this.items = const [],
    this.rows = const [],
    this.calloutType,
    this.calloutColor,
    this.title,
  });

  final MdBlockKind kind;

  /// The whole block, markers included (no trailing line break).
  final MdRange range;

  /// Heading, paragraph, quote: content lines. Code and math: the lines
  /// between the fences, verbatim.
  final List<MdLine> lines;

  /// Heading level 1–6.
  final int level;

  /// Code block language (` ```python `).
  final String? language;

  final List<MdListItem> items;

  /// Table cells per row (the separator row is not included); the first row
  /// is the header.
  final List<List<MdRange>> rows;

  /// Callout type (`teorema`, `note`…), lower case.
  final String? calloutType;

  /// Callout color chosen with `[!type|color]`, lower case.
  final String? calloutColor;

  /// Callout title (may be empty: the type's name is shown).
  final MdRange? title;
}

/// An empty line that shows as vertical space: every blank line except the
/// one separating two blocks, so pressing Enter several times leaves room.
typedef MdBlankLine = MdRange;

enum MdStyle { bold, italic, strike, highlight, code, link, wikiLink, tag }

/// A piece of inline text with its styles. [marker] pieces are syntax
/// (`**`, `$`, `[[`…): hidden when formatted, dimmed while editing.
final class MdRun {
  const new({
    required this.range,
    this.styles = const {},
    this.marker = false,
    this.math = false,
    this.url,
  });

  final MdRange range;
  final Set<MdStyle> styles;
  final bool marker;

  /// The run is a formula's TeX (between `$` markers).
  final bool math;

  /// Link target (`[text](url)`, or the page of a `[[wiki link]]`).
  final String? url;
}

/// A parsed Markdown source.
final class MdDocument {
  new _(this.source, this.blocks);

  factory parse(String source) {
    final parser = _BlockParser(source);
    final blocks = parser.parse();
    return MdDocument._(source, blocks).._blankLines = parser.blankLines;
  }

  /// Blank lines that show as space (see [MdBlankLine]), in order.
  List<MdBlankLine> get blankLines => _blankLines;
  var _blankLines = const <MdBlankLine>[];

  final String source;
  final List<MdBlock> blocks;

  String text(MdRange r) => source.substring(r.start, r.end);

  /// Inline runs of [range], covering it completely.
  List<MdRun> inline(MdRange range) => _InlineParser(source).parse(range);

  /// Headings: level, title text and where they are.
  Iterable<({int level, String title, MdBlock block})> get headings sync* {
    for (final block in blocks) {
      if (block.kind == MdBlockKind.heading) {
        yield (
          level: block.level,
          title: text(block.lines.single.content)
              .replaceFirst(_blockIdPattern, '')
              .trim(),
          block: block,
        );
      }
    }
  }
}

// ---- Blocks ----

final _heading = RegExp(r'^(#{1,6})([ \t]+|$)');
final _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})[ \t]*([^`\s]*)');
final _rule = RegExp(r'^ {0,3}([-*_])([ \t]*\1){2,}[ \t]*$');
final _quote = RegExp(r'^ {0,3}> ?');
final _listItem = RegExp(r'^([ \t]*)([-*+]|\d{1,9}[.)])([ \t]+|$)');
final _callout = RegExp(
  r'^\[!([\p{L}\w-]+)(\|([\p{L}\w-]+))?\][+-]?[ \t]*',
  unicode: true,
);
final _task = RegExp(r'^\[([ xX])\][ \t]+');
final _tableSeparator = RegExp(r'^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$');

class _BlockParser {
  new(this.source) {
    var start = 0;
    while (true) {
      final end = source.indexOf('\n', start);
      if (end == -1) {
        _lines.add((start: start, end: source.length));
        break;
      }
      // A \r before \n is not part of the line's text.
      final textEnd = end > start && source.codeUnitAt(end - 1) == 0x0D
          ? end - 1
          : end;
      _lines.add((start: start, end: textEnd));
      start = end + 1;
    }
  }

  final String source;
  final _lines = <MdRange>[];

  String _text(int i) => source.substring(_lines[i].start, _lines[i].end);
  bool _blank(int i) => _text(i).trim().isEmpty;

  /// Blank lines shown as space (all but the first after a block).
  final blankLines = <MdRange>[];

  List<MdBlock> parse() {
    final blocks = <MdBlock>[];
    var i = 0;
    var afterBlock = false;
    while (i < _lines.length) {
      if (_blank(i)) {
        // The first blank line after a block only separates it from the
        // next one; the others are space the writer asked for.
        if (!afterBlock) blankLines.add(_lines[i]);
        afterBlock = false;
        i++;
        continue;
      }
      afterBlock = true;
      final (block, next) = _block(i);
      blocks.add(block);
      i = next;
    }
    return blocks;
  }

  MdRange _span(int first, int last) =>
      (start: _lines[first].start, end: _lines[last].end);

  (MdBlock, int) _block(int i) {
    final line = _text(i);

    if (_fence.firstMatch(line) case final fence?) {
      return _fenced(i, fence.group(1)!, fence.group(2)!);
    }
    if (line.trimLeft().startsWith(r'$$')) return _mathBlock(i);
    if (_heading.firstMatch(line) case final heading?) {
      final start = _lines[i].start;
      return (
        MdBlock(
          kind: MdBlockKind.heading,
          range: _lines[i],
          level: heading.group(1)!.length,
          lines: [
            MdLine(
              marker: (start: start, end: start + heading.end),
              content: (start: start + heading.end, end: _lines[i].end),
            ),
          ],
        ),
        i + 1,
      );
    }
    if (_rule.hasMatch(line)) {
      return (MdBlock(kind: MdBlockKind.rule, range: _lines[i]), i + 1);
    }
    if (_quote.hasMatch(line)) return _quoteBlock(i);
    if (_listItem.hasMatch(line)) return _list(i);
    if (line.contains('|') &&
        i + 1 < _lines.length &&
        _tableSeparator.hasMatch(_text(i + 1)) &&
        _text(i + 1).contains('-')) {
      return _table(i);
    }
    return _paragraph(i);
  }

  bool _startsOtherBlock(int i) {
    final line = _text(i);
    return _fence.hasMatch(line) ||
        line.trimLeft().startsWith(r'$$') ||
        _heading.hasMatch(line) ||
        _rule.hasMatch(line) ||
        _quote.hasMatch(line) ||
        _listItem.hasMatch(line);
  }

  (MdBlock, int) _paragraph(int first) {
    var last = first;
    while (last + 1 < _lines.length &&
        !_blank(last + 1) &&
        !_startsOtherBlock(last + 1)) {
      last++;
    }
    return (
      MdBlock(
        kind: MdBlockKind.paragraph,
        range: _span(first, last),
        lines: [for (var k = first; k <= last; k++) MdLine(content: _lines[k])],
      ),
      last + 1,
    );
  }

  (MdBlock, int) _fenced(int first, String fence, String language) {
    var last = first + 1;
    while (last < _lines.length && !_text(last).trimLeft().startsWith(fence)) {
      last++;
    }
    final closed = last < _lines.length;
    final end = closed ? last : _lines.length - 1;
    final isMath = language == 'math' || language == 'latex';
    return (
      MdBlock(
        kind: isMath ? MdBlockKind.math : MdBlockKind.code,
        range: _span(first, end),
        language: language.isEmpty ? null : language,
        lines: [
          for (var k = first + 1; k < (closed ? last : _lines.length); k++)
            MdLine(content: _lines[k]),
        ],
      ),
      end + 1,
    );
  }

  (MdBlock, int) _mathBlock(int first) {
    final line = _lines[first];
    final text = _text(first);
    final open = line.start + text.indexOf(r'$$');
    // `$$ x^2 $$` on one line.
    final closeOnSame = text.indexOf(r'$$', text.indexOf(r'$$') + 2);
    if (closeOnSame != -1) {
      return (
        MdBlock(
          kind: MdBlockKind.math,
          range: line,
          lines: [
            MdLine(content: (start: open + 2, end: line.start + closeOnSame)),
          ],
        ),
        first + 1,
      );
    }
    var last = first + 1;
    while (last < _lines.length && !_text(last).contains(r'$$')) {
      last++;
    }
    final closed = last < _lines.length;
    final end = closed ? last : _lines.length - 1;
    final content = <MdLine>[
      if (open + 2 < line.end)
        MdLine(content: (start: open + 2, end: line.end)),
      for (var k = first + 1; k < (closed ? last : _lines.length); k++)
        MdLine(content: _lines[k]),
      if (closed && _text(last).indexOf(r'$$') > 0)
        MdLine(
          content: (
            start: _lines[last].start,
            end: _lines[last].start + _text(last).indexOf(r'$$'),
          ),
        ),
    ];
    return (
      MdBlock(kind: MdBlockKind.math, range: _span(first, end), lines: content),
      end + 1,
    );
  }

  (MdBlock, int) _quoteBlock(int first) {
    var last = first;
    while (last + 1 < _lines.length && _quote.hasMatch(_text(last + 1))) {
      last++;
    }
    final firstMarker = _quote.firstMatch(_text(first))!;
    final head = _callout.firstMatch(_text(first).substring(firstMarker.end));
    if (head != null) {
      final start = _lines[first].start + firstMarker.end;
      return (
        MdBlock(
          kind: MdBlockKind.callout,
          range: _span(first, last),
          calloutType: head.group(1)!.toLowerCase(),
          calloutColor: head.group(3)?.toLowerCase(),
          title: (start: start + head.end, end: _lines[first].end),
          lines: [
            for (var k = first + 1; k <= last; k++)
              () {
                final marker = _quote.firstMatch(_text(k))!;
                final lineStart = _lines[k].start;
                return MdLine(
                  marker: (start: lineStart, end: lineStart + marker.end),
                  content: (start: lineStart + marker.end, end: _lines[k].end),
                );
              }(),
          ],
        ),
        last + 1,
      );
    }
    return (
      MdBlock(
        kind: MdBlockKind.quote,
        range: _span(first, last),
        lines: [
          for (var k = first; k <= last; k++)
            () {
              final marker = _quote.firstMatch(_text(k))!;
              final start = _lines[k].start;
              return MdLine(
                marker: (start: start, end: start + marker.end),
                content: (start: start + marker.end, end: _lines[k].end),
              );
            }(),
        ],
      ),
      last + 1,
    );
  }

  (MdBlock, int) _list(int first) {
    final items = <MdListItem>[];
    var last = first;
    var k = first;
    while (k < _lines.length) {
      final text = _text(k);
      final match = _listItem.firstMatch(text);
      if (match == null) break;
      final start = _lines[k].start;
      final spaces = match.group(1)!.replaceAll('\t', '    ').length;
      final bullet = match.group(2)!;
      final ordered = !'-*+'.contains(bullet);
      var contentStart = start + match.end;
      bool? task;
      final rest = text.substring(match.end);
      if (_task.firstMatch(rest) case final t?) {
        task = t.group(1) != ' ';
        contentStart += t.end;
      }
      items.add(
        MdListItem(
          line: MdLine(
            marker: (start: start, end: contentStart),
            content: (start: contentStart, end: _lines[k].end),
          ),
          indent: spaces ~/ 2,
          ordered: ordered,
          number: ordered
              ? int.tryParse(bullet.substring(0, bullet.length - 1))
              : null,
          task: task,
        ),
      );
      last = k;
      k++;
    }
    return (
      MdBlock(kind: MdBlockKind.list, range: _span(first, last), items: items),
      last + 1,
    );
  }

  (MdBlock, int) _table(int first) {
    var last = first + 1;
    while (last + 1 < _lines.length &&
        !_blank(last + 1) &&
        _text(last + 1).contains('|')) {
      last++;
    }
    List<MdRange> cells(int k) {
      final line = _lines[k];
      final text = _text(k);
      final result = <MdRange>[];
      var from = 0;
      var to = text.length;
      if (text.trimLeft().startsWith('|')) from = text.indexOf('|') + 1;
      if (text.trimRight().endsWith('|') && text.trimRight().length > from) {
        to = text.lastIndexOf('|');
      }
      var cellStart = from;
      for (var c = from; c <= to; c++) {
        final atPipe =
            c < to && text[c] == '|' && (c == 0 || text[c - 1] != r'\');
        if (c == to || atPipe) {
          result.add((start: line.start + cellStart, end: line.start + c));
          cellStart = c + 1;
        }
      }
      return result;
    }

    return (
      MdBlock(
        kind: MdBlockKind.table,
        range: _span(first, last),
        rows: [cells(first), for (var k = first + 2; k <= last; k++) cells(k)],
      ),
      last + 1,
    );
  }
}

// ---- Inline ----

/// Emphasis-like markers, longest first.
const _pairs = <(String, MdStyle)>[
  ('**', MdStyle.bold),
  ('__', MdStyle.bold),
  ('~~', MdStyle.strike),
  ('==', MdStyle.highlight),
  ('*', MdStyle.italic),
  ('_', MdStyle.italic),
];

final _tagPattern = RegExp(
  r'#[\p{L}\p{N}_/\-]*\p{L}[\p{L}\p{N}_/\-]*',
  unicode: true,
);
final _blockIdPattern = RegExp(r'[ \t]\^[A-Za-z0-9\-]+[ \t]*$');
final _wordChar = RegExp(r'[\p{L}\p{N}]', unicode: true);

class _InlineParser {
  new(this.source);

  final String source;
  final _runs = <MdRun>[];

  List<MdRun> parse(MdRange range) {
    var end = range.end;
    // A block id at the end (`text ^abc123`) is hidden syntax.
    final tail = source.substring(range.start, end);
    final id = _blockIdPattern.firstMatch(tail);
    if (id != null) end = range.start + id.start;
    _parse(range.start, end, const {});
    if (id != null) {
      _runs.add(MdRun(range: (start: end, end: range.end), marker: true));
    }
    return _runs;
  }

  void _text(int start, int end, Set<MdStyle> styles, {String? url}) {
    if (end > start) {
      _runs.add(
        MdRun(range: (start: start, end: end), styles: styles, url: url),
      );
    }
  }

  void _marker(int start, int end) {
    if (end > start) {
      _runs.add(MdRun(range: (start: start, end: end), marker: true));
    }
  }

  bool _isSpace(int i) =>
      i < 0 || i >= source.length || source[i].trim().isEmpty;

  void _parse(int start, int end, Set<MdStyle> styles) {
    var i = start;
    var plain = start;
    void flush(int to) {
      _text(plain, to, styles);
    }

    while (i < end) {
      final c = source[i];

      // Backslash escape: the backslash is syntax, the next char is text.
      if (c == r'\' && i + 1 < end && !_isSpace(i + 1)) {
        flush(i);
        _marker(i, i + 1);
        _text(i + 1, i + 2, styles);
        i += 2;
        plain = i;
        continue;
      }

      // `code`
      if (c == '`') {
        var ticks = 1;
        while (i + ticks < end && source[i + ticks] == '`') {
          ticks++;
        }
        final fence = '`' * ticks;
        final close = source.indexOf(fence, i + ticks);
        if (close != -1 && close + ticks <= end) {
          flush(i);
          _marker(i, i + ticks);
          _text(i + ticks, close, {...styles, MdStyle.code});
          _marker(close, close + ticks);
          i = close + ticks;
          plain = i;
          continue;
        }
      }

      // $math$ (not $$, not "$ 5", closing $ not before a digit)
      if (c == r'$' &&
          i + 1 < end &&
          source[i + 1] != r'$' &&
          !_isSpace(i + 1)) {
        var close = i + 1;
        while (close < end) {
          close = source.indexOf(r'$', close);
          if (close == -1 || close >= end) break;
          if (source[close - 1] != r'\' &&
              !_isSpace(close - 1) &&
              !(close + 1 < source.length &&
                  RegExp('[0-9]').hasMatch(source[close + 1]))) {
            break;
          }
          close++;
        }
        if (close != -1 && close < end) {
          flush(i);
          _marker(i, i + 1);
          _runs.add(MdRun(range: (start: i + 1, end: close), math: true));
          _marker(close, close + 1);
          i = close + 1;
          plain = i;
          continue;
        }
      }

      // [[wiki link]] or [[page|label]]
      if (source.startsWith('[[', i)) {
        final close = source.indexOf(']]', i + 2);
        if (close != -1 && close + 2 <= end && close > i + 2) {
          final inner = source.substring(i + 2, close);
          final bar = inner.indexOf('|');
          flush(i);
          if (bar == -1) {
            _marker(i, i + 2);
            _text(i + 2, close, {...styles, MdStyle.wikiLink}, url: inner);
          } else {
            _marker(i, i + 3 + bar);
            _text(i + 3 + bar, close, {
              ...styles,
              MdStyle.wikiLink,
            }, url: inner.substring(0, bar));
          }
          _marker(close, close + 2);
          i = close + 2;
          plain = i;
          continue;
        }
      }

      // [text](url)
      if (c == '[') {
        final closeText = source.indexOf('](', i + 1);
        if (closeText != -1 && closeText < end) {
          final closeUrl = source.indexOf(')', closeText + 2);
          if (closeUrl != -1 && closeUrl < end) {
            final url = source.substring(closeText + 2, closeUrl).trim();
            flush(i);
            _marker(i, i + 1);
            _parse(i + 1, closeText, {...styles, MdStyle.link});
            // The link style's runs need the url: set it on them.
            for (var r = _runs.length - 1; r >= 0; r--) {
              final run = _runs[r];
              if (run.range.start < i + 1) break;
              if (!run.marker && run.url == null) {
                _runs[r] = MdRun(
                  range: run.range,
                  styles: run.styles,
                  math: run.math,
                  url: url,
                );
              }
            }
            _marker(closeText, closeUrl + 1);
            i = closeUrl + 1;
            plain = i;
            continue;
          }
        }
      }

      // #tag (at a word start)
      if (c == '#' && (i == start || _isSpace(i - 1))) {
        final match = _tagPattern.matchAsPrefix(source, i);
        if (match != null && match.end <= end) {
          flush(i);
          _text(i, match.end, {...styles, MdStyle.tag});
          i = match.end;
          plain = i;
          continue;
        }
      }

      // **bold**, *italic*, ~~strike~~, ==highlight==
      var matched = false;
      for (final (marker, style) in _pairs) {
        if (!source.startsWith(marker, i) || styles.contains(style)) continue;
        final open = i + marker.length;
        if (open >= end || _isSpace(open)) continue;
        // `_` inside words (snake_case) is not emphasis.
        if (marker.startsWith('_') &&
            i > 0 &&
            _wordChar.hasMatch(source[i - 1])) {
          continue;
        }
        final close = _closing(marker, open, end);
        if (close == null) continue;
        flush(i);
        _marker(i, open);
        _parse(open, close, {...styles, style});
        _marker(close, close + marker.length);
        i = close + marker.length;
        plain = i;
        matched = true;
        break;
      }
      if (matched) continue;
      i++;
    }
    flush(end);
  }

  /// Where [marker] closes after [from] (before [end]), skipping code spans
  /// and math, or null.
  int? _closing(String marker, int from, int end) {
    var i = from;
    while (i < end) {
      final c = source[i];
      if (c == r'\') {
        i += 2;
        continue;
      }
      if (c == '`') {
        final close = source.indexOf('`', i + 1);
        if (close != -1 && close < end) {
          i = close + 1;
          continue;
        }
      }
      if (source.startsWith(marker, i) &&
          i > from &&
          !_isSpace(i - 1) &&
          // `**` is not the end of `*` (and the reverse).
          !(marker == '*' && source.startsWith('**', i)) &&
          !(marker == '_' && source.startsWith('__', i)) &&
          !(marker == '_' &&
              i + 1 < source.length &&
              _wordChar.hasMatch(source[i + 1])) &&
          i + marker.length <= end) {
        return i;
      }
      i++;
    }
    return null;
  }
}
