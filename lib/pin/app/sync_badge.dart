import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/app/sync_panel.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';

/// The symbols of the synchronization, the same everywhere: a green tick,
/// orange arrows, red when something cannot go, gray without a connection.
(IconData, Color) syncLook(BuildContext context, SyncMark mark) =>
    switch (mark) {
      SyncMark.synced => (Icons.check_circle, Colors.green.shade600),
      SyncMark.syncing => (Icons.sync, Colors.orange.shade700),
      SyncMark.problem => (Icons.sync_problem, ColorScheme.of(context).error),
      SyncMark.held => (
        Icons.pause_circle_outline,
        ColorScheme.of(context).onSurfaceVariant,
      ),
      SyncMark.offline => (
        Icons.cloud_off,
        ColorScheme.of(context).onSurfaceVariant,
      ),
    };

/// Says at the top of a notebook whether the server has all of it. Nothing if
/// nobody is logged in. In words with a long press or the mouse over it.
class const SyncBadge({
  super.key,
  required final OpenNotebook notebook,

  /// Library path of the notebook.
  required final String path,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([pinSync, notebook]),
    builder: (context, _) {
      final shown = pinSync.markOf(
        path,
        hasUnsavedChanges: notebook.hasUnsavedChanges,
      );
      if (shown == null) return const SizedBox.shrink();
      final (icon, color) = syncLook(context, shown.mark);
      return IconButton(
        tooltip: shown.message,
        icon: Icon(icon, color: color),
        // During a pause a tap must not end it by mistake.
        onPressed: () => pinSync.isPaused
            ? unawaited(showSyncPanel(context))
            : pinSync.now(),
      );
    },
  );
}

/// The same on the card of a notebook, over its picture.
class const SyncCardMark({
  super.key,

  /// Library path of a note. Only notebooks are synchronized.
  required final String path,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    if (!PinLibrary.isNotebookPath(path)) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: pinSync,
      builder: (context, _) {
        final shown = pinSync.markOf(path);
        if (shown == null) return const SizedBox.shrink();
        final (icon, color) = syncLook(context, shown.mark);
        return Tooltip(
          message: shown.message,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: ColorScheme.of(context).surface.withValues(alpha: 0.9),
              shape: BoxShape.circle,
            ),
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: Icon(icon, color: color, size: 20),
            ),
          ),
        );
      },
    );
  }
}
