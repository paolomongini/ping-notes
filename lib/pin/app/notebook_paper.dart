import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/paper/paper_dialog.dart';

/// Chooses the text size and the paper of the notebook at [path] (relative
/// to the documents folder) without opening it on screen.
Future<void> editNotebookPaper(BuildContext context, String path) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String message) =>
      messenger.showSnackBar(SnackBar(content: Text(message)));
  try {
    final handle = await pinNotebookStore.open(
      Directory(
        p.join(FileManager.documentsDirectory, path.replaceFirst('/', '')),
      ),
    );
    try {
      if (handle.notebook.readOnly) {
        say('This notebook can only be read.');
      } else if (context.mounted) {
        await chooseNotebookPaper(context, handle.notebook, onMessage: say);
      }
    } finally {
      await handle.close();
    }
    await PinLibrary.updateThumbnail(handle.session.directory);
  } on Object catch (e) {
    say('Cannot change the paper: $e');
  }
}

/// The menu of a notebook in Home, at [global].
Future<void> showNotebookCardMenu(
  BuildContext context, {
  required Offset global,
  required String path,
  required VoidCallback onSelect,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final action = await showMenu<VoidCallback>(
    context: context,
    position: RelativeRect.fromRect(
      overlay.globalToLocal(global) & Size.zero,
      Offset.zero & overlay.size,
    ),
    items: [
      PopupMenuItem(value: onSelect, child: const Text('Select')),
      PopupMenuItem(
        value: () => editNotebookPaper(context, path),
        child: const Text('Text and paper…'),
      ),
    ],
  );
  if (context.mounted) action?.call();
}

/// The same for the selection bar, where there is no right click. Nothing
/// unless one Ping notebook is selected.
class NotebookPaperButton extends StatelessWidget {
  const new({super.key, required this.selectedFiles});

  final List<String> selectedFiles;

  @override
  Widget build(BuildContext context) {
    final path = selectedFiles.singleOrNull;
    if (path == null || !PinLibrary.isNotebookPath(path)) {
      return const SizedBox.shrink();
    }
    return IconButton(
      tooltip: 'Text and paper',
      icon: const Icon(Icons.grid_4x4),
      onPressed: () => editNotebookPaper(context, path),
    );
  }
}
