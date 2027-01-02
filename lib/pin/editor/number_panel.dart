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

/// Another way to give the same number.
typedef OtherUnit = ({String unit, double size, List<double> usual});

/// A small panel beside [anchor] (on the whole screen) to type a number or
/// pick one of the [usual] ones. Null if it was left as it was.
///
/// With [other] the number can also be given in another unit, as large as
/// `size` of the first; the answer is always in the first.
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
  OtherUnit? other,
  bool startsWithOther = false,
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
    other: other,
    startsWithOther: startsWithOther,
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
    required this.other,
    required this.startsWithOther,
  });

  final Rect anchor;
  final String label;
  final double value;
  final String unit;
  final List<double> usual;
  final bool typesAtOnce;
  final OtherUnit? other;
  final bool startsWithOther;

  @override
  State<_NumberPanel> createState() => _NumberPanelState();
}

class _NumberPanelState extends State<_NumberPanel> {
  /// The other unit, while it is used.
  late OtherUnit? _other = widget.startsWithOther ? widget.other : null;
  double get _size => _other?.size ?? 1;

  /// As it was, in the unit used now.
  late String _before = shortNumber(widget.value / _size);
  late final _text = TextEditingController(text: _before)
    ..selection = TextSelection(baseOffset: 0, extentOffset: _before.length);

  double? get _typed {
    final text = _text.text.trim();
    if (text == _before) return null;
    final number = double.tryParse(text.replaceAll(',', '.'));
    return number == null ? null : number * _size;
  }

  void _use(OtherUnit? other) {
    final typed = _typed;
    setState(() {
      _other = other;
      _before = shortNumber(widget.value / _size);
    });
    final text = typed == null ? _before : shortNumber(typed / _size);
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection(baseOffset: 0, extentOffset: text.length),
    );
  }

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
  void _done() => Navigator.pop(context, _typed);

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
                          suffixText: _other?.unit ?? widget.unit,
                          isDense: true,
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip: 'Done',
                            icon: const Icon(Icons.check),
                            onPressed: _done,
                          ),
                        ),
                      ),
                      if (widget.other case final other?) ...[
                        const SizedBox(height: 8),
                        SegmentedButton<bool>(
                          showSelectedIcon: false,
                          style: SegmentedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          segments: [
                            ButtonSegment(
                              value: false,
                              label: Text(widget.unit),
                            ),
                            ButtonSegment(value: true, label: Text(other.unit)),
                          ],
                          selected: {_other != null},
                          onSelectionChanged: (picked) =>
                              _use(picked.single ? other : null),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Wrap(
                        children: [
                          for (final number in _other?.usual ?? widget.usual)
                            SizedBox(
                              width: 56,
                              child: TextButton(
                                style: TextButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  // Some accent colors are not readable here.
                                  foregroundColor: colors.onSurface,
                                  backgroundColor:
                                      shortNumber(number) == _before
                                      ? colors.primaryContainer
                                      : null,
                                ),
                                onPressed: () =>
                                    Navigator.pop(context, number * _size),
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
