import 'package:ping_notes/pin/text/folded_text.dart';

/// Search options, as in VS Code: Aa, ab, .*
final class SearchOptions {
  const new({
    this.caseSensitive = false,
    this.wholeWord = false,
    this.regex = false,
  });

  /// Aa: distinguishes case. Off also ignores accents (`citta` = `città`).
  final bool caseSensitive;

  /// ab: matches whole words only.
  final bool wholeWord;

  /// .*: the query is a regular expression.
  final bool regex;

  SearchOptions copyWith({bool? caseSensitive, bool? wholeWord, bool? regex}) =>
      SearchOptions(
        caseSensitive: caseSensitive ?? this.caseSensitive,
        wholeWord: wholeWord ?? this.wholeWord,
        regex: regex ?? this.regex,
      );

  @override
  bool operator ==(Object other) =>
      other is SearchOptions &&
      other.caseSensitive == caseSensitive &&
      other.wholeWord == wholeWord &&
      other.regex == regex;

  @override
  int get hashCode => Object.hash(caseSensitive, wholeWord, regex);
}

/// Finds a query in texts with [SearchOptions]. Matching runs on
/// [FoldedText] (ligatures split, words hyphenated at line ends joined,
/// spaces collapsed; case and accents folded unless Aa), and results are
/// ranges of the original text.
final class TextMatcher {
  /// Throws [FormatException] for an invalid regular expression.
  factory(String query, SearchOptions options) {
    // A regular expression is matched as written (only the case flag
    // applies): folding the text would break patterns with accents.
    final fold = !options.caseSensitive && !options.regex;
    var pattern = options.regex
        ? query
        : RegExp.escape(
            FoldedText(query, foldCase: fold, foldAccents: fold).text,
          );
    if (options.wholeWord) {
      pattern = r'(?<![\p{L}\p{N}_])(?:' + pattern + r')(?![\p{L}\p{N}_])';
    }
    return TextMatcher._(
      RegExp(pattern, caseSensitive: options.caseSensitive, unicode: true),
      fold,
    );
  }

  new _(this._pattern, this._fold);

  final RegExp _pattern;
  final bool _fold;

  /// Matches in [source], as `[start, end)` ranges of [source]. Empty
  /// matches (e.g. the regex `a*`) are skipped.
  List<(int, int)> findAll(String source) {
    if (source.isEmpty) return const [];
    final folded = FoldedText(source, foldCase: _fold, foldAccents: _fold);
    return [
      for (final match in _pattern.allMatches(folded.text))
        if (match.end > match.start) folded.toSource(match.start, match.end),
    ];
  }

  bool hasMatch(String source) => findAll(source).isNotEmpty;
}
