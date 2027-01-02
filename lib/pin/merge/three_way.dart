import 'package:collection/collection.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';

/// Which side to follow where both changed the same thing.
enum Side {
  ours,
  theirs;

  T of<T>(T ours, T theirs) => this == Side.ours ? ours : theirs;
  Side get other => of(theirs, ours);
}

const _deep = DeepCollectionEquality();

bool sameJson(Object? a, Object? b) => identical(a, b) || _deep.equals(a, b);

/// The value of something [ours] and [theirs] may have changed from [base].
/// [onBoth] is called if both did, differently; its result is the value.
T threeWay<T>(T base, T ours, T theirs, {required T Function() onBoth}) {
  if (sameJson(ours, theirs)) return theirs;
  if (sameJson(ours, base)) return theirs;
  if (sameJson(theirs, base)) return ours;
  return onBoth();
}

/// Merges two versions of an object field by field. A field both changed
/// goes to [onBoth]; `null` stands for a missing field. Without a [base]
/// every difference is a change of both.
Json mergeFields(
  Json? base,
  Json ours,
  Json theirs, {
  required Object? Function(String key) onBoth,
}) {
  final result = <String, Object?>{};
  for (final key in {...theirs.keys, ...ours.keys}) {
    final inOurs = ours.containsKey(key), inTheirs = theirs.containsKey(key);
    final Object? value;
    if (base == null) {
      value = !inOurs
          ? theirs[key]
          : !inTheirs || sameJson(ours[key], theirs[key])
          ? ours[key]
          : onBoth(key);
    } else {
      value = threeWay(
        base[key],
        ours[key],
        theirs[key],
        onBoth: () => onBoth(key),
      );
    }
    // A null both wrote stays; one that means "removed" does not.
    if (value != null ||
        (inOurs && ours[key] == null) ||
        (inTheirs && theirs[key] == null)) {
      result[key] = value;
    }
  }
  return result;
}

/// Merges the order of lists of ids, for the ids in [alive].
///
/// Follows the side that changed the order (theirs, if both did). What only
/// the other side has goes right after what it came after there.
List<String> mergeOrder(
  List<String> base,
  List<String> ours,
  List<String> theirs,
  Set<String> alive,
) {
  final common = {...base}.intersection({...ours}).intersection({...theirs});
  List<String> orderOf(List<String> ids) => [
    for (final id in ids)
      if (common.contains(id)) id,
  ];
  final theirsMoved = !sameJson(orderOf(theirs), orderOf(base));
  final (first, second) = theirsMoved ? (theirs, ours) : (ours, theirs);

  final result = [
    for (final id in first.toSet())
      if (alive.contains(id)) id,
  ];
  final placed = result.toSet();
  for (final (index, id) in second.indexed) {
    if (!alive.contains(id) || !placed.add(id)) continue;
    var at = 0;
    for (var i = index - 1; i >= 0; i--) {
      final before = result.indexOf(second[i]);
      if (before == -1) continue;
      at = before + 1;
      break;
    }
    result.insert(at, id);
  }
  return result;
}

/// Three-way merge of a set: what either added or removed since [base].
Set<T> mergeSets<T>(Set<T> base, Set<T> ours, Set<T> theirs) => {
  for (final item in {...theirs, ...ours})
    if (ours.contains(item) && theirs.contains(item) || !base.contains(item))
      item,
};
