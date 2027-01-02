import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';

import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/images/image_preparation.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/pin_id.dart';

/// Stores [files] with [putAsset] and returns them as elements around
/// [center] of a page of [page] size. Those that cannot be read are left out.
Future<List<ImageElement>> imageElements(
  List<Uint8List> files, {
  required Size page,
  required Offset center,
  required Future<String> Function(Uint8List bytes, String extension) putAsset,
}) async {
  final elements = <ImageElement>[];
  for (final file in files) {
    final image = await prepareImage(file);
    if (image == null) continue;
    final asset = await putAsset(image.bytes, image.extension);
    // One over the other, each a little lower.
    final step = 14.0 * elements.length;
    final rect = placeImage(image.size, page, center + Offset(step, step));
    elements.add(
      ImageElement(
        id: PinId.element(),
        asset: asset,
        rect: PinRect(rect.left, rect.top, rect.width, rect.height),
      ),
    );
  }
  return elements;
}

/// Where an image of [pixels] goes on a page: in its own proportions, at most
/// four fifths of the page, all of it inside.
Rect placeImage(Size pixels, Size page, Offset center) {
  final scale = min(
    0.5, // two pixels a point, like a screen
    min(page.width / pixels.width, page.height / pixels.height) * 0.8,
  );
  final size = pixels * scale;
  return Offset(
        (center.dx - size.width / 2).clamp(0, page.width - size.width),
        (center.dy - size.height / 2).clamp(0, page.height - size.height),
      ) &
      size;
}
