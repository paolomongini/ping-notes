import 'dart:convert';

import 'package:ping_notes/data/prefs.dart';

/// Where the user was in a notebook. Kept on this device only, not in the
/// notebook: every device has its own place and screen.
final class ViewPosition {
  const new({
    required this.pageId,
    required this.x,
    required this.y,
    required this.zoom,
  });

  /// The page at the top of the view.
  final String pageId;

  /// The view's top-left corner relative to that page, in points.
  final double x;
  final double y;

  /// Relative to "fit the width", so it suits a window of any size.
  final double zoom;

  /// Notebooks remembered; the ones not opened for longest are forgotten.
  static const maxRemembered = 200;

  /// Null if never saved, or not readable.
  static ViewPosition? read(String notebookId) {
    try {
      final [Object? page, num x, num y, num zoom] =
          _all()[notebookId]! as List;
      if (!x.isFinite || !y.isFinite || !zoom.isFinite || zoom <= 0) {
        return null;
      }
      return ViewPosition(
        pageId: page! as String,
        x: x.toDouble(),
        y: y.toDouble(),
        zoom: zoom.toDouble(),
      );
    } on Object {
      return null;
    }
  }

  void save(String notebookId) {
    final all = _all()..remove(notebookId);
    // Maps keep insertion order: the last one is the most recent.
    all[notebookId] = [pageId, x, y, zoom];
    while (all.length > maxRemembered) {
      all.remove(all.keys.first);
    }
    stows.pinViewPositions.value = jsonEncode(all);
  }

  static Map<String, Object?> _all() {
    try {
      return {...jsonDecode(stows.pinViewPositions.value) as Map}.cast();
    } on Object {
      return {};
    }
  }
}
