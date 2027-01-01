import 'dart:async';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:super_clipboard/super_clipboard.dart';

/// The system clipboard as the pages use it: an image copied in another app,
/// or a mark saying that the last thing copied are objects of a notebook
/// (which stay in the app's memory).
class ImageClipboard {
  /// Replaced in tests.
  static var instance = ImageClipboard();

  static final _log = Logger('ImageClipboard');

  static const _objects = CustomValueFormat<Uint8List>(
    applicationId: 'com.pingnotes.objects',
  );

  /// The first one offered is taken: apps give the same image in many formats.
  static const _images = <SimpleFileFormat>[
    Formats.svg,
    Formats.png,
    Formats.jpeg,
    Formats.heic,
    Formats.heif,
    Formats.webp,
    Formats.gif,
    Formats.tiff,
    Formats.bmp,
  ];

  /// More than this is not waited for.
  static const _patience = Duration(seconds: 20);

  Future<void>? _marking;

  /// Objects were copied: what was in the clipboard before is older.
  void markObjects() => _marking = _mark();

  Future<void> _mark() async {
    try {
      await SystemClipboard.instance?.write([
        DataWriterItem()..add(_objects(Uint8List.fromList(const [1]))),
      ]);
    } on Object catch (e) {
      _log.warning('The copy could not be marked', e);
    }
  }

  /// The image in the clipboard; null if there is none, it cannot be read, or
  /// the last thing copied are objects.
  Future<Uint8List?> readImage() async {
    await _marking;
    try {
      final reader = await SystemClipboard.instance?.read();
      if (reader == null || reader.canProvide(_objects)) return null;
      for (final format in _images) {
        if (!reader.canProvide(format)) continue;
        final bytes = await _read(reader, format);
        if (bytes != null && bytes.isNotEmpty) return bytes;
      }
    } on Object catch (e) {
      _log.warning('The clipboard cannot be read', e);
    }
    return null;
  }

  Future<Uint8List?> _read(ClipboardReader reader, FileFormat format) {
    final done = Completer<Uint8List?>();
    void finish(Uint8List? bytes) {
      if (!done.isCompleted) done.complete(bytes);
    }

    final progress = reader.getFile(format, (file) async {
      try {
        finish(await file.readAll());
      } on Object catch (e) {
        _log.warning('Cannot read the image copied', e);
        finish(null);
      }
    }, onError: (_) => finish(null));
    if (progress == null) return Future.value();
    return done.future.timeout(_patience, onTimeout: () => null);
  }
}
