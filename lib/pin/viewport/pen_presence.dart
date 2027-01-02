import 'dart:async';

import 'package:flutter/foundation.dart';

/// Where the pen is, for all the views of a screen: what touches one of them
/// while the pen writes in another is the palm too. Notifies when the pen
/// comes down.
class PenPresence extends ChangeNotifier {
  int? _pointer;
  Timer? _after;

  /// Between two words the hand moves too.
  static const _pause = Duration(milliseconds: 400);

  /// It has been used here: a hand may rest on the pages.
  bool get wasUsed => _wasUsed;
  var _wasUsed = false;

  /// It is on the pages, or was lifted just now.
  bool get isNear => _pointer != null || (_after?.isActive ?? false);

  void down(int pointer) {
    _pointer = pointer;
    _wasUsed = true;
    notifyListeners();
  }

  void up(int pointer) {
    if (pointer != _pointer) return;
    _pointer = null;
    _after?.cancel();
    _after = Timer(_pause, () {});
  }

  @override
  void dispose() {
    _after?.cancel();
    super.dispose();
  }
}
