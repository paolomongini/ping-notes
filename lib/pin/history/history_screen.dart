import 'dart:async';
import 'dart:io';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/history/notebook_history.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';

/// What the screens of the past did, for the notebook under them to show.
typedef HistoryResult = ({String message, String? pageId});

/// When a point was, in the time of this device: "Sat 2 January, 10:15".
String historyTime(DateTime time) =>
    DateFormat('EEE d MMMM, HH:mm').format(time.toLocal());

/// How two states of a notebook differ, in a few words.
String describeChanges(Manifest? before, Manifest after) {
  String pages(int n) => n == 1 ? '1 page' : '$n pages';
  if (before == null) return pages(after.pages.length);
  var changed = 0, added = 0;
  for (final MapEntry(key: id, value: entry) in after.pages.entries) {
    final old = before.pages[id];
    if (old == null) {
      added++;
    } else if (old.file != entry.file) {
      changed++;
    }
  }
  final removed = before.pages.keys
      .where((id) => !after.pages.containsKey(id))
      .length;
  final parts = [
    if (changed > 0) '${pages(changed)} changed',
    if (added > 0) '${pages(added)} added',
    if (removed > 0) '${pages(removed)} deleted',
  ];
  return parts.isEmpty ? 'Chapters or settings' : parts.join(', ');
}

/// The past states of a notebook, by day. Pops with a [HistoryResult] when
/// something was brought back.
class HistoryScreen extends StatefulWidget {
  const new({super.key, required this.path, required this.root, this.pageId});

  /// The notebook, relative to the documents folder, and its folder.
  final String path;
  final Directory root;

  /// The page being looked at: a past state opens there.
  final String? pageId;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  NotebookHandle? _handle;
  List<({HistoryPoint point, String changes})>? _points;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final handle = await pinNotebookStore.open(widget.root);
      if (!mounted) {
        await handle.close();
        return;
      }
      _handle = handle;
      final history = handle.session.directory.history;
      await handle.session.saver.idle;
      final points = await history.points();
      final shown = <({HistoryPoint point, String changes})>[];
      Manifest? before;
      for (final point in points.reversed) {
        final Manifest manifest;
        try {
          manifest = await history.read(point);
        } on Object {
          shown.add((point: point, changes: 'This moment cannot be read'));
          continue;
        }
        shown.add((point: point, changes: describeChanges(before, manifest)));
        before = manifest;
      }
      if (mounted) setState(() => _points = shown.reversed.toList());
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void dispose() {
    _handle?.close().ignore();
    super.dispose();
  }

  Future<void> _openPoint(HistoryPoint point) async {
    final result = await Navigator.of(context).push<HistoryResult>(
      MaterialPageRoute(
        builder: (_) => PinNotebookScreen(
          path: widget.path,
          initialPageId: widget.pageId,
          past: point,
        ),
      ),
    );
    if (result != null && mounted) Navigator.of(context).pop(result);
  }

  static String _day(DateTime time) {
    final day = DateUtils.dateOnly(time), today = DateUtils.dateOnly(.now());
    if (day == today) return 'Today';
    if (day == DateUtils.addDaysToDate(today, -1)) return 'Yesterday';
    return DateFormat(day.year == today.year ? 'EEEE d MMMM' : 'EEEE d MMMM y')
        .format(day);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('History')),
    body: switch ((_error, _points)) {
      (final Object error, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('Cannot read the history:\n$error'),
        ),
      ),
      (_, null) => const Center(child: CircularProgressIndicator()),
      (_, []) => const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Nothing here yet. While you work, the notebook is kept as it was '
            'every 5 minutes.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
      (_, final points?) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView.builder(
            itemCount: points.length,
            itemBuilder: (context, i) {
              final (:point, :changes) = points[i];
              final time = point.time.toLocal();
              final day = _day(time);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (i == 0 || _day(points[i - 1].point.time.toLocal()) != day)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
                      child: Text(
                        day,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                  ListTile(
                    leading: Text(
                      DateFormat.Hm().format(time),
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    title: Text(changes),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => unawaited(_openPoint(point)),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    },
  );
}
