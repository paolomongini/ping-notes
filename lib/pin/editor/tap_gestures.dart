import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// What a double tap on the pages does, chosen in the settings. Saved by
/// their order: new ones go at the end.
enum TapAction {
  nothing('Nothing', Icons.block),
  undo('Undo', Icons.undo),
  redo('Redo', Icons.redo),
  fitWidth('Fit the width', Icons.fit_screen),
  eraser('Pen or eraser', Icons.auto_fix_normal);

  new(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// Recognizes double taps of one or more fingers from the touches it is
/// told about. Strict, as they may undo what was written: the fingers come
/// and go quickly, without moving, twice at the same place.
class FingerTaps {
  new({required this.onDoubleTap});

  /// With how many fingers, and where the first one was.
  final void Function(int fingers, Offset at) onDoubleTap;

  static const _longestTap = Duration(milliseconds: 250);
  static const _sameFinger = 40.0;

  // The tap going on.
  final _down = <int, Offset>{};
  Offset _first = Offset.zero;

  /// The most fingers of this tap, or of the last one.
  int get fingers => _fingers;
  var _fingers = 0;

  /// It was too long, or moved, or is for something else.
  var _spoiled = false;
  Timer? _tooLong;

  /// The tap before.
  ({int fingers, Offset at})? _last;
  Timer? _forget;

  /// [counts] is false if the finger is on something with taps of its own.
  void down(PointerDownEvent event, {required bool counts}) {
    if (_down.isEmpty) {
      _fingers = 0;
      _spoiled = false;
      _first = event.localPosition;
      _forget?.cancel();
      _tooLong?.cancel();
      _tooLong = Timer(_longestTap, spoil);
    }
    _down[event.pointer] = event.localPosition;
    if (_down.length > _fingers) _fingers = _down.length;
    if (!counts) spoil();
  }

  void move(PointerMoveEvent event) {
    final from = _down[event.pointer];
    if (from != null && (event.localPosition - from).distance > kTouchSlop) {
      spoil();
    }
  }

  /// The tap going on is not one.
  void spoil() {
    _spoiled = true;
    _last = null;
  }

  void up(PointerEvent event) {
    if (_down.remove(event.pointer) == null) return;
    if (event is PointerCancelEvent) spoil();
    if (_down.isNotEmpty) return;
    _tooLong?.cancel();
    if (_spoiled) return;
    final last = _last;
    if (last != null &&
        last.fingers == _fingers &&
        // Which of more fingers comes first changes.
        (_first - last.at).distance <= _sameFinger * (_fingers > 1 ? 4 : 1)) {
      _last = null;
      onDoubleTap(_fingers, _first);
      return;
    }
    _last = (fingers: _fingers, at: _first);
    _forget = Timer(kDoubleTapTimeout, () => _last = null);
  }

  void dispose() {
    _tooLong?.cancel();
    _forget?.cancel();
  }
}
