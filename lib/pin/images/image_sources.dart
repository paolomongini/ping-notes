import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

/// Where an image to insert can come from.
enum PinImageSource {
  photos('Photos', Icons.photo_library_outlined),
  camera('Camera', Icons.photo_camera_outlined),
  files('Files', Icons.folder_outlined);

  new(this.label, this.icon);

  final String label;
  final IconData icon;

  /// A computer has only files.
  static List<PinImageSource> get available =>
      Platform.isIOS || Platform.isAndroid ? values : const [files];

  static const _extensions = [
    'png',
    'jpg',
    'jpeg',
    'webp',
    'gif',
    'svg',
    'heic',
    'heif',
    'tif',
    'tiff',
    'bmp',
  ];

  /// Lets the user pick; empty if they change their mind.
  Future<List<Uint8List>> pick() async {
    switch (this) {
      case photos:
        final picked = await ImagePickerPlatform.instance
            .getMultiImageWithOptions();
        return [for (final file in picked) await file.readAsBytes()];
      case camera:
        final taken = await ImagePickerPlatform.instance.getImageFromSource(
          source: ImageSource.camera,
        );
        return [?await taken?.readAsBytes()];
      case files:
        final picked = await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: _extensions,
        );
        return [for (final file in picked) await file.readAsBytes()];
    }
  }
}
