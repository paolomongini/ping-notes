import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/storage/library_trash.dart';

/// What was deleted in the last 30 days, to take back or to delete for good.
class TrashScreen extends StatefulWidget {
  const new({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (context) => const TrashScreen()));

  @override
  State<TrashScreen> createState() => _TrashScreenState();
}

class _TrashScreenState extends State<TrashScreen> {
  List<Trashed>? _all;
  StreamSubscription<FileOperation>? _writes;

  @override
  void initState() {
    super.initState();
    // Something deleted on another device may come meanwhile.
    _writes = FileManager.fileWriteStream.stream.listen((event) {
      if (event.type == FileOperationType.delete) unawaited(_look());
    });
    unawaited(PinNotebookFiles.trash.expire().whenComplete(_look));
  }

  @override
  void dispose() {
    unawaited(_writes?.cancel());
    super.dispose();
  }

  Future<void> _look() async {
    final all = await PinNotebookFiles.trash.list();
    if (mounted) setState(() => _all = all);
  }

  Future<void> _restore(Trashed trashed) async {
    final messenger = ScaffoldMessenger.of(context);
    await PinNotebookFiles.guarded(context, () async {
      final path = await PinNotebookFiles.restore(trashed);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Back in the library: $path')));
    });
    await _look();
  }

  Future<void> _delete(List<Trashed> which) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          which.length == 1
              ? 'Delete “${p.withoutExtension(which.single.name)}” for good?'
              : 'Delete all ${which.length} for good?',
        ),
        content: const Text('This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: ColorScheme.of(context).error,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await PinNotebookFiles.guarded(context, () async {
      for (final each in which) {
        await PinNotebookFiles.trash.delete(each);
      }
    });
    await _look();
  }

  @override
  Widget build(BuildContext context) {
    final all = _all;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Trash'),
        actions: [
          if (all != null && all.isNotEmpty)
            TextButton(
              onPressed: () => unawaited(_delete(all)),
              child: const Text('Empty'),
            ),
        ],
      ),
      body: SafeArea(
        child: switch (all) {
          null => const SizedBox.shrink(),
          [] => const Center(child: Text('The trash is empty.')),
          _ => ListView.builder(
            itemCount: all.length + 1,
            itemBuilder: (context, index) => index == 0
                ? const Padding(
                    padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Text(
                      'What you delete stays here for 30 days, then it is '
                      'deleted for good.',
                    ),
                  )
                : _line(all[index - 1]),
          ),
        },
      ),
    );
  }

  Widget _line(Trashed trashed) {
    final left =
        LibraryTrash.keptFor - DateTime.now().difference(trashed.deleted);
    final days = (left.inHours / 24).ceil().clamp(1, 30);
    return ListTile(
      key: ValueKey(trashed.directory.path),
      leading: SizedBox(
        width: 40,
        height: 56,
        child: Image.file(
          LibraryTrash.thumbnailOf(trashed),
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          errorBuilder: (context, _, _) =>
              const Icon(Icons.description_outlined),
        ),
      ),
      title: Text(p.withoutExtension(trashed.name)),
      subtitle: Text(
        '/${trashed.folder}\n${days == 1 ? '1 day' : '$days days'} left',
      ),
      isThreeLine: true,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton.icon(
            icon: const Icon(Icons.restore),
            label: const Text('Restore'),
            onPressed: () => unawaited(_restore(trashed)),
          ),
          IconButton(
            tooltip: 'Delete for good',
            icon: const Icon(Icons.delete_forever),
            onPressed: () => unawaited(_delete([trashed])),
          ),
        ],
      ),
    );
  }
}
