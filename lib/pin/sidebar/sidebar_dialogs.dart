import 'package:material_ui/material_ui.dart';

/// Asks for a name. Null if cancelled or left empty.
Future<String?> askName(
  BuildContext context, {
  required String title,
  String initial = '',
  String action = 'OK',
}) async {
  final name = await showDialog<String>(
    context: context,
    builder: (context) =>
        _NameDialog(title: title, initial: initial, action: action),
  );
  final trimmed = name?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}

class _NameDialog extends StatefulWidget {
  const new({required this.title, required this.initial, required this.action});

  final String title;
  final String initial;
  final String action;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.initial)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initial.length,
    );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_controller.text);

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _controller,
      autofocus: true,
      decoration: const InputDecoration(labelText: 'Nome'),
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Annulla'),
      ),
      FilledButton(onPressed: _submit, child: Text(widget.action)),
    ],
  );
}

enum ChapterDeletion { keepPages, withPages }

/// Asks what to do with the pages of a chapter being deleted.
Future<ChapterDeletion?> askChapterDeletion(
  BuildContext context, {
  required String title,
  required int pages,
  required bool canKeep,
  required bool canDeletePages,
}) => showDialog<ChapterDeletion>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text('Eliminare "$title"?'),
    content: Text(
      canDeletePages
          ? 'Contiene ${pages == 1 ? '1 pagina' : '$pages pagine'}.'
          : 'Contiene tutte le pagine del quaderno: si può eliminare solo il '
                'capitolo, tenendo le pagine.',
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Annulla'),
      ),
      if (canDeletePages)
        TextButton(
          onPressed: () => Navigator.of(context).pop(ChapterDeletion.withPages),
          child: const Text('Elimina anche le pagine'),
        ),
      if (canKeep)
        FilledButton(
          onPressed: () => Navigator.of(context).pop(ChapterDeletion.keepPages),
          child: const Text('Tieni le pagine'),
        ),
    ],
  ),
);
