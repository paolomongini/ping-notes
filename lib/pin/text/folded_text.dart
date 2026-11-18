/// Text prepared for searching, with a map back to the original.
///
/// - ligatures are split (`ﬁ` → `fi`);
/// - a word hyphenated at the end of a line is joined (`esem-\npio` →
///   `esempio`), and soft hyphens are dropped (pdfium marks a hyphen at the
///   end of a line as U+0002 and already removes the line break);
/// - runs of spaces and line breaks become one space;
/// - optionally lower case ([foldCase]) and without accents ([foldAccents]).
final class FoldedText {
  new _(this.text, this._origin, this._originEnd, this._sourceLength);

  factory(String source, {bool foldCase = true, bool foldAccents = true}) {
    final out = StringBuffer();
    final origin = <int>[];
    final originEnd = <int>[];
    var lastWasSpace = false;
    var i = 0;
    while (i < source.length) {
      final unit = source.codeUnitAt(i);
      final width = _isHighSurrogate(unit) && i + 1 < source.length ? 2 : 1;
      var char = source.substring(i, i + width);

      if (unit == 0xAD || unit == 0x02) {
        // Soft hyphen: never part of a word.
        i++;
        continue;
      }
      if (_isHyphen(unit) && _joinsLines(source, i)) {
        i = source.indexOf('\n', i) + 1;
        while (i < source.length && source.codeUnitAt(i) == 0x20) {
          i++;
        }
        continue;
      }
      if (_isSpace(unit)) {
        if (!lastWasSpace) {
          out.write(' ');
          origin.add(i);
          originEnd.add(i + width);
          lastWasSpace = true;
        }
        i += width;
        continue;
      }
      lastWasSpace = false;
      char = _ligatures[char] ?? char;
      if (foldCase) char = char.toLowerCase();
      if (foldAccents) char = _foldAccents(char);
      for (var k = 0; k < char.length; k++) {
        origin.add(i);
        originEnd.add(i + width);
      }
      out.write(char);
      i += width;
    }
    return FoldedText._(out.toString(), origin, originEnd, source.length);
  }

  /// The prepared text.
  final String text;

  /// [text]`[k]` comes from the source characters `[_origin[k], _originEnd[k])`.
  final List<int> _origin;
  final List<int> _originEnd;
  final int _sourceLength;

  /// The source range of the folded range `[start, end)`.
  (int, int) toSource(int start, int end) {
    if (start >= text.length) return (_sourceLength, _sourceLength);
    final from = _origin[start];
    if (end <= start) return (from, from);
    return (from, _originEnd[end - 1]);
  }

  static bool _isHighSurrogate(int u) => u >= 0xD800 && u <= 0xDBFF;

  static bool _isSpace(int u) =>
      u == 0x20 ||
      u == 0x0A ||
      u == 0x0D ||
      u == 0x09 ||
      u == 0xA0 ||
      (u >= 0x2000 && u <= 0x200B) ||
      u == 0x3000;

  static bool _isHyphen(int u) => u == 0x2D || u == 0x2010 || u == 0x2011;

  /// A hyphen right before a line break, between letters, with a lower-case
  /// letter after the break: `esem-\npio`.
  static bool _joinsLines(String s, int i) {
    if (i == 0 || !_letter.hasMatch(s[i - 1])) return false;
    var j = i + 1;
    while (j < s.length && (s[j] == ' ' || s[j] == '\r')) {
      j++;
    }
    if (j >= s.length || s[j] != '\n') return false;
    j++;
    while (j < s.length && s[j] == ' ') {
      j++;
    }
    return j < s.length && _lower.hasMatch(s[j]);
  }

  static final _letter = RegExp(r'\p{L}', unicode: true);
  static final _lower = RegExp(r'\p{Ll}', unicode: true);

  static const _ligatures = {
    'ﬀ': 'ff',
    'ﬁ': 'fi',
    'ﬂ': 'fl',
    'ﬃ': 'ffi',
    'ﬄ': 'ffl',
    'ﬅ': 'st',
    'ﬆ': 'st',
    'Ĳ': 'IJ',
    'ĳ': 'ij',
    'Œ': 'OE',
    'œ': 'oe',
    'Æ': 'AE',
    'æ': 'ae',
    'ß': 'ss',
  };

  static String _foldAccents(String char) {
    if (char.length != 1) return char;
    final unit = char.codeUnitAt(0);
    if (unit < 0xC0 || unit > 0x17F) return char;
    final folded = _accentTable[unit - 0xC0];
    return folded == '·' ? char : folded;
  }

  /// Base letters of U+00C0..U+017F; `·` = keep as is.
  static const _accentTable =
      // C0..FF
      'AAAAAAACEEEEIIII'
      'DNOOOOO·OUUUUYTs'
      'aaaaaaaceeeeiiii'
      'dnooooo·ouuuuyty'
      // 100..17F
      'AaAaAaCcCcCcCcDd'
      'DdEeEeEeEeEeGgGg'
      'GgGgHhHhIiIiIiIi'
      'IiJjJjKkkLlLlLlL'
      'lLlNnNnNnnNnOoOo'
      'OoOoRrRrRrSsSsSs'
      'SsTtTtTtUuUuUuUu'
      'UuUuWwYyYZzZzZzs';
}
