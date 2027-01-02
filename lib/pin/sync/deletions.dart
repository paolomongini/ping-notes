import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/sync/sync_state.dart';

/// The notebooks deleted here that the server does not know about yet, with
/// how they were the last time it did.
///
/// Only what the user deletes in the app gets here. A notebook that is just
/// missing (a folder that did not open, a disk taken away) is not deleted
/// from the server: it comes back.
class Deletions {
  new(this.file);

  static final log = Logger('Deletions');

  final File file;
  Future<void> _last = Future.value();

  /// To be called before the notebook is deleted. Nothing if it was never on
  /// a server. Returns what was noted.
  Future<SyncState?> add(Directory notebook) async {
    final SyncState? state;
    try {
      state = await SyncState.read(notebook);
    } on Object catch (e) {
      log.warning('${notebook.path} will come back: no sync state', e);
      return null;
    }
    if (state == null) return null;
    await _change((all) => [...all, state!]);
    return state;
  }

  Future<void> remove(SyncState state) => _change(
    (all) => [
      for (final each in all)
        if (each.head.id != state.head.id || each.server != state.server) each,
    ],
  );

  Future<List<SyncState>> read() async {
    if (!file.existsSync()) return const [];
    try {
      return [
        for (final json in jsonDecode(await file.readAsString()) as List)
          SyncState.fromJson(json as Json),
      ];
    } on Object catch (e) {
      log.warning('What was deleted comes back: cannot read the list', e);
      return const [];
    }
  }

  Future<void> _change(List<SyncState> Function(List<SyncState> all) change) {
    final run = _last.then((_) async {
      final next = change(await read());
      await file.parent.create(recursive: true);
      await writeFileAtomically(
        file,
        utf8.encode(jsonEncode([for (final each in next) each.toJson()])),
      );
    });
    _last = run.catchError((_) {});
    return run;
  }
}
