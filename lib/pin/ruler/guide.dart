import 'dart:math';
import 'dart:ui';

import 'package:ping_notes/pin/editor/number_panel.dart';

/// The lines of a paper that guides can lie on: every [step] from [corner],
/// across the page and, with [columns], down it too.
typedef PaperLines = ({Offset corner, double step, bool columns});

/// How many squares of side [square] are as long as [length].
String inSquares(double length, double square) =>
    '${shortNumber(length / square, decimals: 1)} s';

/// What a pen follows after a press beside the ruler or the protractor.
/// It covers all the way the pen has gone, as on paper.
sealed class Guide {
  /// The line so far, from where it began to [pen].
  List<Offset> extend(Offset pen);

  /// How long or how wide it is now; also in squares of this side.
  String measure({double? square});

  /// No longer than this between two points of the line.
  static const _piece = 6.0;
}

final class LineGuide extends Guide {
  /// Along the line through [origin], towards [direction] (one point long).
  new(this.origin, this.direction);

  final Offset origin;
  final Offset direction;
  double? _from, _to;

  @override
  List<Offset> extend(Offset pen) {
    final away = pen - origin;
    final at = away.dx * direction.dx + away.dy * direction.dy;
    final from = _from = min(_from ?? at, at);
    final to = _to = max(_to ?? at, at);
    final pieces = ((to - from) / Guide._piece).ceil();
    return [
      for (var i = 0; i <= pieces; i++)
        origin +
            direction * (pieces == 0 ? from : from + (to - from) * i / pieces),
    ];
  }

  @override
  String measure({double? square}) {
    final length = (_to ?? 0) - (_from ?? 0);
    return [
      '${(length * 2.54 / 72).toStringAsFixed(1)} cm',
      if (square != null) inSquares(length, square),
    ].join('  ·  ');
  }
}

/// Around [center]. Arcs of 30, 45, 60… degrees are easy to hit, and so is
/// the whole circle.
final class ArcGuide extends Guide {
  new(this.center, this.radius);

  final Offset center;
  final double radius;

  // In degrees, clockwise from the right; they go on past a whole turn.
  double? _begin;
  double _last = 0, _from = 0, _to = 0;

  static const _near = 2.0;

  @override
  List<Offset> extend(Offset pen) {
    final away = pen - center;
    // At the center there is no direction.
    if (_begin == null || away.distance > radius * 0.05) {
      final at = away.direction * 180 / pi;
      if (_begin == null) {
        final quarter = (at / 90).round() * 90.0;
        _begin = _last = _from = _to = (at - quarter).abs() <= _near
            ? quarter
            : at;
      } else {
        // The short way round from the last point.
        _last += (at - _last + 180) % 360 - 180;
        _from = min(_from, _last);
        _to = max(_to, _last);
      }
    }
    final sweep = degrees, begin = _begin!;
    // What is rounded is the end that went farther.
    final from = _to - begin >= begin - _from ? _from : _to - sweep;
    final pieces = max(
      (sweep / 3).ceil(),
      (sweep * pi / 180 * radius / Guide._piece).ceil(),
    );
    return [
      for (var i = 0; i <= pieces; i++)
        center +
            Offset.fromDirection(
              (pieces == 0 ? from : from + sweep * i / pieces) * pi / 180,
              radius,
            ),
    ];
  }

  /// How wide the arc is.
  double get degrees {
    final sweep = _to - _from;
    if (sweep >= 360 - 2 * _near) return 360;
    final round = (sweep / 15).round() * 15.0;
    return round > 0 && (sweep - round).abs() <= _near ? round : sweep;
  }

  @override
  String measure({double? square}) => '${degrees.round()}°';
}
