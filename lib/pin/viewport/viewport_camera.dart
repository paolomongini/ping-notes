import 'dart:math';
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// Which part of the world a viewport shows, and how big.
///
/// [origin] is the world point (PDF points) at the viewport's top-left
/// corner; [scale] is screen pixels per point. All moves keep the content in
/// reach: a column narrower than the view is centered (sheets opened at its
/// sides move it only if they need the room), a wider one can be
/// panned edge to edge, and vertical scrolling stops at the ends.
class ViewportCamera extends ChangeNotifier {
  new({this.minScale = 0.1, this.maxScale = 10, this.start});

  /// What to show at first instead of the whole width: the middle of its left
  /// side, and how wide it is, in the world.
  final ({Offset left, double width})? start;

  final double minScale;
  final double maxScale;

  double _scale = 1;
  Offset _origin = Offset.zero;
  Size _view = Size.zero;
  Rect _content = Rect.zero;
  Rect _column = Rect.zero;
  Rect _fit = Rect.zero;
  var _initialized = false;

  double get scale => _scale;
  Offset get origin => _origin;
  Size get viewSize => _view;
  Rect get content => _content;

  /// The world rectangle currently on screen.
  Rect get visibleWorld => _origin & (_view / _scale);

  Offset toScreen(Offset world) => (world - _origin) * _scale;
  Offset toWorld(Offset screen) => _origin + screen / _scale;
  Rect rectToScreen(Rect world) =>
      Rect.fromPoints(toScreen(world.topLeft), toScreen(world.bottomRight));

  /// Updates the view size and content bounds (after a resize or when pages
  /// change). The first call fits the content width to the view.
  ///
  /// If the width was fitted to the view, it stays fitted when the view gets
  /// wider or narrower (a resized window, the sidebar).
  ///
  /// Does not notify: called during layout. Returns whether anything
  /// changed, so the caller can call [notifyConfigured] after the frame.
  ///
  /// [column] is the part of [content] with the numbered pages (all of it if
  /// null): only its left and right count. [fit] is what [fitWidth] fits:
  /// [content] without the post-its that stick out of it.
  bool configure(Size view, Rect content, {Rect? column, Rect? fit}) {
    final fitted = fit ?? content;
    if (view == _view &&
        content == _content &&
        (column ?? content) == _column &&
        fitted == _fit &&
        _initialized) {
      return false;
    }
    final pages = column ?? content;
    Rect? refit;
    if (_initialized) {
      if (view.width != _view.width) {
        refit = _isFitted(_column)
            ? pages
            : _isFitted(_fit)
            ? fitted
            : null;
      } else if (fitted.width < _fit.width &&
          !_isFitted(_column) &&
          _isFitted(_fit)) {
        // Fitted with sheets open, and one was closed.
        refit = fitted;
      }
    }
    _view = view;
    _content = content;
    _fit = fitted;
    _column = pages;
    if (!_initialized && !view.isEmpty) {
      _initialized = true;
      if (start case (:final left, :final width)?) {
        _scale = (view.width / width).clamp(minScale, maxScale);
        _origin = left - Offset(0, view.height / _scale / 2);
      } else {
        _scale = _fitWidthScale(_column);
        _origin = Offset(_column.left, content.top);
      }
    } else if (refit != null) {
      _scale = _fitWidthScale(refit);
    }
    _clamp();
    return true;
  }

  /// See [configure].
  void notifyConfigured() => notifyListeners();

  /// The zoom relative to the numbered pages fitted in width (1 = fitted).
  ///
  /// Fitted with sheets open also counts as fitted: a notebook opens with
  /// all of them closed.
  double get relativeZoom =>
      _isFitted(_fit) ? 1 : _scale / _fitWidthScale(_column);

  bool _isFitted(Rect part) => (_scale - _fitWidthScale(part)).abs() < 1e-6;

  /// Goes back to a remembered view: world point [origin] at the top left,
  /// [relativeZoom] as it was then.
  void restore(Offset origin, double relativeZoom) {
    _scale = (_fitWidthScale(_column) * relativeZoom).clamp(minScale, maxScale);
    _origin = origin;
    _clamp();
    notifyListeners();
  }

  /// Exactly there, as [origin] and [scale] were a moment ago.
  void goBack(Offset origin, double scale) {
    _scale = scale;
    _origin = origin;
    _clamp();
    notifyListeners();
  }

  void panByScreen(Offset delta) {
    _origin -= delta / _scale;
    _clamp();
    notifyListeners();
  }

  /// Zooms by [factor] keeping the world point under [focal] (screen) still.
  void zoomAt(Offset focal, double factor) {
    final anchor = toWorld(focal);
    _scale = (_scale * factor).clamp(minScale, maxScale);
    _origin = anchor - focal / _scale;
    _clamp();
    notifyListeners();
  }

  /// Fits the content width to the view, keeping the world point at
  /// [focal] (screen) at the same height.
  void fitWidth({Offset? focal}) {
    final anchorY = toWorld(focal ?? Offset.zero).dy;
    _scale = _fitWidthScale(_fit);
    _origin = Offset(_fit.left, anchorY - (focal?.dy ?? 0) / _scale);
    _clamp();
    notifyListeners();
  }

  /// Scrolls so that world [y] is at the top of the view.
  void jumpTo(double y) {
    _origin = Offset(_origin.dx, y);
    _clamp();
    notifyListeners();
  }

  /// Pans just enough to show [world], its nearest edge first if it does not
  /// fit. Up and down only if none of its height is in view.
  void reveal(Rect world) {
    final view = visibleWorld;
    var x = _origin.dx, y = _origin.dy;
    if (world.width > view.width) {
      x = world.center.dx > view.center.dx
          ? world.left
          : world.right - view.width;
    } else if (world.right > view.right) {
      x = world.right - view.width;
    } else if (world.left < view.left) {
      x = world.left;
    }
    if (world.bottom <= view.top || world.top >= view.bottom) y = world.top;
    if (Offset(x, y) == _origin) return;
    _origin = Offset(x, y);
    _clamp();
    notifyListeners();
  }

  double _fitWidthScale(Rect part) => part.width <= 0 || _view.width <= 0
      ? 1
      : (_view.width / part.width).clamp(minScale, maxScale);

  void _clamp() {
    if (_view.isEmpty) return;
    final visibleWidth = _view.width / _scale;
    final visibleHeight = _view.height / _scale;

    final double x;
    if (_content.width <= visibleWidth) {
      x = (_column.center.dx - visibleWidth / 2).clamp(
        _content.right - visibleWidth,
        _content.left,
      );
    } else {
      x = _origin.dx.clamp(_content.left, _content.right - visibleWidth);
    }

    final double y;
    if (_content.height <= visibleHeight) {
      y = _content.top;
    } else {
      y = _origin.dy.clamp(_content.top, _content.bottom - visibleHeight);
    }
    _origin = Offset(x, y);
  }

  /// Log-scale factor for a scroll-wheel zoom of [scrollDelta] pixels.
  static double wheelZoomFactor(double scrollDelta) =>
      pow(2, -scrollDelta / 240).toDouble();
}
