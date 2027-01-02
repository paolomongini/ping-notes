import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/theming/adaptive_alert_dialog.dart';
import 'package:ping_notes/i18n/strings.g.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';

class DeleteNoteButton extends StatelessWidget {
  const new({
    super.key,
    required this.filesToDelete,
    required this.unselectNotes,
  });

  final List<String> filesToDelete;
  final void Function() unselectNotes;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      padding: EdgeInsets.zero,
      tooltip: t.home.deleteNote,
      onPressed: () async {
        await showDialog(
          context: context,
          builder: (context) => _DeleteNoteDialog(
            filesToDelete: filesToDelete,
            unselectNotes: unselectNotes,
          ),
        );
      },
      icon: const Icon(Icons.delete),
    );
  }
}

class _DeleteNoteDialog extends StatelessWidget {
  const new({required this.filesToDelete, required this.unselectNotes});

  final List<String> filesToDelete;
  final void Function() unselectNotes;

  @override
  Widget build(BuildContext context) {
    return AdaptiveAlertDialog(
      title: filesToDelete.length < 5
          ? Text(
              t.home.deleteNoteDialog.deleteName(f: filesToDelete.join(', ')),
            )
          : Text(t.home.deleteNoteDialog.deleteNotes(n: filesToDelete.length)),
      // Pin: nothing is lost at once, so nothing to tick first.
      content: const Text('You can restore it from the trash for 30 days.'),
      actions: [
        CupertinoDialogAction(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t.common.cancel),
        ),
        CupertinoDialogAction(
          onPressed: () async {
            await PinNotebookFiles.guarded(context, () async {
              await Future.wait([
                for (final path in filesToDelete)
                  if (PinLibrary.isNotebookPath(path))
                    PinNotebookFiles.delete(path)
                  else
                    PinNotebookFiles.deleteNote(path),
              ]);
            });
            if (context.mounted) Navigator.of(context).pop();
            unselectNotes();
          },
          isDestructiveAction: true,
          child: Text(t.home.deleteNoteDialog.delete),
        ),
      ],
    );
  }
}
