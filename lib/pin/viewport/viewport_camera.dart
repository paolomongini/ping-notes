import 'dart:math';
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// Which part of the world a viewport shows, and how big.
///
/// [origin] is the world point (PDF points) at the viewport's top-left
/// corner; [scale] is screen pixels per point. All moves keep the content in
/// reach: a column narrower than the view is centered, a wider one can be
/// panned edge to edge, and vertical scrolling stops at the ends.
class ViewportCamera extends ChangeNotifier {
  new({this.minScale = 0.1, this.maxScale = 10});

  final double minScale;
  final double maxScale;

  double _scale = 1;
  Offset _origin = Offset.zero;
  Size _view = Size.zero;
  Rect _content = Rect.zero;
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
  /// Does not notify: called during layout.
  void configure(Size view, Rect content) {
    if (view == _view && content == _content && _initialized) return;
    _view = view;
    _content = content;
    if (!_initialized && !view.isEmpty) {
      _initialized = true;
      _scale = _fitWidthScale();
      _origin = content.topLeft;
    }
    _clamp();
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
    _scale = _fitWidthScale();
    _origin = Offset(_content.left, anchorY - (focal?.dy ?? 0) / _scale);
    _clamp();
    notifyListeners();
  }

  /// Scrolls so that world [y] is at the top of the view.
  void jumpTo(double y) {
    _origin = Offset(_origin.dx, y);
    _clamp();
    notifyListeners();
  }

  double _fitWidthScale() => _content.width <= 0 || _view.width <= 0
      ? 1
      : (_view.width / _content.width).clamp(minScale, maxScale);

  void _clamp() {
    if (_view.isEmpty) return;
    final visibleWidth = _view.width / _scale;
    final visibleHeight = _view.height / _scale;

    final double x;
    if (_content.width <= visibleWidth) {
      x = _content.center.dx - visibleWidth / 2;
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
