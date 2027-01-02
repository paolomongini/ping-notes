import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/theming/adaptive_icon.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';

/// Shows how the synchronization is going; a tap starts it now.
class const SyncingButton({super.key}) extends HookWidget {
  /// Whether to force the button to look tappable (for screenshots).
  @visibleForTesting
  static var debugForceButtonActive = false;

  @override
  Widget build(BuildContext context) {
    useListenable(pinSync);
    useListenable(stows.username);
    final status = pinSync.status, message = pinSync.message;
    final failed = status == SyncStatus.waiting;

    return IconButton(
      onPressed: switch (status) {
        SyncStatus.off => debugForceButtonActive ? () {} : null,
        _ => () {
          if (failed && message != null) {
            ScaffoldMessenger.maybeOf(context)
              ?..hideCurrentSnackBar()
              ..showSnackBar(SnackBar(content: Text(message)));
          }
          pinSync.now();
        },
      },
      tooltip: switch (status) {
        SyncStatus.off => null,
        SyncStatus.idle => 'Synced',
        SyncStatus.working => 'Syncing…',
        SyncStatus.waiting => message,
      },
      padding: const .all(4),
      constraints: const BoxConstraints(
        minWidth: kMinInteractiveDimension,
        minHeight: kMinInteractiveDimension,
      ),
      icon: Stack(
        alignment: .center,
        children: [
          if (status == SyncStatus.working)
            const Positioned.fill(
              child: CircularProgressIndicator(
                semanticsLabel: 'Syncing progress',
              ),
            ),
          Padding(
            padding: const .all(4),
            child: AspectRatio(
              aspectRatio: 1,
              child: failed
                  ? Icon(
                      Icons.sync_problem,
                      color: ColorScheme.of(context).error,
                    )
                  : const AdaptiveIcon(
                      icon: Icons.sync,
                      cupertinoIcon: CupertinoIcons.arrow_2_circlepath,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
