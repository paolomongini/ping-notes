import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/theming/adaptive_alert_dialog.dart';
import 'package:ping_notes/components/theming/adaptive_text_field.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/i18n/strings.g.dart';
import 'package:ping_notes/pages/editor/editor.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

class RenameNoteButton extends StatelessWidget {
  const new({
    super.key,
    required this.existingPath,
    required this.unselectNotes,
  });

  final String existingPath;
  final void Function() unselectNotes;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      padding: .zero,
      tooltip: t.home.renameNote.renameNote,
      onPressed: () {
        showDialog(
          context: context,
          builder: (BuildContext context) {
            return _RenameNoteDialog(
              existingPath: existingPath,
              unselectNotes: unselectNotes,
            );
          },
        );
      },
      icon: const Icon(Icons.edit_square),
    );
  }
}

class _RenameNoteDialog extends StatefulWidget {
  const new({required this.existingPath, required this.unselectNotes});

  final String existingPath;
  final void Function() unselectNotes;

  @override
  State<_RenameNoteDialog> createState() => _RenameNoteDialogState();
}

class _RenameNoteDialogState extends State<_RenameNoteDialog> {
  final _formKey = GlobalKey<FormState>();
  final _controller = TextEditingController();

  /// The parent folder of the note being renamed,
  /// including the trailing slash.
  late final parentFolder = widget.existingPath.substring(
    0,
    widget.existingPath.lastIndexOf('/') + 1,
  );
  late final oldName = PinLibrary.isNotebookPath(widget.existingPath)
      ? PinLibrary.displayName(widget.existingPath) // Pin
      : widget.existingPath.substring(widget.existingPath.lastIndexOf('/') + 1);

  String? validateNoteName(String? noteName) {
    if (noteName == null) return t.home.renameNote.noteNameEmpty;
    final error = FileManager.validateFilename(noteName);
    if (error != null) return error;
    if (noteName != oldName && doesFileExist(noteName)) {
      return t.home.renameNote.noteNameExists;
    }
    return null;
  }

  bool doesFileExist(String noteName) {
    // Pin: a notebook is a folder; another notebook may already use the
    // folder name this name turns into (it may also be this notebook).
    if (PinLibrary.isNotebookPath(widget.existingPath)) {
      final name = PinNotebookFiles.folderNameFor(noteName);
      return const [NotebookDirectory.extension, NotebookDirectory.oldExtension]
          .map((extension) => '$parentFolder$name$extension')
          .any(
            (folder) =>
                folder != widget.existingPath &&
                PinNotebookFiles.directoryOf(folder).existsSync(),
          );
    }
    final file = File(parentFolder + noteName);
    return file.existsSync();
  }

  Future renameNote(String newName) async {
    if (PinLibrary.isNotebookPath(widget.existingPath)) {
      await PinNotebookFiles.guarded(
        context,
        () => PinNotebookFiles.rename(widget.existingPath, newName),
      ); // Pin
      return;
    }
    await FileManager.moveFile(
      widget.existingPath + Editor.extension,
      newName + Editor.extension,
    );
  }

  @override
  void initState() {
    super.initState();
    _controller.text = oldName;
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveAlertDialog(
      title: Text(t.home.renameNote.renameNote),
      content: Form(
        key: _formKey,
        autovalidateMode: AutovalidateMode.onUserInteraction,
        child: AdaptiveTextField(
          controller: _controller,
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.done,
          focusOrder: const NumericFocusOrder(1),
          placeholder: t.home.renameNote.noteName,
          prefixIcon: const Icon(Icons.edit_square),
          validator: validateNoteName,
        ),
      ),
      actions: [
        CupertinoDialogAction(
          onPressed: () {
            Navigator.of(context).pop();
          },
          child: Text(t.common.cancel),
        ),
        CupertinoDialogAction(
          onPressed: () async {
            if (!_formKey.currentState!.validate()) return;
            if (_controller.text != oldName) {
              await renameNote(_controller.text);
            }
            if (!context.mounted) return;
            Navigator.of(context).pop();
            widget.unselectNotes();
          },
          child: Text(t.home.renameNote.rename),
        ),
      ],
    );
  }
}
