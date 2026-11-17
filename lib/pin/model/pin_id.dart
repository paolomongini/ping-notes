import 'dart:math';

/// Random identifiers with a type prefix, e.g. `pg_k3xq…`.
///
/// 26 base32 characters carry 130 random bits, so collisions are not a
/// practical concern even across devices that never talk to each other.
abstract final class PinId {
  static final _random = Random.secure();
  static const _alphabet = 'abcdefghijklmnopqrstuvwxyz234567';
  static const _length = 26;

  static const notebookPrefix = 'nb';
  static const chapterPrefix = 'ch';
  static const pagePrefix = 'pg';
  static const elementPrefix = 'el';
  static const bookmarkPrefix = 'bm';

  static String generate(String prefix) {
    final buffer = StringBuffer(prefix)..write('_');
    for (var i = 0; i < _length; i++) {
      buffer.write(_alphabet[_random.nextInt(_alphabet.length)]);
    }
    return buffer.toString();
  }

  static String notebook() => generate(notebookPrefix);
  static String chapter() => generate(chapterPrefix);
  static String page() => generate(pagePrefix);
  static String element() => generate(elementPrefix);
  static String bookmark() => generate(bookmarkPrefix);
}
