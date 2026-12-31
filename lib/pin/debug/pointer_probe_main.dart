// Pointer probe: shows what Flutter reports for each input device (kind,
// pressure, tilt, buttons) and draws a trail whose width follows pressure.
// Used to check pen/tablet support on a platform before relying on it.
//
// Run with: ./dev.sh probe

import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

void main() => runApp(const MaterialApp(home: PointerProbe()));

class PointerProbe extends StatefulWidget {
  const new({super.key});

  @override
  State<PointerProbe> createState() => _PointerProbeState();
}

class _PointerProbeState extends State<PointerProbe> {
  final _points = <({Offset position, double width})>[];
  PointerEvent? _last;
  final _kindsSeen = <PointerDeviceKind>{};
  double _minPressure = double.infinity;
  double _maxPressure = double.negativeInfinity;

  double _strokeMin = double.infinity;
  double _strokeMax = double.negativeInfinity;

  void _log(PointerEvent event) {
    if (event is PointerDownEvent) {
      _strokeMin = double.infinity;
      _strokeMax = double.negativeInfinity;
      debugPrint(
        'PROBE down kind=${event.kind.name} device=${event.device} '
        'buttons=${event.buttons} pressure=${event.pressure} '
        'range=[${event.pressureMin}, ${event.pressureMax}] '
        'tilt=${event.tilt.toStringAsFixed(2)}',
      );
    }
    if (event.down) {
      _strokeMin = min(_strokeMin, event.pressure);
      _strokeMax = max(_strokeMax, event.pressure);
    }
    if (event is PointerUpEvent) {
      debugPrint(
        'PROBE up   kind=${event.kind.name} stroke pressure '
        '${_strokeMin.toStringAsFixed(3)}..${_strokeMax.toStringAsFixed(3)}',
      );
    }
    if (event is PointerHoverEvent && event.buttons != 0) {
      debugPrint(
        'PROBE hover kind=${event.kind.name} buttons=${event.buttons}',
      );
    }
  }

  void _onEvent(PointerEvent event) {
    _log(event);
    setState(() {
      _last = event;
      _kindsSeen.add(event.kind);
      if (event.down) {
        _minPressure = min(_minPressure, event.pressure);
        _maxPressure = max(_maxPressure, event.pressure);
        final range = event.pressureMax - event.pressureMin;
        final normalized = range > 0
            ? (event.pressure - event.pressureMin) / range
            : 0.5;
        _points.add((
          position: event.localPosition,
          width: 1 + 14 * normalized,
        ));
      }
      if (event is PointerUpEvent) {
        _points.add((position: Offset.infinite, width: 0));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final e = _last;
    final pressureVaries = _maxPressure > _minPressure;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ping · prova penna/tavoletta'),
        actions: [
          TextButton(
            onPressed: () => setState(() {
              _points.clear();
              _kindsSeen.clear();
              _minPressure = double.infinity;
              _maxPressure = double.negativeInfinity;
            }),
            child: const Text('Pulisci'),
          ),
        ],
      ),
      body: Listener(
        onPointerDown: _onEvent,
        onPointerMove: _onEvent,
        onPointerUp: _onEvent,
        onPointerHover: _onEvent,
        child: Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(painter: _TrailPainter(_points)),
            ),
            Positioned(
              left: 16,
              top: 16,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.75),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: DefaultTextStyle(
                    style: const TextStyle(
                      color: Colors.white,
                      fontFamily: 'monospace',
                      fontSize: 14,
                    ),
                    child: Text(
                      e == null
                          ? 'Disegna o passa sopra con la penna.'
                          : 'tipo:        ${e.kind.name}\n'
                                'dispositivo: ${e.device}\n'
                                'pressione:   ${e.pressure.toStringAsFixed(3)} '
                                '(min ${e.pressureMin}, max ${e.pressureMax})\n'
                                'inclinazione:${e.tilt.toStringAsFixed(2)}  '
                                'orientamento: ${e.orientation.toStringAsFixed(2)}\n'
                                'tasti:       ${e.buttons}  '
                                '(stilo primario=${e.buttons & kPrimaryStylusButton != 0})\n'
                                'evento:      ${e.runtimeType}\n'
                                '\n'
                                'tipi visti:  ${_kindsSeen.map((k) => k.name).join(', ')}\n'
                                'pressione varia: '
                                '${_minPressure.isFinite ? (pressureVaries ? 'SÌ' : 'NO') : '-'}',
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TrailPainter extends CustomPainter {
  new(this.points);

  final List<({Offset position, double width})> points;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.indigo
      ..strokeCap = StrokeCap.round;
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1];
      final b = points[i];
      if (!a.position.isFinite || !b.position.isFinite) continue;
      paint.strokeWidth = b.width;
      canvas.drawLine(a.position, b.position, paint);
    }
  }

  @override
  bool shouldRepaint(_TrailPainter oldDelegate) => true;
}
