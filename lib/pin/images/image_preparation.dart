import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:image/image.dart' as img;

/// An image as it is stored in a notebook: a format that every platform
/// draws, and no more pixels than a page can show.
typedef PreparedImage = ({Uint8List bytes, String extension, ui.Size size});

/// The longest side stored, in pixels: an A4 page at about 250 dpi.
const maxImageSide = 3000;

/// Files bigger than this are written again, even if their pixels are few.
const _maxBytes = 6 << 20;

const _jpegQuality = 90;

/// Makes [bytes] ready for a notebook; null if it is not an image that can
/// be read. What is already fine is kept as it is, byte for byte.
Future<PreparedImage?> prepareImage(Uint8List bytes) async {
  if (bytes.isEmpty) return null;
  if (_isSvg(bytes)) return _prepareSvg(bytes);
  final format = _formatOf(bytes);
  final prepared = await _prepareRaster(bytes, format);
  if (prepared != null) return prepared;
  // E.g. TIFF, which Flutter does not read everywhere.
  final Uint8List? png;
  try {
    png = await compute(_toPng, bytes);
  } on Object {
    return null;
  }
  return png == null ? null : _prepareRaster(png, 'png');
}

/// The format of [bytes] from how they begin, if every platform draws it.
String? _formatOf(Uint8List bytes) {
  bool has(List<int> magic, [int at = 0]) =>
      bytes.length >= at + magic.length &&
      listEquals(bytes.sublist(at, at + magic.length), magic);
  if (has(const [0x89, 0x50, 0x4e, 0x47])) return 'png';
  if (has(const [0xff, 0xd8, 0xff])) return 'jpg';
  if (has(ascii.encode('GIF8'))) return 'gif';
  if (has(ascii.encode('RIFF')) && has(ascii.encode('WEBP'), 8)) return 'webp';
  return null;
}

bool _isSvg(Uint8List bytes) {
  final start = utf8.decode(
    bytes.sublist(0, min(bytes.length, 2048)),
    allowMalformed: true,
  );
  return start.contains('<svg');
}

Future<PreparedImage?> _prepareSvg(Uint8List bytes) async {
  try {
    final info = await vg.loadPicture(SvgBytesLoader(bytes), null);
    final size = info.size;
    info.picture.dispose();
    if (size.isEmpty || !size.isFinite) return null;
    return (bytes: bytes, extension: 'svg', size: size);
  } on Object {
    return null;
  }
}

Future<PreparedImage?> _prepareRaster(Uint8List bytes, String? format) async {
  ui.Image? image;
  try {
    var reduced = false;
    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(bytes),
      getTargetSize: (width, height) {
        if (max(width, height) <= maxImageSide) {
          return const ui.TargetImageSize();
        }
        reduced = true;
        return width >= height
            ? const ui.TargetImageSize(width: maxImageSide)
            : const ui.TargetImageSize(height: maxImageSide);
      },
    );
    try {
      image = (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
    final size = ui.Size(image.width.toDouble(), image.height.toDouble());
    if (format != null && !reduced && bytes.length <= _maxBytes) {
      return (bytes: bytes, extension: format, size: size);
    }
    // Photos become JPEG; what has transparent parts, or was a small lossless
    // image, PNG.
    final photo = reduced || bytes.length > _maxBytes || _isHeif(bytes);
    if (photo) {
      final pixels = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      final jpeg = await compute(_toJpeg, (
        pixels: pixels!.buffer.asUint8List(),
        width: image.width,
        height: image.height,
      ));
      if (jpeg != null) return (bytes: jpeg, extension: 'jpg', size: size);
    }
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return (bytes: png!.buffer.asUint8List(), extension: 'png', size: size);
  } on Object {
    return null;
  } finally {
    image?.dispose();
  }
}

/// iPhone photos: `ftyp` box with an HEIF brand.
bool _isHeif(Uint8List bytes) =>
    bytes.length > 12 &&
    ascii.decode(bytes.sublist(4, 8), allowInvalid: true) == 'ftyp';

/// Null if some pixel is transparent: JPEG cannot hold it.
Uint8List? _toJpeg(({Uint8List pixels, int width, int height}) image) {
  final (:pixels, :width, :height) = image;
  for (var i = 3; i < pixels.length; i += 4) {
    if (pixels[i] != 255) return null;
  }
  return img.encodeJpg(
    img.Image.fromBytes(
      width: width,
      height: height,
      bytes: pixels.buffer,
      bytesOffset: pixels.offsetInBytes,
      numChannels: 4,
    ),
    quality: _jpegQuality,
  );
}

Uint8List? _toPng(Uint8List bytes) {
  final image = img.decodeImage(bytes);
  return image == null ? null : img.encodePng(image);
}
