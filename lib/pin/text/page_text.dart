import 'dart:ui';

/// One line of a [PageText]: characters `[start, end)` (a trailing `\n`
/// included) and the box around the visible ones.
typedef TextLine = ({int start, int end, Rect bounds});

/// The text of one page with the box of each character, in page points
/// (origin top-left, y down).
///
/// [rects] has one entry per UTF-16 code unit of [text]. Line breaks are
/// `\n` with a zero-width box at the end of their line. Boxes are as tall as
/// their line, so selections and marks have the height of the text.
final class PageText {
  new(this.text, this.rects)
    : assert(text.length == rects.length, 'one box per character');

  static final empty = PageText('', const []);

  /// Stands for a page whose text could not be read (not one without text).
  static final unreadable = PageText('', const []);

  final String text;
  final List<Rect> rects;

  late final bool isEmpty = text.trim().isEmpty;

  /// Rough memory cost, for caches.
  int get bytes => 64 + text.length * 2 + rects.length * 48;

  late final List<TextLine> lines = _computeLines();

  List<TextLine> _computeLines() {
    final lines = <TextLine>[];
    var start = 0;
    Rect? bounds;
    Rect? previous;
    for (var i = 0; i < text.length; i++) {
      final rect = rects[i];
      final visible = !_isBlank(rect);
      // A new line starts after `\n`, or when the next visible character is
      // not beside the previous one (another column, a formula).
      if (i > start &&
          visible &&
          previous != null &&
          !_sameLine(previous, rect)) {
        lines.add((start: start, end: i, bounds: bounds ?? previous));
        start = i;
        bounds = null;
      }
      if (visible) {
        bounds = bounds == null ? rect : bounds.expandToInclude(rect);
        previous = rect;
      }
      if (text.codeUnitAt(i) == 0x0A) {
        lines.add((start: start, end: i + 1, bounds: bounds ?? rect));
        start = i + 1;
        bounds = null;
        previous = null;
      }
    }
    if (start < text.length) {
      lines.add((start: start, end: text.length, bounds: bounds ?? rects.last));
    }
    return lines;
  }

  static bool _isBlank(Rect r) => r.width <= 0 && r.height <= 0;

  /// Whether [b] continues the line of [a]: they overlap vertically by at
  /// least half of the smaller height.
  static bool _sameLine(Rect a, Rect b) {
    final overlap =
        (a.bottom < b.bottom ? a.bottom : b.bottom) -
        (a.top > b.top ? a.top : b.top);
    final smaller = a.height < b.height ? a.height : b.height;
    return smaller <= 0 || overlap >= smaller / 2;
  }

  /// The line nearest to [point], or null if there is no text.
  TextLine? lineAt(Offset point) {
    TextLine? best;
    var bestDistance = double.infinity;
    for (final line in lines) {
      final distance = _distanceSquared(line.bounds, point);
      if (distance < bestDistance) {
        best = line;
        bestDistance = distance;
      }
    }
    return best;
  }

  static double _distanceSquared(Rect r, Offset p) {
    final dx = p.dx < r.left
        ? r.left - p.dx
        : (p.dx > r.right ? p.dx - r.right : 0.0);
    final dy = p.dy < r.top
        ? r.top - p.dy
        : (p.dy > r.bottom ? p.dy - r.bottom : 0.0);
    return dx * dx + dy * dy;
  }

  /// The caret position (`0..text.length`) nearest to [point]: before the
  /// character under it if [point] is on its left half, after it otherwise.
  int caretAt(Offset point) {
    final line = lineAt(point);
    if (line == null) return 0;
    final end = _visibleEnd(line);
    for (var i = line.start; i < end; i++) {
      if (point.dx < rects[i].center.dx) return i;
    }
    return end;
  }

  /// End of [line] without its trailing `\n`.
  int _visibleEnd(TextLine line) =>
      line.end > line.start && text.codeUnitAt(line.end - 1) == 0x0A
      ? line.end - 1
      : line.end;

  /// The word around [caret] (letters, digits, `_`, `'`), or an empty range
  /// at [caret] if it is not in a word.
  (int, int) wordAt(int caret) {
    var start = caret, end = caret;
    while (start > 0 && _isWordChar(start - 1)) {
      start--;
    }
    while (end < text.length && _isWordChar(end)) {
      end++;
    }
    return (start, end);
  }

  static final _wordChar = RegExp(r"[\p{L}\p{N}_'’]", unicode: true);
  bool _isWordChar(int i) => _wordChar.hasMatch(text[i]);

  /// The line containing [caret], without its trailing `\n`.
  (int, int) lineRangeAt(int caret) {
    for (final line in lines) {
      if (caret < line.end || line == lines.last) {
        return (line.start, _visibleEnd(line));
      }
    }
    return (0, 0);
  }

  /// The text to copy for `[start, end)`: as printed, so a word that pdfium
  /// joined across a line break (`esem\x02pio`) is split again.
  String copyText(int start, int end) =>
      text.substring(start, end).replaceAll('\x02', '-\n');

  /// The characters a freehand stroke through [points] (page points)
  /// covers, as `[start, end)`; null if the stroke is mostly not over text
  /// (then it stays a stroke). [width] is the stroke's width.
  (int, int)? rangeUnderStroke(List<Offset> points, double width) {
    if (points.isEmpty || isEmpty) return null;
    final slack = width / 4;
    var onText = 0;
    for (final point in points) {
      if (lines.any((l) => _nearLine(l.bounds, point, slack))) onText++;
    }
    if (onText * 2 < points.length) return null;

    int? start, end;
    for (var i = 0; i < text.length; i++) {
      final rect = rects[i];
      if (rect.width <= 0 || _isBlank(rect)) continue;
      final hit = points.any(
        (p) =>
            p.dx >= rect.left &&
            p.dx <= rect.right &&
            (p.dy - rect.center.dy).abs() <= rect.height / 2 + slack,
      );
      if (!hit) continue;
      start ??= i;
      end = i + 1;
    }
    return start == null ? null : (start, end!);
  }

  static bool _nearLine(Rect line, Offset p, double slack) =>
      p.dx >= line.left - slack &&
      p.dx <= line.right + slack &&
      p.dy >= line.top - slack &&
      p.dy <= line.bottom + slack;

  /// One box per line covering characters `[start, end)`.
  List<Rect> rectsFor(int start, int end) {
    final result = <Rect>[];
    for (final line in lines) {
      if (line.end <= start) continue;
      if (line.start >= end) break;
      Rect? box;
      final to = end < line.end ? end : line.end;
      for (var i = start > line.start ? start : line.start; i < to; i++) {
        final rect = rects[i];
        if (_isBlank(rect) || rect.width <= 0) continue;
        box = box == null ? rect : box.expandToInclude(rect);
      }
      if (box != null) result.add(box);
    }
    return result;
  }
}
