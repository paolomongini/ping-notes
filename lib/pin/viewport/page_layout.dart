import 'dart:math';
import 'dart:ui';

import 'package:saber/pin/model/geometry.dart';

/// Where one page sits in the world (in PDF points).
final class PageSlot {
  const new({required this.index, required this.pageId, required this.rect});

  final int index;
  final String pageId;
  final Rect rect;
}

/// Pages in one vertical column, centered on the widest page, with a gap
/// between them. World coordinates are PDF points.
///
/// Finding the visible pages is a binary search, so the cost does not grow
/// with the number of pages in the notebook.
class ContinuousLayout {
  new(
    List<({String id, PageSize size})> pages, {
    this.gap = 24,
    this.padding = 24,
  }) {
    final width = pages.fold<double>(0, (w, p) => max(w, p.size.width));
    var y = padding;
    final slots = <PageSlot>[];
    for (final (index, page) in pages.indexed) {
      slots.add(
        PageSlot(
          index: index,
          pageId: page.id,
          rect: Rect.fromLTWH(
            padding + (width - page.size.width) / 2,
            y,
            page.size.width,
            page.size.height,
          ),
        ),
      );
      y += page.size.height + gap;
    }
    _slots = List.unmodifiable(slots);
    bounds = Rect.fromLTWH(
      0,
      0,
      width + 2 * padding,
      slots.isEmpty ? 2 * padding : y - gap + padding,
    );
    _indexById = {for (final slot in slots) slot.pageId: slot.index};
  }

  /// Space between pages, in points.
  final double gap;

  /// Space around the column, in points.
  final double padding;

  late final List<PageSlot> _slots;
  late final Map<String, int> _indexById;

  /// The whole column, padding included.
  late final Rect bounds;

  List<PageSlot> get slots => _slots;

  PageSlot? slotOf(String pageId) {
    final index = _indexById[pageId];
    return index == null ? null : _slots[index];
  }

  /// Pages that intersect [world], in order.
  List<PageSlot> visible(Rect world) {
    final result = <PageSlot>[];
    for (var i = _firstEndingBelow(world.top); i < _slots.length; i++) {
      final rect = _slots[i].rect;
      if (rect.top > world.bottom) break;
      if (rect.right >= world.left && rect.left <= world.right) {
        result.add(_slots[i]);
      }
    }
    return result;
  }

  /// The page under [world], or the nearest one vertically (points in the
  /// gaps or beside the column belong to the closest page).
  PageSlot? nearest(Offset world) {
    if (_slots.isEmpty) return null;
    final i = _firstEndingBelow(world.dy);
    if (i >= _slots.length) return _slots.last;
    final slot = _slots[i];
    if (i == 0 || world.dy >= slot.rect.top) return slot;
    final previous = _slots[i - 1];
    return world.dy - previous.rect.bottom < slot.rect.top - world.dy
        ? previous
        : slot;
  }

  /// Index of the first slot whose bottom is at or below [y].
  int _firstEndingBelow(double y) {
    var low = 0;
    var high = _slots.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_slots[mid].rect.bottom < y) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }
}
