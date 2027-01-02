import 'package:flutter_test/flutter_test.dart';
import 'package:ping_notes/pin/search/text_matcher.dart';

List<String> find(
  String source,
  String query, {
  bool caseSensitive = false,
  bool wholeWord = false,
  bool regex = false,
}) => [
  for (final (start, end) in TextMatcher(
    query,
    SearchOptions(
      caseSensitive: caseSensitive,
      wholeWord: wholeWord,
      regex: regex,
    ),
  ).findAll(source))
    source.substring(start, end),
];

void main() {
  test('default: ignores case and accents', () {
    expect(find('La Città e la citta', 'CITTA'), ['Città', 'citta']);
    expect(find('perché Perche', 'perché'), ['perché', 'Perche']);
  });

  test('Aa: case and accents count', () {
    expect(find('La Città e la citta', 'Città', caseSensitive: true), [
      'Città',
    ]);
    expect(find('Pin pin PIN', 'pin', caseSensitive: true), ['pin']);
  });

  test('ab: whole words only', () {
    expect(find('derivata e derivate di deriva', 'deriva', wholeWord: true), [
      'deriva',
    ]);
    expect(find('l’integrale, integrale.', 'integrale', wholeWord: true), [
      'integrale',
      'integrale',
    ]);
  });

  test('.*: regular expressions, with groups and the case flag', () {
    expect(find('x = 12, y = 345', r'\d+', regex: true), ['12', '345']);
    expect(find('Teorema 1, teorema 2', r'teorema \d', regex: true), [
      'Teorema 1',
      'teorema 2',
    ]);
    expect(
      find(
        'Teorema 1, teorema 2',
        r'teorema \d',
        regex: true,
        caseSensitive: true,
      ),
      ['teorema 2'],
    );
    expect(find('aaa', 'a*', regex: true), ['aaa']); // no empty matches
  });

  test('.* with ab', () {
    expect(find('cat catalog cat.', 'ca.', regex: true, wholeWord: true), [
      'cat',
      'cat',
    ]);
  });

  test('an invalid regular expression is an error, not a crash', () {
    expect(
      () => TextMatcher('(', const SearchOptions(regex: true)),
      throwsFormatException,
    );
    // Not a regex: special characters are plain text.
    expect(find('f(x) = (a+b)', '(a+b)'), ['(a+b)']);
  });

  test('PDF text: hyphenated words, ligatures, line breaks', () {
    expect(find('un esem\x02pio vero', 'esempio'), ['esem\x02pio']);
    expect(find('la deﬁnizione', 'definizione'), ['deﬁnizione']);
    expect(find('teorema\ndi Pitagora', 'teorema di'), ['teorema\ndi']);
  });
}
