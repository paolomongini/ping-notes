import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/app/sync_badge.dart';
import 'package:ping_notes/pin/sync/sync_mode.dart';

/// What the synchronization does, notebook by notebook.
Future<void> showSyncPanel(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => const Dialog(child: _SyncPanel()),
);

class const _SyncPanel() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 480, maxHeight: 560),
    child: ListenableBuilder(
      listenable: pinSync,
      builder: (context, _) {
        final current = pinSync.current, recent = pinSync.recent;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _header(context),
            if (pinSync.status != SyncStatus.off)
              _When(mode: stows.pinSyncMode.value, isPaused: pinSync.isPaused),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 8),
                children: [
                  for (final item in current) _Line(item),
                  if (recent.isNotEmpty) const _Title('Since Ping was opened'),
                  for (final item in recent) _Line(item),
                  if (current.isEmpty && recent.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('Nothing was sent or received yet.'),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    ),
  );

  Widget _header(BuildContext context) {
    final (mark, text) = switch (pinSync.status) {
      SyncStatus.off => (SyncMark.offline, 'Not logged in'),
      SyncStatus.idle => (SyncMark.synced, 'Connected'),
      SyncStatus.working => (SyncMark.syncing, pinSync.message ?? 'Syncing…'),
      SyncStatus.waiting => (
        SyncMark.problem,
        pinSync.message ?? 'Not connected',
      ),
      SyncStatus.paused => (SyncMark.held, pinSync.pauseMessage),
    };
    final (icon, color) = syncLook(context, mark);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      child: Row(
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 16),
          Expanded(child: Text(text, style: TextTheme.of(context).titleMedium)),
          if (pinSync.isPaused && pinSync.status != SyncStatus.off)
            OutlinedButton(
              style: _readable(context),
              onPressed: pinSync.resume,
              child: const Text('Resume'),
            )
          else
            OutlinedButton(
              style: _readable(context),
              onPressed: pinSync.status == SyncStatus.off ? null : pinSync.now,
              child: const Text('Sync now'),
            ),
        ],
      ),
    );
  }
}

/// The color of the system, that buttons have otherwise, may be so dark that
/// they look disabled.
ButtonStyle _readable(BuildContext context) => OutlinedButton.styleFrom(
  foregroundColor: ColorScheme.of(context).onSurface,
);

/// When to synchronize, and a pause.
class const _When({required final SyncMode mode, required final bool isPaused})
    extends StatelessWidget {
  static const _pauses = [
    ('30 minutes', Duration(minutes: 30)),
    ('1 hour', Duration(hours: 1)),
    ('2 hours', Duration(hours: 2)),
    ('8 hours', Duration(hours: 8)),
    ('24 hours', Duration(hours: 24)),
    ('Until I resume', null),
  ];

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 8, 12),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SegmentedButton<SyncMode>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: SyncMode.live, label: Text('While I write')),
            ButtonSegment(value: SyncMode.onClose, label: Text('When I close')),
          ],
          selected: {mode},
          onSelectionChanged: (chosen) => pinSync.setMode(chosen.single),
        ),
        if (!isPaused)
          MenuAnchor(
            menuChildren: [
              for (final (label, time) in _pauses)
                MenuItemButton(
                  onPressed: () => pinSync.pause(time),
                  child: Text(label),
                ),
            ],
            builder: (context, menu, _) => OutlinedButton.icon(
              style: _readable(context),
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
              icon: const Icon(Icons.pause_circle_outline),
              label: const Text('Pause'),
            ),
          ),
      ],
    ),
  );
}

class const _Title(final String text) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Text(text, style: TextTheme.of(context).labelLarge),
  );
}

class const _Line(final SyncItem item) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = ColorScheme.of(context);
    final (icon, color, text) = switch (item.kind) {
      SyncItemKind.syncing => (Icons.sync, Colors.orange.shade700, 'Syncing'),
      SyncItemKind.held => (
        Icons.pause_circle_outline,
        colors.onSurfaceVariant,
        pinSync.isPaused ? 'Waiting' : 'Synced when you close it',
      ),
      SyncItemKind.deleting => (
        Icons.delete_outline,
        Colors.orange.shade700,
        'Deleting on the server',
      ),
      SyncItemKind.problem => (
        Icons.sync_problem,
        colors.error,
        item.message ?? 'Not synced',
      ),
      SyncItemKind.sent => (
        Icons.cloud_upload_outlined,
        Colors.green.shade600,
        'Sent',
      ),
      SyncItemKind.received => (
        Icons.cloud_download_outlined,
        Colors.green.shade600,
        'Received',
      ),
      SyncItemKind.deleted => (Icons.delete, colors.error, 'Deleted'),
    };
    final folder = p.posix.dirname(item.path);
    return ListTile(
      dense: true,
      leading: Icon(icon, color: color),
      title: Text(PinLibrary.displayName(item.path)),
      subtitle: Text('$folder\n$text'),
      isThreeLine: true,
      trailing: switch (item.time) {
        null => null,
        final time => Text(DateFormat.Hm().format(time)),
      },
    );
  }
}
