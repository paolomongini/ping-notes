import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';

/// An element drawn as ink: pages paint its [inkStrokes] together with the
/// other ink (highlighter layers, pencil look), and the eraser removes it
/// when it touches one of them.
abstract interface class InkElement implements PinElement {
  /// The strokes that draw this element, in page points.
  List<StrokeElement> get inkStrokes;
}
