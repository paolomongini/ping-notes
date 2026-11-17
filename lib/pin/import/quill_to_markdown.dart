/// Converts a Quill delta (Saber's typed text) to Markdown.
///
/// Kept: headers, bold, italic, strikethrough, underline (as `<u>`), inline
/// code, links, bullet/numbered/check lists with nesting, quotes, code blocks
/// and formulas. Lost (reported in [QuillConversion.lost]): colors, sizes,
/// fonts, alignment and other formatting Markdown cannot express, and
/// embeds other than formulas.
library;

final class QuillConversion {
  const new(this.markdown, this.lost);

  final String markdown;

  /// Names of the Quill attributes or embeds that could not be kept.
  final Set<String> lost;
}

const _inlineKept = {'bold', 'italic', 'strike', 'underline', 'code', 'link'};
const _blockKept = {'header', 'list', 'blockquote', 'code-block', 'indent'};

QuillConversion quillToMarkdown(List<Object?> delta) {
  final lost = <String>{};
  final lines = <_Line>[];
  var segments = <_Segment>[];

  for (final op in delta) {
    if (op is! Map) continue;
    final insert = op['insert'];
    final attributes =
        (op['attributes'] as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{};

    if (insert is Map) {
      final formula = insert['formula'];
      if (formula is String) {
        segments.add(_Segment.formula(formula));
      } else {
        lost.addAll(insert.keys.map((k) => 'embed:$k'));
      }
      continue;
    }
    if (insert is! String) continue;

    final parts = insert.split('\n');
    for (var i = 0; i < parts.length; i++) {
      if (parts[i].isNotEmpty) {
        for (final key in attributes.keys) {
          if (!_inlineKept.contains(key)) lost.add(key);
        }
        segments.add(_Segment(parts[i], attributes));
      }
      final endsLine = i < parts.length - 1;
      if (endsLine) {
        // Inline formatting spanning a line break also sits on the newline;
        // only formatting that is neither inline nor a kept block is lost.
        for (final key in attributes.keys) {
          if (!_blockKept.contains(key) && !_inlineKept.contains(key)) {
            lost.add(key);
          }
        }
        lines.add(_Line(segments, attributes));
        segments = [];
      }
    }
  }
  if (segments.isNotEmpty) lines.add(_Line(segments, const {}));

  return QuillConversion(_render(lines), lost);
}

final class _Segment {
  new(this.text, this.attributes) : isFormula = false;
  new formula(this.text) : attributes = const {}, isFormula = true;

  final String text;
  final Map<String, Object?> attributes;
  final bool isFormula;
}

final class _Line {
  new(this.segments, this.attributes);

  final List<_Segment> segments;
  final Map<String, Object?> attributes;

  String? get list => attributes['list'] as String?;
  bool get isCode => attributes['code-block'] != null;
  bool get isEmpty => segments.isEmpty;
  int get indent => (attributes['indent'] as num?)?.toInt() ?? 0;
}

String _render(List<_Line> lines) {
  final out = StringBuffer();
  _Line? previous;
  var inCode = false;
  final listCounters = <int, int>{};

  for (final line in lines) {
    if (line.isCode) {
      if (!inCode) {
        if (out.isNotEmpty) out.write('\n');
        final language = line.attributes['code-block'];
        out.write('```${language is String ? language : ''}\n');
        inCode = true;
      }
      out.write('${line.segments.map((s) => s.text).join()}\n');
      previous = line;
      continue;
    }
    if (inCode) {
      out.write('```\n');
      inCode = false;
    }
    if (line.isEmpty && line.list == null) {
      // Quill blank lines only separate paragraphs, which Markdown does anyway.
      previous = line;
      listCounters.clear();
      continue;
    }

    final bothList = line.list != null && previous?.list != null;
    if (out.isNotEmpty && !bothList) out.write('\n');
    if (line.list == null) listCounters.clear();

    out
      ..write(_blockPrefix(line, listCounters))
      ..write(_inline(line.segments, atLineStart: true))
      ..write('\n');
    previous = line;
  }
  if (inCode) out.write('```\n');
  return out.toString();
}

String _blockPrefix(_Line line, Map<int, int> listCounters) {
  final header = line.attributes['header'];
  if (header is num) return '${'#' * header.toInt().clamp(1, 6)} ';

  final quote = line.attributes['blockquote'] == true ? '> ' : '';
  final list = line.list;
  if (list == null) return quote;

  final indent = '    ' * line.indent;
  listCounters.removeWhere((level, _) => level > line.indent);
  switch (list) {
    case 'ordered':
      final n = listCounters[line.indent] =
          (listCounters[line.indent] ?? 0) + 1;
      return '$quote$indent$n. ';
    case 'checked':
      return '$quote$indent- [x] ';
    case 'unchecked':
      return '$quote$indent- [ ] ';
    default:
      return '$quote$indent- ';
  }
}

String _inline(List<_Segment> segments, {required bool atLineStart}) {
  final out = StringBuffer();
  for (final (index, segment) in segments.indexed) {
    if (segment.isFormula) {
      out.write('\$${segment.text}\$');
      continue;
    }
    final a = segment.attributes;
    if (a['code'] == true) {
      final fence = segment.text.contains('`') ? '``' : '`';
      out.write('$fence${segment.text}$fence');
      continue;
    }

    var text = _escape(segment.text, atLineStart: atLineStart && index == 0);
    // Markdown emphasis must not start or end with a space: keep the spaces
    // outside the markers.
    final leading = RegExp(r'^\s*').stringMatch(text)!;
    final trailing = RegExp(r'\s*$')
        .stringMatch(text.substring(leading.length))!;
    text = text.substring(leading.length, text.length - trailing.length);
    if (text.isEmpty) {
      out.write(leading + trailing);
      continue;
    }

    if (a['bold'] == true) text = '**$text**';
    if (a['italic'] == true) text = '*$text*';
    if (a['strike'] == true) text = '~~$text~~';
    if (a['underline'] == true) text = '<u>$text</u>';
    final link = a['link'];
    if (link is String) text = '[$text]($link)';
    out.write('$leading$text$trailing');
  }
  return out.toString();
}

/// Escapes characters that would otherwise turn plain text into Markdown
/// (or math, for `$`).
String _escape(String text, {required bool atLineStart}) {
  var escaped = text.replaceAllMapped(
    RegExp(r'[\\`*_\[\]$<>~|]'),
    (m) => '\\${m[0]}',
  );
  if (atLineStart) {
    // Leading spaces would turn the paragraph into an indented code block;
    // non-breaking spaces look the same but are not indentation.
    escaped = escaped.replaceFirstMapped(
      RegExp(r'^[ \t]+'),
      (m) => m[0]!.replaceAll('\t', '    ').replaceAll(' ', '\u00a0'),
    );
    // A backslash only escapes punctuation: `\#` works, `\1.` would not,
    // so numbered-list lookalikes escape the dot instead (`1\.`).
    escaped = escaped
        .replaceFirstMapped(
          RegExp(r'^(\s*)([#+\-=])'),
          (m) => '${m[1]}\\${m[2]}',
        )
        .replaceFirstMapped(RegExp(r'^(\s*\d+)\.'), (m) => '${m[1]}\\.');
  }
  return escaped;
}
