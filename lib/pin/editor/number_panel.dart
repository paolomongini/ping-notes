import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// [value] as people write it: no zeros at the end.
String shortNumber(double value, {int decimals = 2}) {
  final text = value.toStringAsFixed(decimals);
  return text.contains('.') ? text.replaceFirst(RegExp(r'\.?0+$'), '') : text;
}

/// A small panel beside [anchor] (on the whole screen) to type a number or
/// pick one of the [usual] ones. Null if it was left as it was.
///
/// Not a field in the toolbar: on tablets the keyboard would cover it.
Future<double?> showNumberPanel(
  BuildContext context, {
  required Rect anchor,
  required String label,
  required double value,
  required String unit,
  required List<double> usual,
  bool typesAtOnce = true,
}) => showDialog<double>(
  context: context,
  barrierColor: Colors.transparent,
  useSafeArea: false,
  builder: (context) => _NumberPanel(
    anchor: anchor,
    label: label,
    value: value,
    unit: unit,
    usual: usual,
    typesAtOnce: typesAtOnce,
  ),
);

class _NumberPanel extends StatefulWidget {
  const new({
    required this.anchor,
    required this.label,
    required this.value,
    required this.unit,
    required this.usual,
    required this.typesAtOnce,
  });

  final Rect anchor;
  final String label;
  final double value;
  final String unit;
  final List<double> usual;
  final bool typesAtOnce;

  @override
  State<_NumberPanel> createState() => _NumberPanelState();
}

class _NumberPanelState extends State<_NumberPanel> {
  late final _before = shortNumber(widget.value);
  late final _text = TextEditingController(text: _before)
    ..selection = TextSelection(baseOffset: 0, extentOffset: _before.length);

  /// The second click of a double one must not close what the first opened.
  var _canClose = false;
  late final Timer _opening;

  @override
  void initState() {
    super.initState();
    _opening = Timer(kDoubleTapTimeout, () => _canClose = true);
  }

  @override
  void dispose() {
    _opening.cancel();
    _text.dispose();
    super.dispose();
  }

  /// Takes what was typed, if it is a number.
  void _done() {
    final typed = _text.text.trim();
    Navigator.pop(
      context,
      typed == _before ? null : double.tryParse(typed.replaceAll(',', '.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_canClose) _done();
            },
          ),
        ),
        Positioned.fill(
          child: CustomSingleChildLayout(
            delegate: _Beside(
              widget.anchor,
              MediaQuery.viewInsetsOf(context) + MediaQuery.paddingOf(context),
            ),
            child: Material(
              elevation: 6,
              color: colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                width: 248,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: _text,
                        autofocus: widget.typesAtOnce,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp('[0-9.,]')),
                          LengthLimitingTextInputFormatter(7),
                        ],
                        onTap: () => _text.selection = TextSelection(
                          baseOffset: 0,
                          extentOffset: _text.text.length,
                        ),
                        onSubmitted: (_) => _done(),
                        decoration: InputDecoration(
                          labelText: widget.label,
                          suffixText: widget.unit,
                          isDense: true,
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip: 'Done',
                            icon: const Icon(Icons.check),
                            onPressed: _done,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        children: [
                          for (final number in widget.usual)
                            SizedBox(
                              width: 56,
                              child: TextButton(
                                style: TextButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  backgroundColor:
                                      shortNumber(number) == _before
                                      ? colors.primaryContainer
                                      : null,
                                ),
                                onPressed: () => Navigator.pop(context, number),
                                child: Text(shortNumber(number)),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Under [anchor], or above it if there is no room; never under the keyboard.
class _Beside extends SingleChildLayoutDelegate {
  new(this.anchor, this.covered);

  final Rect anchor;
  final EdgeInsets covered;

  static const _gap = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(covered + const EdgeInsets.all(_gap));

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final free = (covered + const EdgeInsets.all(_gap)).deflateRect(
      Offset.zero & size,
    );
    final below = anchor.bottom + _gap;
    final top = below + childSize.height <= free.bottom
        ? below
        : anchor.top - _gap - childSize.height;
    return Offset(
      (anchor.center.dx - childSize.width / 2).clamp(
        free.left,
        max(free.left, free.right - childSize.width),
      ),
      top.clamp(free.top, max(free.top, free.bottom - childSize.height)),
    );
  }

  @override
  bool shouldRelayout(_Beside old) =>
      old.anchor != anchor || old.covered != covered;
}
