import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/viewport/page_layout.dart';

/// Which sheets at the sides of the pages are open and which post-its are
/// lifted. It belongs to the view, not to the notebook: it is not saved and
/// not undone.
class SheetsController extends ChangeNotifier {
  final _open = <String>{};

  /// The size of the sheet being resized, until the corner is let go.
  Map<String, PageSize> get resizing => _resizing;
  var _resizing = const <String, PageSize>{};

  var _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  bool isOpen(String pageId) => _open.contains(pageId);

  void setOpen(String pageId, {required bool open}) {
    if (open ? _open.add(pageId) : _open.remove(pageId)) notifyListeners();
  }

  final _lifted = <String>{};

  bool isLifted(String pageId) => _lifted.contains(pageId);

  void setLifted(String pageId, {required bool lifted}) {
    if (lifted ? _lifted.add(pageId) : _lifted.remove(pageId)) {
      notifyListeners();
    }
  }

  /// The post-it being dragged and where it is, until it is let go.
  ({String pageId, Offset at})? _moving;

  Offset? movedTo(String pageId) =>
      _moving?.pageId == pageId ? _moving!.at : null;

  void move(String pageId, Offset at) {
    _moving = (pageId: pageId, at: at);
    notifyListeners();
  }

  void endMove() {
    if (_moving == null || _disposed) return;
    _moving = null;
    notifyListeners();
  }

  void resize(String pageId, PageSize size) {
    if (_resizing[pageId] == size) return;
    _resizing = {pageId: size};
    notifyListeners();
  }

  void endResize() {
    if (_resizing.isEmpty || _disposed) return;
    _resizing = const {};
    notifyListeners();
  }
}

/// The smallest sheet, in points.
const minSheetSize = PageSize(90, 60);

/// The smallest post-it, in points.
const minPostItSize = PageSize(70, 50);
const _maxSheetWidth = 1200.0;

/// The size of a new sheet (A6), if there is room.
const newSheetSize = PageSize(297.6378, 419.5276);

/// How tall one more sheet can be at the [side] of [mother]: together they
/// are at most as tall as it is. [except] is not counted.
double sheetRoom(
  OpenNotebook notebook,
  String mother,
  SheetSide side, {
  String? except,
}) {
  var room = notebook.pageSize(mother).height;
  for (final sheet in notebook.outline.sheetsOf(mother, side)) {
    if (sheet.pageId == except) continue;
    room -= notebook.pageSize(sheet.pageId).height + ContinuousLayout.sheetGap;
  }
  return room;
}

/// Where [mother] is on the page or sheet that everything stuck on it is on
/// in the end, and that page or sheet (with its corner at zero).
({Rect mother, Rect base}) postItGround(OpenNotebook notebook, String mother) {
  final size = notebook.pageSize(mother);
  final place = notebook.outline.attachmentOf(mother);
  if (place == null || !place.attachment.isPostIt) {
    final rect = Offset.zero & Size(size.width, size.height);
    return (mother: rect, base: rect);
  }
  final below = postItGround(notebook, place.mother);
  final rect = PostItStrip.place(
    Offset(place.attachment.x, place.attachment.y),
    Size(size.width, size.height),
    mother: below.mother,
    base: below.base,
  );
  return (mother: rect, base: below.base);
}

/// The size nearest to [wanted] that sheet [pageId] can take: within the
/// room at the side of its mother, and not less than its own sheets need.
PageSize allowedSheetSize(
  OpenNotebook notebook,
  String pageId,
  PageSize wanted,
) {
  final place = notebook.outline.attachmentOf(pageId);
  if (place == null) return wanted;
  if (place.attachment case final note when note.isPostIt) {
    final (:mother, :base) = postItGround(notebook, place.mother);
    final now = notebook.pageSize(pageId);
    // Where it is shown, whatever the file says.
    final shown = PostItStrip.place(
      Offset(note.x, note.y),
      Size(now.width, now.height),
      mother: mother,
      base: base,
    );
    double fit(double wanted, double smallest, double room) =>
        wanted.clamp(smallest, max(smallest, room));
    return PageSize(
      fit(wanted.width, minPostItSize.width, base.right - shown.left),
      fit(wanted.height, minPostItSize.height, base.bottom - shown.top),
    );
  }
  final side = place.attachment.side;
  final room = sheetRoom(notebook, place.mother, side, except: pageId);
  final own = notebook.outline.sheetsOf(pageId, side);
  final needed = own.isEmpty
      ? 0.0
      : notebook.pageSize(pageId).height -
            sheetRoom(notebook, pageId, side) -
            ContinuousLayout.sheetGap;
  final lowest = max(minSheetSize.height, needed);
  return PageSize(
    wanted.width.clamp(minSheetSize.width, _maxSheetWidth),
    // A file written elsewhere may already be over the limit.
    wanted.height.clamp(lowest, max(lowest, room)),
  );
}

/// Fastens a blank sheet at the [side] of [mother] and returns its id; null
/// if there is no room left.
String? addBlankSheet(OpenNotebook notebook, String mother, SheetSide side) {
  final room = sheetRoom(notebook, mother, side);
  if (room < minSheetSize.height) return null;
  final page = PageData(
    id: PinId.page(),
    size: PageSize(newSheetSize.width, min(newSheetSize.height, room)),
  );
  notebook.addSheet(mother, side, page);
  return page.id;
}
