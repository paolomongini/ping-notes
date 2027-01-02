import 'dart:math';
import 'dart:ui';

import 'package:material_ui/material_ui.dart' show Colors, CustomPainter;
import 'package:perfect_freehand/perfect_freehand.dart';
import 'package:ping_notes/components/canvas/_circle_stroke.dart';
import 'package:ping_notes/components/canvas/_rectangle_stroke.dart';
import 'package:ping_notes/components/canvas/_stroke.dart';
import 'package:ping_notes/components/canvas/pencil_shader.dart';
import 'package:ping_notes/data/tools/highlighter.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:sbn/has_size.dart';
import 'package:sbn/tool_id.dart';

/// Turns Pin strokes into Saber strokes, so Pin draws ink with exactly
/// Saber's pen engine (perfect_freehand polygons, smoothing, pencil shader).
abstract final class StrokeRender {
  /// One Saber stroke per element. Elements are immutable, so the polygon is
  /// computed once and reused across frames, page versions and panes.
  static final _cache = Expando<Stroke>('saber stroke');

  static Stroke penStroke(StrokeElement element) =>
      _cache[element] ??= _build(element);

  static Stroke _build(StrokeElement e) {
    final pen = e.pen;
    // JSON may hold whole numbers as ints; perfect_freehand wants doubles.
    double? number(String key) => (pen[key] as num?)?.toDouble();
    final options = StrokeOptions.fromJson({
      's': e.size,
      't': number('thinning'),
      'sm': number('smoothing'),
      'sl': number('streamline'),
      'sp': pen['simulatePressure'],
      'ts': number('taperStart'),
      'te': number('taperEnd'),
      'cs': pen['capStart'],
      'ce': pen['capEnd'],
    })..isComplete = true;
    final tool = ToolId.parsePenType(e.tool, fallback: ToolId.fountainPen);
    const page = HasSize(Size.zero);
    final color = Color(e.color);

    switch (e.shape) {
      case CircleShape(:final cx, :final cy, :final radius):
        return CircleStroke(
          color: color,
          pressureEnabled: e.pressure,
          options: options,
          pageIndex: 0,
          page: page,
          toolId: tool,
          center: Offset(cx, cy),
          radius: radius,
        );
      case RectShape(:final rect):
        return RectangleStroke(
          color: color,
          pressureEnabled: e.pressure,
          options: options,
          pageIndex: 0,
          page: page,
          toolId: tool,
          rect: Rect.fromLTWH(rect.x, rect.y, rect.width, rect.height ?? 0),
        );
      case null:
        break;
    }

    final stroke = Stroke(
      color: color,
      pressureEnabled: e.pressure,
      options: options,
      pageIndex: 0,
      page: page,
      toolId: tool,
    );
    final points = e.points;
    for (var i = 0; i + 2 < points.length; i += 3) {
      final pressure = points[i + 2];
      stroke.addPoint(
        Offset(points[i], points[i + 1]),
        pressure.isNaN ? null : pressure,
      );
    }
    // addPoint turns simulated pressure off when a point has pressure;
    // keep what the stroke was saved with, as Saber does when loading.
    options.simulatePressure = pen['simulatePressure'] as bool? ?? true;
    return stroke;
  }
}

/// Paints the ink of one page in page coordinates, scaled to the widget.
/// Mirrors Saber's CanvasPainter: highlighters on one layer per color,
/// pencil shader when zoomed in enough, exact shapes, two polygon qualities.
class InkPainter extends CustomPainter {
  new({
    required this.strokes,
    required this.pageWidth,
    required this.scale,
    this.pencilShader,
  });

  final List<StrokeElement> strokes;

  /// Page width in points; the canvas is scaled from it to the widget size.
  final double pageWidth;

  /// Screen pixels per point, to pick polygon quality and pencil rendering.
  final double scale;

  final FragmentShader? pencilShader;

  static const _zoomThreshold = 0.9;

  @override
  void paint(Canvas canvas, Size size) {
    if (strokes.isEmpty) return;
    canvas.save();
    canvas.scale(size.width / pageWidth);
    final pageRect = Offset.zero & (size / (size.width / pageWidth));
    _paintHighlighters(canvas, pageRect);
    _paintOthers(canvas);
    canvas.restore();
  }

  /// The low quality skips points, and shapes would lose their corners.
  Path _path(Stroke s) =>
      scale < _zoomThreshold &&
          s.toolId != ToolId.shapePen &&
          !(s.options.smoothing == 0 && s.options.streamline == 0)
      ? s.lowQualityPath
      : s.highQualityPath;

  void _paintHighlighters(Canvas canvas, Rect pageRect) {
    final layerPaint = Paint()
      ..blendMode = BlendMode.darken
      ..color = Colors.white.withAlpha(Highlighter.alpha);
    Color? layerColor;
    for (final element in strokes) {
      final stroke = StrokeRender.penStroke(element);
      if (stroke.toolId != ToolId.highlighter) continue;
      final color = stroke.color.withValues(alpha: 1);
      if (color != layerColor) {
        if (layerColor != null) canvas.restore();
        canvas.saveLayer(pageRect, layerPaint);
        layerColor = color;
      }
      canvas.drawPath(_path(stroke), Paint()..color = color);
    }
    if (layerColor != null) canvas.restore();
  }

  void _paintOthers(Canvas canvas) {
    final paint = Paint();
    for (final element in strokes) {
      final stroke = StrokeRender.penStroke(element);
      if (stroke.toolId == ToolId.highlighter) continue;
      final size = stroke.options.size;
      paint
        ..color = stroke.color
        ..shader = null
        ..maskFilter = null
        ..style = PaintingStyle.fill;

      if (stroke.toolId == ToolId.pencil) {
        final shader = pencilShader;
        if (shader != null && scale >= _zoomThreshold && size * scale >= 3) {
          paint
            ..color = Colors.white
            ..shader = (shader
              ..setFloat(0, stroke.color.r)
              ..setFloat(1, stroke.color.g)
              ..setFloat(2, stroke.color.b))
            ..maskFilter = MaskFilter.blur(
              BlurStyle.normal,
              min(size * 0.2, 3),
            );
        } else {
          paint.color = Color.lerp(Colors.white, stroke.color, 0.6)!;
        }
      }

      if (stroke is CircleStroke) {
        canvas.drawCircle(
          stroke.center,
          stroke.radius,
          Paint()
            ..color = paint.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = size,
        );
      } else if (stroke is RectangleStroke) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(stroke.rect, Radius.circular(size / 4)),
          Paint()
            ..color = paint.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = size,
        );
      } else {
        canvas.drawPath(_path(stroke), paint);
      }
    }
  }

  @override
  bool shouldRepaint(InkPainter old) =>
      !identical(old.strokes, strokes) ||
      old.pageWidth != pageWidth ||
      (old.scale < _zoomThreshold) != (scale < _zoomThreshold) ||
      old.pencilShader != pencilShader;

  /// A pencil shader, or null if shaders are not available (e.g. tests).
  static FragmentShader? tryCreatePencilShader() {
    try {
      return PencilShader.create();
    } on Object {
      return null;
    }
  }
}
