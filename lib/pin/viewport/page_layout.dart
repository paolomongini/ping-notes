import 'dart:math';
import 'dart:ui';

import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';

/// Where one page sits in the world (in PDF points).
final class PageSlot {
  const new({
    required this.index,
    required this.pageId,
    required this.rect,
    this.isSheet = false,
    this.postIt,
  });

  /// The place among the numbered pages; for a sheet, of the page it hangs
  /// from in the end.
  final int index;
  final String pageId;
  final Rect rect;

  /// Whether it is an open sheet at the side of another page.
  final bool isSheet;

  /// How it is fastened, if it is a post-it on another page (not lifted).
  final Attachment? postIt;

  /// Whether it is fastened to another page.
  bool get isAttached => isSheet || postIt != null;
}

/// The sticky side of a post-it: all that is left when it is lifted.
final class PostItStrip {
  const new({
    required this.attachment,
    required this.note,
    required this.mother,
    required this.base,
    required this.lifted,
  });

  final Attachment attachment;

  /// The whole post-it, even if lifted.
  final Rect note;

  /// The page, sheet or post-it it is stuck on.
  final Rect mother;

  /// The page or sheet it is on in the end: it never goes past its edges.
  final Rect base;
  final bool lifted;

  String get pageId => attachment.pageId;
  Rect get rect => stickyPart(note.size, attachment.stick).shift(note.topLeft);

  /// How much of a post-it stays on the one it is stuck on, at least.
  static const overlap = 20.0;

  /// The place nearest to [at] (from the corner of [mother]) for a post-it
  /// of [size]: within [base], and touching [mother]. On another post-it it
  /// may stick out, as real ones do.
  static Rect place(
    Offset at,
    Size size, {
    required Rect mother,
    required Rect base,
  }) {
    double fit(
      double at,
      double size,
      (double, double) mother,
      (double, double) base,
    ) {
      final low = max(base.$1, mother.$1 + overlap - size);
      final high = min(base.$2 - size, mother.$2 - overlap);
      return (mother.$1 + at).clamp(low, max(low, high));
    }

    return Rect.fromLTWH(
      fit(
        at.dx,
        size.width,
        (mother.left, mother.right),
        (base.left, base.right),
      ),
      fit(
        at.dy,
        size.height,
        (mother.top, mother.bottom),
        (base.top, base.bottom),
      ),
      size.width,
      size.height,
    );
  }

  /// How wide the sticky side is, in points.
  static const width = 14.0;

  /// The sticky side of a post-it of [size], at any scale.
  static Rect stickyPart(
    Size size,
    StickSide stick, {
    double width = PostItStrip.width,
  }) => switch (stick) {
    StickSide.top => Rect.fromLTWH(0, 0, size.width, width),
    StickSide.right => Rect.fromLTWH(size.width - width, 0, width, size.height),
    StickSide.bottom => Rect.fromLTWH(
      0,
      size.height - width,
      size.width,
      width,
    ),
    StickSide.left => Rect.fromLTWH(0, 0, width, size.height),
  };
}

/// The strip that holds a sheet at the side of its mother, as tall as the
/// sheet: all that is seen of a closed one.
final class SheetStrip {
  const new({
    required this.pageId,
    required this.side,
    required this.rect,
    required this.sheet,
  });

  final String pageId;
  final SheetSide side;
  final Rect rect;

  /// The sheet itself; null if it is closed.
  final Rect? sheet;
}

