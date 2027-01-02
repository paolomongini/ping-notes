import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';
import 'package:share_plus/share_plus.dart';

/// Gives away the notebooks at these library paths, each as a `.ping` file with
/// what it says now: with the share sheet on a tablet, as a copy saved
/// somewhere on a computer.
abstract final class ShareNotebook {
  static Future<void> share(BuildContext context, List<String> paths) =>
      PinNotebookFiles.guarded(context, () async {
        // An iPad shows the sheet beside the button.
        final box = context.findRenderObject() as RenderBox?;
        final origin = box == null
            ? null
            : box.localToGlobal(Offset.zero) & box.size;
        final temp = await (await getTemporaryDirectory()).createTemp('share');
        try {
          final files = [for (final path in paths) await pack(path, temp)];
          if (Platform.isAndroid || Platform.isIOS) {
            await SharePlus.instance.share(
              ShareParams(
                files: [for (final file in files) XFile(file.path)],
                sharePositionOrigin: origin,
              ),
            );
            return;
          }
          for (final file in files) {
            await FilePicker.saveFile(
              fileName: p.basename(file.path),
              initialDirectory: (await getDownloadsDirectory())?.path,
              bytes: await file.readAsBytes(),
            );
          }
        } finally {
          await temp.delete(recursive: true);
        }
      });

  /// Makes in [folder] the file of the notebook at [path].
  static Future<File> pack(String path, Directory folder) async {
    final root = PinNotebookFiles.directoryOf(path);
    // Also what was written a moment ago.
    await (await pinNotebookStore.sessionIfOpen(root))?.saver.flush();
    final name = p.posix.basenameWithoutExtension(path);
    var file = File(p.join(folder.path, '$name${NotebookDirectory.extension}'));
    for (var n = 2; file.existsSync(); n++) {
      file = File(
        p.join(folder.path, '$name ($n)${NotebookDirectory.extension}'),
      );
    }
    final written = await PingFile.write(NotebookDirectory(root), file);
    if (written.problems.isNotEmpty) {
      throw const FileSystemException('Some of its pages are damaged');
    }
    return file;
  }
}
