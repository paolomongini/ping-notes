import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_files.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/merge/two_notebooks.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// Makes one notebook from the two selected. Nothing unless they are two, both
/// of Ping.
class MergeNotebooksButton extends StatelessWidget {
  const new({
    super.key,
    required this.selectedFiles,
    required this.unselectNotes,
  });

  final List<String> selectedFiles;
  final VoidCallback unselectNotes;

  @override
  Widget build(BuildContext context) {
    if (selectedFiles.length != 2 ||
        !selectedFiles.every(PinLibrary.isNotebookPath)) {
      return const SizedBox.shrink();
    }
    return IconButton(
      tooltip: 'Merge',
      icon: const Icon(Icons.merge),
      onPressed: () => _merge(context, [...selectedFiles]),
    );
  }

  Future<void> _merge(BuildContext context, List<String> paths) async {
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.of(context);
    await PinNotebookFiles.guarded(context, () async {
      final notebooks = [
        for (final path in paths)
          NotebookDirectory(PinNotebookFiles.directoryOf(path)),
      ];
      final canBeVersions = areVersions(
        await notebooks.first.readManifest(),
        await notebooks.last.readManifest(),
      );
      if (!context.mounted) return;
      final made = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (context) =>
            _MergeDialog(paths: paths, canBeVersions: canBeVersions),
      );
      if (made == null) return;
      unselectNotes();
      messenger.showSnackBar(
        SnackBar(
          // It is over the buttons of the selection.
          persist: false,
          content: Text('Made "${PinLibrary.displayName(made)}".'),
          action: SnackBarAction(
            label: 'Open',
            onPressed: () => router.push(PinRoutes.notebookPath(made)),
          ),
        ),
      );
    });
  }
}

enum _Way { join, versions }

/// Asks how, and does it. Gives back the path of the new notebook.
class _MergeDialog extends StatefulWidget {
  const new({required this.paths, required this.canBeVersions});

  final List<String> paths;
  final bool canBeVersions;

  @override
  State<_MergeDialog> createState() => _MergeDialogState();
}

class _MergeDialogState extends State<_MergeDialog> {
  late List<String> _paths = widget.paths;
  late _Way _way = widget.canBeVersions ? .versions : .join;
  late final _name = TextEditingController(text: _usualName);
  var _isWorking = false;
  String? _error;

  String get _usualName {
    final [first, second] = [..._paths.map(PinLibrary.displayName)];
    return _way == .join ? '$first + $second' : '$first (merged)';
  }

  /// A name the user wrote stays.
  void _change(VoidCallback change) => setState(() {
    final isUsual = _name.text == _usualName;
    change();
    if (isUsual) _name.text = _usualName;
  });

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _merge() async {
    final title = _name.text.trim();
    setState(() {
      _isWorking = true;
      _error = null;
    });
    try {
      final made = await mergeInLibrary(
        _paths,
        title: title,
        areVersions: _way == .versions,
      );
      if (mounted) Navigator.of(context).pop(made);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _isWorking = false;
        _error = e is PagesInDoubtException ? '$e' : 'Not merged: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final [first, second] = [..._paths.map(PinLibrary.displayName)];
    return PopScope(
      canPop: !_isWorking,
      child: AlertDialog(
        title: const Text('Merge'),
        scrollable: true,
        content: SizedBox(
          width: 440,
          child: AbsorbPointer(
            absorbing: _isWorking,
            child: RadioGroup<_Way>(
              groupValue: _way,
              onChanged: (way) => _change(() => _way = way!),
              child: Column(
                mainAxisSize: .min,
                crossAxisAlignment: .start,
                children: [
                  const RadioListTile(
                    value: _Way.join,
                    contentPadding: .zero,
                    title: Text('Join two different notebooks'),
                    subtitle: Text(
                      'The pages of one, then those of the other. '
                      'Text size and paper are those of the first.',
                    ),
                  ),
                  if (_way == .join)
                    Padding(
                      padding: const .only(left: 40),
                      child: Row(
                        children: [
                          Expanded(child: Text('1. $first\n2. $second')),
                          IconButton(
                            tooltip: 'Swap',
                            icon: const Icon(Icons.swap_vert),
                            onPressed: () =>
                                _change(() => _paths = [..._paths.reversed]),
                          ),
                        ],
                      ),
                    ),
                  RadioListTile(
                    value: _Way.versions,
                    enabled: widget.canBeVersions,
                    contentPadding: .zero,
                    title: const Text(
                      'Merge two versions of the same notebook',
                    ),
                    subtitle: Text(
                      widget.canBeVersions
                          ? 'Everything in either is kept, also what you '
                                'deleted in only one. Where the same thing '
                                'differs, you choose.'
                          : 'These two have no page in common.',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _name,
                    decoration: const InputDecoration(
                      labelText: 'Name of the new notebook',
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text('The two notebooks stay as they are.'),
                  if (_error case final error?)
                    Padding(
                      padding: const .only(top: 12),
                      child: Text(
                        error,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isWorking ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          ListenableBuilder(
            listenable: _name,
            builder: (context, _) => FilledButton(
              onPressed: _isWorking || _name.text.trim().isEmpty
                  ? null
                  : _merge,
              child: Text(_isWorking ? 'Merging…' : 'Merge'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Makes from the notebooks at these two library [paths] a new one, beside the
/// first. Returns its path.
Future<String> mergeInLibrary(
  List<String> paths, {
  required String title,
  required bool areVersions,
}) async {
  final [first, second] = [
    for (final path in paths)
      NotebookDirectory(PinNotebookFiles.directoryOf(path)),
  ];
  // Also what was written a moment ago.
  for (final notebook in [first, second]) {
    await (await pinNotebookStore.sessionIfOpen(notebook.root))?.saver.flush();
  }
  final parent = PinNotebookFiles.directoryOf(p.posix.dirname(paths.first));
  final made = await pinFiles.exclusive(
    () => areVersions
        ? mergeVersions(
            ours: first,
            theirs: second,
            parent: parent,
            title: title,
          )
        : joinNotebooks(
            first: first,
            second: second,
            parent: parent,
            title: title,
          ),
  );
  await PinLibrary.updateThumbnail(made);
  final path = PinLibrary.relativePath(made.root);
  PinNotebookFiles.placed(null, path);
  return path;
}