/// Pages in one vertical column, centered on the widest page, with a gap
/// between them. World coordinates are PDF points.
///
/// Sheets hang at the sides of the pages, one below the other, and never
/// cover anything. A closed one keeps its height, so opening and closing
/// moves nothing.
///
/// Finding the visible pages is a binary search, so the cost does not grow
/// with the number of pages in the notebook.
class ContinuousLayout {
  new(
    List<({String id, PageSize size})> pages, {
    this.gap = 24,
    this.padding = 24,
    Map<String, List<Attachment>> attachments = const {},
    PageSize Function(String pageId)? sizeOf,
    bool Function(String pageId)? isOpen,
    bool Function(String pageId)? isLifted,
    Offset? Function(String pageId)? movedTo,
  }) {
    final width = pages.fold<double>(0, (w, p) => max(w, p.size.width));
    column = Rect.fromLTWH(0, 0, width + 2 * padding, 0);
    var y = padding;
    var left = column.left, right = column.right;
    final slots = <PageSlot>[];

    /// Puts the post-its of [mother] on it, each followed by its own; [base]
    /// is the page or sheet they are all on in the end.
    void stick(int index, String mother, Rect rect, Rect base) {
      for (final child in attachments[mother] ?? const <Attachment>[]) {
        if (!child.isPostIt || sizeOf == null) continue;
        final size = sizeOf(child.pageId);
        // Whatever the file says, it can be seen and grabbed.
        final note = PostItStrip.place(
          movedTo?.call(child.pageId) ?? Offset(child.x, child.y),
          Size(size.width, size.height),
          mother: rect,
          base: base,
        );
        final lifted = isLifted?.call(child.pageId) ?? false;
        if (!lifted) {
          (_notes[index] ??= []).add(
            PageSlot(
              index: index,
              pageId: child.pageId,
              rect: note,
              postIt: child,
            ),
          );
        }
        (_noteStrips[index] ??= []).add(
          PostItStrip(
            attachment: child,
            note: note,
            mother: rect,
            base: base,
            lifted: lifted,
          ),
        );
        // What is stuck on a lifted one is lifted with it.
        if (!lifted) stick(index, child.pageId, note, base);
      }
    }

    /// Puts the sheets of [mother] beside it; returns where they end.
    double hang(int index, String mother, Rect rect, SheetSide side) {
      var top = rect.top;
      var bottom = rect.top;
      for (final child in attachments[mother] ?? const <Attachment>[]) {
        if (!child.isSheet || child.side != side || sizeOf == null) continue;
        final size = sizeOf(child.pageId);
        final onRight = side == SheetSide.right;
        final strip = Rect.fromLTWH(
          onRight ? rect.right + stripGap : rect.left - stripGap - stripWidth,
          top,
          stripWidth,
          size.height,
        );
        Rect? sheet;
        bottom = strip.bottom;
        if (isOpen?.call(child.pageId) ?? false) {
          sheet = Rect.fromLTWH(
            onRight ? strip.right : strip.left - size.width,
            top,
            size.width,
            size.height,
          );
          left = min(left, sheet.left - padding);
          right = max(right, sheet.right + padding);
          (_sheets[index] ??= []).add(
            PageSlot(
              index: index,
              pageId: child.pageId,
              rect: sheet,
              isSheet: true,
            ),
          );
          stick(index, child.pageId, sheet, sheet);
          bottom = max(bottom, hang(index, child.pageId, sheet, side));
        }
        (_strips[index] ??= []).add(
          SheetStrip(
            pageId: child.pageId,
            side: side,
            rect: strip,
            sheet: sheet,
          ),
        );
        top = bottom + sheetGap;
      }
      return bottom;
    }

    for (final (index, page) in pages.indexed) {
      final rect = Rect.fromLTWH(
        padding + (width - page.size.width) / 2,
        y,
        page.size.width,
        page.size.height,
      );
      slots.add(PageSlot(index: index, pageId: page.id, rect: rect));
      stick(index, page.id, rect, rect);
      // Sheets are never taller than their page together, unless the file
      // was written elsewhere: then what follows moves down.
      final end = [
        rect.bottom,
        for (final side in SheetSide.values) hang(index, page.id, rect, side),
      ].reduce(max);
      _ends.add(end);
      y = end + gap;
    }
    _slots = List.unmodifiable(slots);
    bounds = Rect.fromLTRB(
      left,
      0,
      right,
      slots.isEmpty ? 2 * padding : y - gap + padding,
    );
    _byId = {
      for (final slot in slots) slot.pageId: slot,
      for (final sheets in _sheets.values)
        for (final sheet in sheets) sheet.pageId: sheet,
      for (final notes in _notes.values)
        for (final note in notes) note.pageId: note,
    };
  }

  /// Between a page and the strip of its sheet. With the strip it fits in
  /// the padding: closed sheets do not make the column wider.
  static const stripGap = 2.0;
  static const stripWidth = 18.0;

  /// Between a sheet and the one below it.
  static const sheetGap = 6.0;

  /// Space between pages, in points.
  final double gap;

  /// Space around the column, in points.
  final double padding;

  late final List<PageSlot> _slots;
  late final Map<String, PageSlot> _byId;

