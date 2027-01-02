import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/sync/sync_head.dart';

/// The last state this device and the server both had: where a merge starts
/// from. Kept in the `local/` folder of the notebook, never sent.
final class SyncState {
  const new({required this.server, required this.tag, required this.head});

  /// Which account it is about: with another one, the two never met.
  final String server;
  final String tag;
  final SyncHead head;

  static const folderName = 'local';

  static File fileIn(Directory notebook) =>
      File(p.join(notebook.path, folderName, 'sync.json'));

  /// Null if there is none. Throws if it cannot be read.
  static Future<SyncState?> read(Directory notebook) async {
    final file = fileIn(notebook);
    if (!file.existsSync()) return null;
    final json = jsonDecode(await file.readAsString()) as Json;
    return SyncState(
      server: json['server']! as String,
      tag: json['tag']! as String,
      head: SyncHead.fromJson(json['head']! as Json),
    );
  }

  Future<void> write(Directory notebook) async {
    final file = fileIn(notebook);
    await file.parent.create(recursive: true);
    await writeFileAtomically(
      file,
      utf8.encode(
        jsonEncode({'server': server, 'tag': tag, 'head': head.toJson()}),
      ),
    );
  }
}
