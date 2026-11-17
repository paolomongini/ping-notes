import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';

/// One undoable change: the state of what it touched, before and after.
///
/// Pages and outlines are immutable, so undo is "put back the before
/// values" for every edit: no hand-written inverse per command.
final class NotebookEdit {
  new({
    required this.label,
    this.outlineBefore,
    this.outlineAfter,
    Map<String, PageData?> pagesBefore = const {},
    Map<String, PageData?> pagesAfter = const {},
  }) : assert(
         (outlineBefore == null) == (outlineAfter == null),
         'outline before and after go together',
       ),
       assert(
         pagesBefore.keys.toSet().containsAll(pagesAfter.keys) &&
             pagesAfter.keys.toSet().containsAll(pagesBefore.keys),
         'pages before and after must cover the same ids',
       ),
       pagesBefore = Map.unmodifiable(pagesBefore),
       pagesAfter = Map.unmodifiable(pagesAfter);

  /// Short description for the UI, e.g. "Elimina pagine".
  final String label;

  final NotebookOutline? outlineBefore;
  final NotebookOutline? outlineAfter;

  /// `null` means the page does not exist on that side
  /// (created or deleted by this edit).
  final Map<String, PageData?> pagesBefore;
  final Map<String, PageData?> pagesAfter;

  NotebookEdit get inverse => NotebookEdit(
    label: label,
    outlineBefore: outlineAfter,
    outlineAfter: outlineBefore,
    pagesBefore: pagesAfter,
    pagesAfter: pagesBefore,
  );
}

/// Undo and redo stacks for one notebook.
class EditHistory {
  new({this.limit = 500});

  /// Oldest edits are forgotten beyond this many.
  final int limit;

  final _undo = <NotebookEdit>[];
  final _redo = <NotebookEdit>[];

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  String? get undoLabel => _undo.isEmpty ? null : _undo.last.label;
  String? get redoLabel => _redo.isEmpty ? null : _redo.last.label;

  /// Records a new edit; anything that could be redone is dropped.
  void record(NotebookEdit edit) {
    _undo.add(edit);
    if (_undo.length > limit) _undo.removeAt(0);
    _redo.clear();
  }

  /// Returns the edit to revert, or null.
  NotebookEdit? takeUndo() {
    if (_undo.isEmpty) return null;
    final edit = _undo.removeLast();
    _redo.add(edit);
    return edit;
  }

  /// Returns the edit to apply again, or null.
  NotebookEdit? takeRedo() {
    if (_redo.isEmpty) return null;
    final edit = _redo.removeLast();
    _undo.add(edit);
    return edit;
  }
}