  /// Where each page ends, its sheets included.
  final _ends = <double>[];

  /// The open sheets and the strips of all the sheets, by the index of the
  /// page they hang from in the end.
  final _sheets = <int, List<PageSlot>>{};
  final _strips = <int, List<SheetStrip>>{};

  /// The post-its not lifted and the sticky sides of them all, by the index
  /// of their page, from the lowest to the one in front.
  final _notes = <int, List<PageSlot>>{};
  final _noteStrips = <int, List<PostItStrip>>{};

  /// Everything there is to see, padding included.
  late final Rect bounds;

  /// Left and right of the numbered pages alone, padding included.
  late final Rect column;

  List<PageSlot> get slots => _slots;

  /// Null for a page that is not there, a sheet that is not open, or a
  /// lifted post-it.
  PageSlot? slotOf(String pageId) => _byId[pageId];

  /// The strip of sheet [pageId]; null if it hangs from a closed one.
  SheetStrip? stripOf(String pageId) {
    for (final strips in _strips.values) {
      for (final strip in strips) {
        if (strip.pageId == pageId) return strip;
      }
    }
    return null;
  }

  /// The strips that intersect [world].
  List<SheetStrip> visibleStrips(Rect world) {
    final result = <SheetStrip>[];
    if (_strips.isEmpty) return result;
    for (var i = _firstEndingBelow(world.top); i < _slots.length; i++) {
      if (_slots[i].rect.top > world.bottom) break;
      for (final strip in _strips[i] ?? const <SheetStrip>[]) {
        if (strip.rect.overlaps(world) ||
            (strip.sheet?.overlaps(world) ?? false)) {
          result.add(strip);
        }
      }
    }
    return result;
  }

  /// The post-its that intersect [world], lifted or not, from the lowest to
  /// the one in front.
  List<PostItStrip> visibleNotes(Rect world) {
    final result = <PostItStrip>[];
    if (_noteStrips.isEmpty) return result;
    for (var i = _firstEndingBelow(world.top); i < _slots.length; i++) {
      if (_slots[i].rect.top > world.bottom) break;
      for (final strip in _noteStrips[i] ?? const <PostItStrip>[]) {
        if (strip.note.overlaps(world)) result.add(strip);
      }
    }
    return result;
  }

  /// Pages, open sheets and post-its that intersect [world], in the order to
  /// draw them.
  List<PageSlot> visible(Rect world) {
    final result = <PageSlot>[];
    for (var i = _firstEndingBelow(world.top); i < _slots.length; i++) {
      final rect = _slots[i].rect;
      if (rect.top > world.bottom) break;
      if (rect.right >= world.left && rect.left <= world.right) {
        result.add(_slots[i]);
      }
      for (final sheet in _sheets[i] ?? const <PageSlot>[]) {
        if (sheet.rect.overlaps(world)) result.add(sheet);
      }
      for (final note in _notes[i] ?? const <PageSlot>[]) {
        if (note.rect.overlaps(world)) result.add(note);
      }
    }
    return result;
  }

  /// The post-it in front, or the page or open sheet, under [world]; or else
  /// [nearestPage].
  PageSlot? nearest(Offset world) {
    final index = _firstEndingBelow(world.dy);
    for (final note in (_notes[index] ?? const <PageSlot>[]).reversed) {
      if (note.rect.contains(world)) return note;
    }
    for (final sheet in _sheets[index] ?? const <PageSlot>[]) {
      if (sheet.rect.contains(world)) return sheet;
    }
    return nearestPage(world);
  }

  /// The numbered page at the height of [world], or the nearest one
  /// vertically (points in the gaps or beside the column belong to the
  /// closest page).
  PageSlot? nearestPage(Offset world) {
    if (_slots.isEmpty) return null;
    final i = _firstEndingBelow(world.dy);
    if (i >= _slots.length) return _slots.last;
    final slot = _slots[i];
    if (i == 0 || world.dy >= slot.rect.top) return slot;
    final previous = _slots[i - 1];
    return world.dy - _ends[i - 1] < slot.rect.top - world.dy ? previous : slot;
  }

  /// Index of the first page that ends, with its sheets, at or below [y].
  int _firstEndingBelow(double y) {
    var low = 0;
    var high = _slots.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_ends[mid] < y) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }
}
