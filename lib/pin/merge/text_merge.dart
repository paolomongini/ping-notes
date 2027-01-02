import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:ping_notes/pin/merge/three_way.dart';

/// [conflict]: both changed the same lines; the text has those of the side
/// asked for.
typedef MergedText = ({String text, bool conflict});

/// How two versions of a piece of text differ from the one they come from.
enum PieceKind {
  /// As it was, or changed by both in the same way.
  same,

  /// Changed by one side only.
  ours,
  theirs,

  /// Both only added lines there.
  bothAdded,
  conflict,
}

/// A piece of a text in its versions, as lines.
typedef TextPiece = ({PieceKind kind, List<String> ours, List<String> theirs});

/// Cuts two versions of a text in pieces, line by line as git does.
///
/// Without a [base] what both have is the same, and the rest is a conflict.
List<TextPiece> compareTexts(String? base, String ours, String theirs) {
  final o = _lines(ours), t = _lines(theirs);
  final List<String> b;
  if (base == null) {
    final matches = matchLines(o, t);
    b = [
      for (final (index, line) in o.indexed)
        if (matches[index] >= 0) line,
    ];
  } else {
    b = _lines(base);
  }
  final oursAt = matchLines(b, o), theirsAt = matchLines(b, t);
  final pieces = <TextPiece>[];
  var ib = 0, io = 0, it = 0;
  while (true) {
    // The next line of the base that both still have.
    var next = ib;
    while (next < b.length && (oursAt[next] < 0 || theirsAt[next] < 0)) {
      next++;
    }
    final atEnd = next == b.length;
    final was = b.sublist(ib, next);
    final our = o.sublist(io, atEnd ? o.length : oursAt[next]);
    final their = t.sublist(it, atEnd ? t.length : theirsAt[next]);
    if (our.isNotEmpty || their.isNotEmpty) {
      pieces.add((
        kind: _same(our, their)
            ? .same
            : base == null
            ? .conflict
            : _same(our, was)
            ? .theirs
            : _same(their, was)
            ? .ours
            : was.isEmpty
            ? .bothAdded
            : .conflict,
        ours: our,
        theirs: their,
      ));
    }
    if (atEnd) return pieces;
    pieces.add((kind: .same, ours: [b[next]], theirs: [b[next]]));
    ib = next + 1;
    io = oursAt[next] + 1;
    it = theirsAt[next] + 1;
  }
}

/// The lines of the merged text that come from [piece], and from which side.
List<(Side?, List<String>)> mergedLines(TextPiece piece, Side prefer) =>
    switch (piece.kind) {
      .same => [(null, piece.theirs)],
      .ours => [(Side.ours, piece.ours)],
      .theirs => [(Side.theirs, piece.theirs)],
      .bothAdded => [(Side.theirs, piece.theirs), (Side.ours, piece.ours)],
      .conflict => [(prefer, prefer.of(piece.ours, piece.theirs))],
    };

/// Merges two versions of a text line by line, as git does, with one
/// difference: lines both only added at the same place are all kept, theirs
/// first. In notes that is two people adding to the end of a list.
MergedText mergeText(
  String base,
  String ours,
  String theirs, {
  required Side prefer,
}) {
  final pieces = compareTexts(base, ours, theirs);
  return (
    text: [
      for (final piece in pieces)
        for (final (_, lines) in mergedLines(piece, prefer)) ...lines,
    ].join('\n'),
    conflict: pieces.any((piece) => piece.kind == .conflict),
  );
}

/// An empty text has no lines, not an empty one.
List<String> _lines(String text) => text.isEmpty ? const [] : text.split('\n');

bool _same(List<String> a, List<String> b) =>
    const ListEquality<String>().equals(a, b);

/// For each line of [a], the line of [b] it is, or -1: the longest sequence
/// of lines both have, in order.
Int32List matchLines(List<String> a, List<String> b) {
  final result = Int32List(a.length)..fillRange(0, a.length, -1);
  var start = 0;
  while (start < a.length && start < b.length && a[start] == b[start]) {
    result[start] = start;
    start++;
  }
  var endA = a.length, endB = b.length;
  while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) {
    result[--endA] = --endB;
  }
  final rows = endA - start, columns = endB - start;
  // Two long texts with nothing in common around the middle: as one block.
  if (rows == 0 || columns == 0 || rows * columns > 4000000) return result;
  final width = columns + 1;
  final longest = Int32List((rows + 1) * width);
  for (var i = rows - 1; i >= 0; i--) {
    for (var j = columns - 1; j >= 0; j--) {
      final right = longest[i * width + j + 1];
      final below = longest[(i + 1) * width + j];
      longest[i * width + j] = a[start + i] == b[start + j]
          ? longest[(i + 1) * width + j + 1] + 1
          : right > below
          ? right
          : below;
    }
  }
  var i = 0, j = 0;
  while (i < rows && j < columns) {
    if (a[start + i] == b[start + j]) {
      result[start + i++] = start + j++;
    } else if (longest[(i + 1) * width + j] >= longest[i * width + j + 1]) {
      i++;
    } else {
      j++;
    }
  }
  return result;
}
