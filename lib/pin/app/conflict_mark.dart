import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/merge/conflict_bar.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// On the card of a notebook: says that some of its pages are in doubt.
class ConflictMark extends StatefulWidget {
  const new({super.key, required this.path});

  /// Library path of the notebook.
  final String path;

  @override
  State<ConflictMark> createState() => _ConflictMarkState();
}

class _ConflictMarkState extends State<ConflictMark> {
  var _inDoubt = false;
  StreamSubscription<FileOperation>? _writes;

  @override
  void initState() {
    super.initState();
    _writes = FileManager.fileWriteStream.stream.listen((event) {
      if (event.filePath.startsWith(widget.path)) unawaited(_look());
    });
    unawaited(_look());
  }

  @override
  void didUpdateWidget(ConflictMark old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) unawaited(_look());
  }

  @override
  void dispose() {
    _writes?.cancel();
    super.dispose();
  }

  Future<void> _look() async {
    final path = widget.path;
    var inDoubt = false;
    try {
      final manifest = await File(
        p.join(
          PinNotebookFiles.directoryOf(path).path,
          NotebookDirectory.manifestName,
        ),
      ).readAsString();
      // Quotes inside a text are written \": this can only be the flag. The
      // library may have many notebooks: no need to read all of it.
      inDoubt = manifest.contains('"conflict": true');
    } on FileSystemException {
      // Gone, or not readable: opening it will say so.
    }
    if (mounted && path == widget.path && inDoubt != _inDoubt) {
      setState(() => _inDoubt = inDoubt);
    }
  }

  @override
  Widget build(BuildContext context) => !_inDoubt
      ? const SizedBox.shrink()
      : const Padding(
          padding: EdgeInsets.only(top: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error, size: 16, color: doubtColor),
              SizedBox(width: 4),
              Flexible(child: Text('Pages in doubt')),
            ],
          ),
        );
}
