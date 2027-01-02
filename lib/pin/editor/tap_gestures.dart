import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// What some taps on the pages do, chosen in the settings. Saved by
/// their order: new ones go at the end.
enum TapAction {
  nothing('Nothing', Icons.block),
  undo('Undo', Icons.undo),
  redo('Redo', Icons.redo),
  fitWidth('Fit the width', Icons.fit_screen),
  eraser('Pen or eraser', Icons.auto_fix_normal),

  /// Until something is erased; then the tool of before is back.
  eraserOnce('Eraser, once', Icons.auto_fix_normal);

  new(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// Recognizes double and triple taps of one or more fingers from the touches
/// it is told about. Strict, as they may undo what was written: the fingers come
/// and go quickly, without moving, each time at the same place.
class FingerTaps {
  new({required this.onTaps, required this.waitsForThird});

  /// With how many fingers, how many times (2 or 3), and where the first
  /// finger was.
  final void Function(int fingers, int times, Offset at) onTaps;

  /// Whether three taps of so many fingers mean something: two of them must
  /// then wait a little.
  final bool Function(int fingers) waitsForThird;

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

  /// The taps before.
  ({int fingers, int times, Offset at})? _last;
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
    _finish();
  }

  /// The pen came: the taps before it may have been the palm.
  void cancel() {
    _spoiled = true;
    _last = null;
    _forget?.cancel();
  }

  /// No other tap follows the ones before.
  void _finish() {
    _forget?.cancel();
    final last = _last;
    _last = null;
    if (last != null && last.times == 2) {
      onTaps(last.fingers, last.times, last.at);
    }
  }

  void up(PointerEvent event) {
    if (_down.remove(event.pointer) == null) return;
    if (event is PointerCancelEvent) spoil();
    if (_down.isNotEmpty) return;
    _tooLong?.cancel();
    if (_spoiled) return;
    final last = _last;
    final follows =
        last != null &&
        last.fingers == _fingers &&
        // Which of more fingers comes first changes.
        (_first - last.at).distance <= _sameFinger * (_fingers > 1 ? 4 : 1);
    if (!follows) _finish();
    final times = follows ? last.times + 1 : 1;
    if (times == 3 || times == 2 && !waitsForThird(_fingers)) {
      _last = null;
      onTaps(_fingers, times, _first);
      return;
    }
    _last = (fingers: _fingers, times: times, at: _first);
    _forget = Timer(kDoubleTapTimeout, _finish);
  }

  void dispose() {
    _tooLong?.cancel();
    _forget?.cancel();
  }
}
