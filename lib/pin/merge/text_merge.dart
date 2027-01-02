import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:ping_notes/pin/merge/three_way.dart';

/// [conflict]: both changed the same lines; the text has those of the side
/// asked for.
typedef MergedText = ({String text, bool conflict});

/// Merges two versions of a text line by line, as git does, with one
/// difference: lines both only added at the same place are all kept, theirs
/// first. In notes that is two people adding to the end of a list.
MergedText mergeText(
  String base,
  String ours,
  String theirs, {
  required Side prefer,
}) {
  if (ours == theirs || ours == base) return (text: theirs, conflict: false);
  if (theirs == base) return (text: ours, conflict: false);

  final b = _lines(base), o = _lines(ours), t = _lines(theirs);
  final oursAt = _matches(b, o), theirsAt = _matches(b, t);
  final result = <String>[];
  var conflict = false;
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
    if (_same(our, their) || _same(our, was)) {
      result.addAll(their);
    } else if (_same(their, was)) {
      result.addAll(our);
    } else if (was.isEmpty) {
      result
        ..addAll(their)
        ..addAll(our);
    } else {
      conflict = true;
      result.addAll(prefer.of(our, their));
    }
    if (atEnd) break;
    result.add(b[next]);
    ib = next + 1;
    io = oursAt[next] + 1;
    it = theirsAt[next] + 1;
  }
  return (text: result.join('\n'), conflict: conflict);
}

/// An empty text has no lines, not an empty one.
List<String> _lines(String text) => text.isEmpty ? const [] : text.split('\n');

bool _same(List<String> a, List<String> b) =>
    const ListEquality<String>().equals(a, b);

/// For each line of [a], the line of [b] it is, or -1: the longest sequence
/// of lines both have, in order.
Int32List _matches(List<String> a, List<String> b) {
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
