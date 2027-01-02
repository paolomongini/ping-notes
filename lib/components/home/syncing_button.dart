import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/theming/adaptive_icon.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/app/sync_badge.dart';
import 'package:ping_notes/pin/app/sync_panel.dart';

/// Shows how the synchronization is going. A tap starts it now; a long press
/// or a right click lists the notebooks it is about.
class const SyncingButton({super.key}) extends HookWidget {
  /// Whether to force the button to look tappable (for screenshots).
  @visibleForTesting
  static var debugForceButtonActive = false;

  @override
  Widget build(BuildContext context) {
    useListenable(pinSync);
    useListenable(stows.username);
    final status = pinSync.status, message = pinSync.message;
    final mark = switch (status) {
      SyncStatus.off => null,
      SyncStatus.idle => SyncMark.synced,
      SyncStatus.working => SyncMark.syncing,
      SyncStatus.waiting => SyncMark.problem,
      SyncStatus.paused => SyncMark.held,
    };
    if (mark == null) {
      return IconButton(
        onPressed: debugForceButtonActive ? () {} : null,
        icon: const AdaptiveIcon(
          icon: Icons.sync,
          cupertinoIcon: CupertinoIcons.arrow_2_circlepath,
        ),
      );
    }

    final (icon, color) = syncLook(context, mark);
    void showList() => unawaited(showSyncPanel(context));
    return Tooltip(
      message: mark == SyncMark.synced ? 'Connected' : message ?? 'Syncing',
      // Only under the mouse: a long press opens the list.
      triggerMode: TooltipTriggerMode.manual,
      child: GestureDetector(
        onLongPress: showList,
        onSecondaryTap: showList,
        child: IconButton(
          onPressed: () {
            if (mark == SyncMark.held) return showList();
            if (mark == SyncMark.problem && message != null) {
              ScaffoldMessenger.maybeOf(context)
                ?..hideCurrentSnackBar()
                ..showSnackBar(SnackBar(content: Text(message)));
            }
            pinSync.now();
          },
          icon: Icon(icon, color: color),
        ),
      ),
    );
  }
}
