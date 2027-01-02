import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';

/// Says at the top of a notebook whether the server has all of it: a green
/// tick, or orange arrows while something is on its way. Nothing if nobody is
/// logged in. In words with a long press or the mouse over it.
class const SyncBadge({
  super.key,
  required final OpenNotebook notebook,
  required final Directory root,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([pinSync, notebook]),
    builder: (context, _) {
      final (icon, color, message) = switch (pinSync.status) {
        SyncStatus.off => (null, null, null),
        SyncStatus.waiting => (
          Icons.sync_problem,
          ColorScheme.of(context).error,
          pinSync.message ?? 'Not connected',
        ),
        SyncStatus.idle
            when !notebook.hasUnsavedChanges && !pinSync.isPending(root) =>
          (Icons.check_circle, Colors.green.shade600, 'Connected'),
        _ => (Icons.sync, Colors.orange.shade700, 'Syncing'),
      };
      if (icon == null) return const SizedBox.shrink();
      return IconButton(
        tooltip: message,
        icon: Icon(icon, color: color),
        onPressed: pinSync.now,
      );
    },
  );
}
