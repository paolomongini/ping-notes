import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/editor/number_panel.dart';
import 'package:saber/pin/ruler/guide.dart';
import 'package:saber/pin/viewport/viewport_camera.dart';

enum RulerKind {
  ruler('Ruler', Icons.straighten),
  protractor('Protractor', Icons.architecture);

  new(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// The ruler where it is now, in world points. The pen draws on the lines
/// [above] and [below], a little out of its edges.
typedef RulerPlace = ({
  Offset center,

  /// Along it, and across it towards [below]; one point long.
  Offset along,
  Offset across,
  double halfLength,
  double halfWidth,

  /// How far the two lines are from the center.
  double above,
  double below,

  /// The crossings of the paper that the two lines go through, if it was put
  /// there for them.
  List<Offset> crossings,
});

/// The ruler and the protractor: one at a time lies on the pages, moves with
/// them, and guides the pen that starts beside it.
///
/// The ruler is always as thick on screen; the protractor belongs to the
/// drawing, and grows with the zoom.
class RulerController extends ChangeNotifier {
  new({required this.camera, required this.linesAt});

  final ViewportCamera camera;

  /// The lines of the paper under a point, in world points; null if it has
  /// none to follow.
  final PaperLines? Function(Offset world) linesAt;

  /// Which one is shown, or null; and whether it follows the paper. Apart
  /// from the rest: it does not change while they move.
  final mode = ValueNotifier<({RulerKind? shown, bool snaps})>((
    shown: null,
    snaps: stows.pinRulerSnaps.value,
  ));

  RulerKind? get shown => mode.value.shown;
  bool get snaps => mode.value.snaps;

  /// The one the button shows.
  RulerKind get last => _last;
  var _last = RulerKind.ruler;

  Offset _center = Offset.zero;

  /// Degrees from 0 to 180, counterclockwise as in geometry. Whole ones,
  /// unless typed.
  double get angle => _angle;
  double _angle = 0;

  /// Before it follows the paper.
  double _radius = 0;

  /// The radius was typed: it stays so, whatever the paper.
  var _typedRadius = false;

  /// What the pen is following; the ruler stays still meanwhile (the hand
  /// that holds the pen may rest on it).
  Guide? get guide => _guide;
  Guide? _guide;

  // Screen pixels.
  static const _thickness = 72.0;

  /// Between an edge and the line that the pen draws.
  static const gap = 3.0;

  /// How far from an edge a pen still follows it: outside and inside.
  static const _outside = 28.0;
  static const _inside = 12.0;

  /// Angles that are easy to hit.
  static const _easy = [0, 30, 45, 60, 90, 120, 135, 150, 180];

  // ---- Shown or not ----

  void toggle() => shown == null ? show(_last) : hide();

  void hide() {
    mode.value = (shown: null, snaps: snaps);
    _touching = _dragging = false;
    notifyListeners();
  }

  void show(RulerKind kind) {
    final view = camera.visibleWorld;
    if (shown == null || !view.contains(_center)) _center = view.center;
    if (_radius == 0 || _radius * 2 > view.longestSide * 1.5) {
      _radius = view.shortestSide * 0.28;
      _typedRadius = false;
    }
    _last = kind;
    mode.value = (shown: kind, snaps: snaps);
    notifyListeners();
  }

  void setSnaps({required bool snaps}) {
    stows.pinRulerSnaps.value = snaps;
    _typedRadius = false;
    mode.value = (shown: shown, snaps: snaps);
    notifyListeners();
  }

  // ---- Where they are ----

  PaperLines? get _lines => snaps ? linesAt(_center) : null;

  /// At these angles no line of the paper goes the way of the ruler, but its
  /// two lines can go through the crossings.
  bool _meetsCrossings(PaperLines? lines) =>
      lines != null &&
      lines.columns &&
      const [30.0, 60.0, 120.0, 150.0].contains(_angle);

  /// Between the lines that go the way of the ruler; null if none do.
  double? _stepOf(PaperLines? lines) => lines == null
      ? null
      : switch (_angle) {
          0.0 => lines.step,
          90.0 when lines.columns => lines.step,
          // Through the crossings.
          45.0 || 135.0 when lines.columns => lines.step / sqrt2,
          _ => null,
        };

  /// Whether to show where it will go: at other angles the ruler stays where
  /// it is let go.
  bool get hasProjection =>
      isLoose &&
      (shown != RulerKind.ruler ||
          _stepOf(_lines) != null ||
          _meetsCrossings(_lines));

  RulerPlace get ruler {
    final scale = camera.scale;
    final turn = -_angle * pi / 180;
    final along = Offset(cos(turn), sin(turn));
    final across = Offset(-along.dy, along.dx);
    double offsetOf(Offset point) =>
        point.dx * across.dx + point.dy * across.dy;
    final apart = gap / scale;
    var half = _thickness / 2 / scale;
    final raw = offsetOf(_center);
    var at = raw, above = -half - apart, below = half + apart;

    final lines = _lines;
    final step = _stepOf(lines);
    if (step != null) {
      // Between two lines of the paper, without covering them.
      final first = offsetOf(lines!.corner);
      final between = max(1, (_thickness / scale / step).round()) * step;
      double nearest(double offset) =>
          first + ((offset - first) / step).round() * step;
      if (between * scale <= _thickness * 2.2) {
        at = nearest(raw - between / 2) + between / 2;
        above = -between / 2;
        below = between / 2;
        half = between / 2 - apart;
      } else {
        // Seen from very near the lines are too far: only one edge has one.
        at = nearest(raw + above) - above;
      }
    }
    var center = _center + across * (at - raw);
    var crossings = const <Offset>[];
    if (_meetsCrossings(lines)) {
      final (:corner, :step, columns: _) = lines!;
      Offset whole(Offset at) =>
          Offset(at.dx.roundToDouble(), at.dy.roundToDouble());
      // From a crossing on one line to one on the other: the one that
      // changes the thickness least.
      final wide = below - above;
      final foot = whole(across * (wide / step));
      var over = foot * step;
      for (var x = -2.0; x <= 2; x++) {
        for (var y = -2.0; y <= 2; y++) {
          final other = (foot + Offset(x, y)) * step;
          if ((offsetOf(other) - wide).abs() < (offsetOf(over) - wide).abs()) {
            over = other;
          }
        }
      }
      final both = (offsetOf(over) - wide).abs() <= wide * 0.35;
      if (both) {
        below = offsetOf(over) / 2;
        above = -below;
        half = below - apart;
      }
      // The middle of the upper line, where the ruler counts from, is on a
      // crossing.
      final crossing =
          corner + whole((_center + across * above - corner) / step) * step;
      center = crossing - across * above;
      crossings = [crossing, if (both) crossing + over];
    }
    return (
      center: center,
      along: along,
      across: across,
      halfLength: max(240, camera.viewSize.longestSide * 0.4) / scale,
      halfWidth: half,
      above: above,
      below: below,
      crossings: crossings,
    );
  }

  /// The pen draws on the circle; the protractor ends just inside.
  ({Offset center, double radius}) get protractor {
    final lines = _lines;
    if (lines == null) return (center: _center, radius: _radius);
    final (:corner, :step, :columns) = lines;
    double nearest(double at, double first) =>
        first + ((at - first) / step).round() * step;
    return (
      center: Offset(
        columns ? nearest(_center.dx, corner.dx) : _center.dx,
        nearest(_center.dy, corner.dy),
      ),
      radius: _typedRadius ? _radius : max(1, (_radius / step).round()) * step,
    );
  }

  // ---- The measure in the middle ----

  static const _centimetre = 72 / 2.54;

  /// The angle of the ruler in degrees, or the radius of the protractor in
  /// centimetres.
  double get measure =>
      shown == RulerKind.protractor ? protractor.radius / _centimetre : _angle;

  String get measureText => shown != RulerKind.protractor
      ? '${shortNumber(_angle)}°'
      : _typedRadius
      ? 'r ${shortNumber(measure)} cm'
      : 'r ${measure.toStringAsFixed(1)} cm';

  /// Exactly this, as typed.
  void setMeasure(double value) {
    if (_guide != null || shown == null || !value.isFinite) return;
    if (shown == RulerKind.protractor) {
      _radius = value.clamp(0.5, 100) * _centimetre;
      _typedRadius = true;
    } else {
      // To a hundredth, as it is written.
      _freeAngle = _angle = (value * 100).round() % 18000 / 100;
    }
    notifyListeners();
  }

  /// Where the measure is written, on screen; null if it cannot be changed
  /// now.
  Rect? get measureBox {
    if (_guide != null) return null;
    switch (shown) {
      case null:
        return null;
      case RulerKind.ruler:
        return Rect.fromCenter(
          center: camera.toScreen(shownRuler.center),
          width: 76,
          height: 40,
        );
      case RulerKind.protractor:
        final place = shownProtractor;
        final radius = place.radius * camera.scale;
        if (!hasRoomForMeasure(radius)) return null;
        return Rect.fromCenter(
          center: camera.toScreen(place.center) + measureOffset,
          width: min(112, radius * 1.4),
          height: 36,
        );
    }
  }

  /// On the protractor it is never on the center.
  static const measureOffset = Offset(0, 28);
  static bool hasRoomForMeasure(double radius) => radius > 50;

  /// It was only touched, not moved: it goes back to where it was.
  void tapped() {
    _center = _beforeDrag;
    notifyListeners();
  }

  // ---- Who gets a press ----

  /// How far inside the body [world] is, from the nearest edge, in screen
  /// pixels; negative outside, null beyond the ends.
  double? _depth(Offset world) {
    final scale = camera.scale;
    switch (shown) {
      case null:
        return null;
      case RulerKind.ruler:
        final place = shownRuler;
        final away = world - place.center;
        final along = away.dx * place.along.dx + away.dy * place.along.dy;
        if (along.abs() > place.halfLength) return null;
        final across = away.dx * place.across.dx + away.dy * place.across.dy;
        return (place.halfWidth - across.abs()) * scale;
      case RulerKind.protractor:
        final place = shownProtractor;
        return (place.radius - gap / scale - (world - place.center).distance) *
            scale;
    }
  }

  /// Whether the mouse would grab it at [world].
  bool grabsAt(Offset world, {required bool drawing}) =>
      (_depth(world) ?? -1) > (drawing ? _insideNow : 0);

  /// A finger has it: another one, anywhere, turns or resizes it.
  var _touching = false;

  /// Whether a press moves the ruler instead of going to the pages. Fingers
  /// take all of it. A pen that draws ([drawing]) never does, and the mouse
  /// only far from the edges: near them they draw.
  bool takes(PointerDownEvent event, {required bool drawing}) {
    if (shown == null) return false;
    if (event.kind == PointerDeviceKind.touch && _touching) return true;
    final depth = _depth(camera.toWorld(event.localPosition));
    if (depth == null || depth < 0) return false;
    // Also a pen can tap the measure to change it.
    if (event.kind == PointerDeviceKind.stylus &&
        (measureBox?.contains(event.localPosition) ?? false)) {
      return true;
    }
    return switch (event.kind) {
      PointerDeviceKind.touch => true,
      PointerDeviceKind.mouse =>
        event.buttons == kPrimaryMouseButton &&
            (!drawing || depth > _insideNow),
      PointerDeviceKind.stylus => !drawing,
      _ => false,
    };
  }

  /// Less on a small protractor, or it could not be grabbed.
  double get _insideNow => shown == RulerKind.protractor
      ? min(_inside, protractor.radius * camera.scale / 3)
      : _inside;

  /// What a pen pressed at [world] follows; null if it is not beside an edge.
  /// Then [endGuide] must be called.
  Guide? startGuide(Offset world) {
    final depth = _depth(world);
    if (depth == null || depth < -_outside) return null;
    // A finger may be holding it: it goes to its place at once.
    _settle();
    switch (shown!) {
      case RulerKind.ruler:
        final place = ruler;
        final away = world - place.center;
        final isBelow =
            away.dx * place.across.dx + away.dy * place.across.dy >= 0;
        _guide = LineGuide(
          place.center + place.across * (isBelow ? place.below : place.above),
          place.along,
        );
      case RulerKind.protractor:
        final (:center, :radius) = protractor;
        _guide = ArcGuide(center, radius);
    }
    notifyListeners();
    return _guide;
  }

  /// The guide goes on: what it measures is shown.
  void guideMoved() => notifyListeners();

  void endGuide() {
    if (_guide == null) return;
    _guide = null;
    notifyListeners();
  }

  // ---- Moving, turning, resizing ----

  /// Being moved. If it follows the paper it is then shown where the fingers
  /// take it, without jumps, and [ruler] or [protractor] are where it will go
  /// when it is let go.
  var _dragging = false;

  /// As the fingers have turned it, in degrees; [angle] is a whole one.
  double _freeAngle = 0;

  Offset _beforeDrag = Offset.zero;

  // Since the last [dragStart], already taken in.
  double _turned = 0, _zoomed = 1;

  /// Also when a finger is added or lifted, and the others go on.
  void dragStart({required bool touch}) {
    if (!_dragging) {
      _settle();
      _beforeDrag = _center;
    }
    _dragging = true;
    _touching = touch;
    _turned = 0;
    _zoomed = 1;
  }

  /// All fingers are up: it goes to its place.
  void dragEnd() {
    _settle();
    _dragging = _touching = false;
    notifyListeners();
  }

  /// From here on it really is where it follows the paper.
  void _settle() {
    switch (shown) {
      case null:
        break;
      case RulerKind.ruler:
        _center = ruler.center;
      case RulerKind.protractor:
        final place = protractor;
        _center = place.center;
        _radius = place.radius;
    }
    _freeAngle = _angle;
  }

  /// Whether it is away from the place where it will go, which is then shown
  /// too.
  bool get isLoose => _dragging && _guide == null && _lines != null;

  /// The ruler as shown: see [isLoose].
  RulerPlace get shownRuler {
    final place = ruler;
    if (!isLoose) return place;
    final along = Offset.fromDirection(-_freeAngle * pi / 180);
    return (
      center: _center,
      along: along,
      across: Offset(-along.dy, along.dx),
      halfLength: place.halfLength,
      halfWidth: place.halfWidth,
      above: place.above,
      below: place.below,
      crossings: const [],
    );
  }

  /// The protractor as shown.
  ({Offset center, double radius}) get shownProtractor =>
      isLoose ? (center: _center, radius: _radius) : protractor;

  /// One or two fingers: [by] and [focal] on screen, [rotation] (clockwise)
  /// and [zoom] since [dragStart].
  void drag({
    required Offset focal,
    required Offset by,
    required double rotation,
    required double zoom,
  }) {
    final turn = rotation - _turned, grown = zoom / _zoomed;
    _turned = rotation;
    _zoomed = zoom;
    if (_guide != null || shown == null) return;
    _center += by / camera.scale;
    switch (shown!) {
      case RulerKind.ruler:
        if (turn != 0) {
          _turnAround(camera.toWorld(focal), turn);
          _freeAngle -= turn * 180 / pi;
          final free = _freeAngle % 180;
          _angle =
              _easy
                  .firstWhere(
                    (easy) => (free - easy).abs() <= 1.5,
                    orElse: free.round,
                  )
                  .toDouble() %
              180;
        }
      case RulerKind.protractor:
        if (grown != 1) _resizeTo(_radius * grown);
    }
    notifyListeners();
  }

  /// [turn] is clockwise, in radians.
  void _turnAround(Offset point, double turn) {
    final away = _center - point;
    _center =
        point +
        Offset(
          away.dx * cos(turn) - away.dy * sin(turn),
          away.dx * sin(turn) + away.dy * cos(turn),
        );
  }

  void _resizeTo(double radius) {
    _radius = radius.clamp(24 / camera.scale, 3000.0);
    _typedRadius = false;
  }

  /// The wheel over it: a degree at a time (see [_turnBy]), or a square when
  /// it follows the paper. [time] is when, to tell a quick turn of the wheel.
  /// False if it is not for it.
  bool wheel(Offset screen, double by, {Duration? time}) {
    final depth = _depth(camera.toWorld(screen));
    if (depth == null || depth < 0 || by == 0) return false;
    if (_guide != null) return true;
    // A notch is a whole step; touchpads send many small ones.
    _wheel += by.abs() >= 20 ? by.sign : by / 20;
    final steps = _wheel.truncate();
    _wheel -= steps;
    if (steps == 0) return true;
    if (shown == RulerKind.ruler) {
      final since = time == null || _wheelTime == null
          ? null
          : time - _wheelTime!;
      _wheelTime = time;
      _turnBy(
        -steps,
        goesOn: since != null && since < _pause,
        isQuick: since != null && since < _quick && by.abs() >= 20,
      );
    } else {
      final lines = _lines;
      _resizeTo(
        lines == null
            ? _radius * pow(1.05, -steps)
            : max(lines.step, protractor.radius - steps * lines.step),
      );
    }
    notifyListeners();
    return true;
  }

  double _wheel = 0;
  Duration? _wheelTime;

  /// Steps of the wheel that an easy angle still takes before letting go.
  var _held = 0;

  static const _pause = Duration(milliseconds: 300);
  static const _quick = Duration(milliseconds: 90);

  /// A degree each step, three if the wheel [isQuick]. It never goes past an
  /// easy angle without stopping there, and while the wheel [goesOn] it stays
  /// a little; after a pause the next step leaves it at once.
  void _turnBy(int steps, {required bool goesOn, required bool isQuick}) {
    if (!goesOn) _held = 0;
    final way = steps.sign;
    for (var i = 0; i < steps.abs(); i++) {
      if (_held > 0) {
        _held--;
        continue;
      }
      for (var degree = 0; degree < (isQuick ? 3 : 1); degree++) {
        // From a typed angle to the next whole one.
        final from = way > 0 ? _angle.floor() : _angle.ceil();
        _angle = (from + way) % 180;
        if (_easy.contains(_angle)) {
          _held = 4;
          break;
        }
      }
    }
    _freeAngle = _angle;
  }

  @override
  void dispose() {
    mode.dispose();
    super.dispose();
  }
}
