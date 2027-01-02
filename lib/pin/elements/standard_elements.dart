import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';

/// The element types this version of Pin understands.
/// Adding a type = a new folder under `elements/` and one line here.
final standardElements = ElementRegistry({
  StrokeElement.typeName: (
    version: StrokeElement.currentVersion,
    decode: StrokeElement.fromJson,
  ),
  ImageElement.typeName: (
    version: ImageElement.currentVersion,
    decode: ImageElement.fromJson,
  ),
  MarkdownElement.typeName: (
    version: MarkdownElement.currentVersion,
    decode: MarkdownElement.fromJson,
  ),
  TextMarkElement.typeName: (
    version: TextMarkElement.currentVersion,
    decode: TextMarkElement.fromJson,
  ),
});
