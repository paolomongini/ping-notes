import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/sync/sync_head.dart';

/// The last state this device and the server both had: where a merge starts
/// from. Kept in the `local/` folder of the notebook, never sent.
final class SyncState {
  const new({
    required this.server,
    required this.tag,
    required this.head,
    this.before,
    this.folderHere = '',
    this.title = '',
    this.seen,
    this.restored = false,
  });

  /// Which account it is about: with another one, the two never met.
  final String server;
  final String tag;
  final SyncHead head;

  /// The state before [head] that the server had too: where a merge starts
  /// from if [head] turns out to be lost.
  final SyncHead? before;

  /// Where the notebook was in this library at the last exchange. If it is
  /// still there, nobody moved it here: where it goes is what [head] says.
  final String folderHere;

  /// Its title when its folder here was last named after it.
  final String title;

  /// The tag of its folder on the server when there was nothing more to do.
  final String? seen;

  /// Whether it was just taken out of the trash: a deletion on the server is
  /// then the one the user took back.
  final bool restored;

  SyncState copyWith({
    String? folderHere,
    String? title,
    String? seen,
    bool? restored,
  }) => SyncState(
    server: server,
    tag: tag,
    head: head,
    before: before,
    folderHere: folderHere ?? this.folderHere,
    title: title ?? this.title,
    seen: seen ?? this.seen,
    restored: restored ?? this.restored,
  );

  /// What the next merge may need.
  Set<String> get pageFiles => {
    ...head.manifest.pageFiles,
    ...?before?.manifest.pageFiles,
  };

  /// Where to start from to merge [theirs]; null if nothing in common is
  /// known, and then nothing is deleted.
  SyncHead? baseFor(SyncHead theirs) {
    if (theirs.comesFrom(head)) return head;
    final before = this.before;
    return before != null && theirs.comesFrom(before) ? before : null;
  }

  static const folderName = 'local';

  static File fileIn(Directory notebook) =>
      File(p.join(notebook.path, folderName, 'sync.json'));

  /// Null if there is none. Throws if it cannot be read.
  static Future<SyncState?> read(Directory notebook) async {
    final file = fileIn(notebook);
    if (!file.existsSync()) return null;
    return parse(file);
  }

  static Future<SyncState> parse(File file) async =>
      SyncState.fromJson(jsonDecode(await file.readAsString()) as Json);

  factory fromJson(Json json) => SyncState(
    server: json['server']! as String,
    tag: json['tag']! as String,
    head: SyncHead.fromJson(json['head']! as Json),
    before: json['before'] == null
        ? null
        : SyncHead.fromJson(json['before']! as Json),
    folderHere: json['folderHere'] as String? ?? '',
    title: json['title'] as String? ?? '',
    seen: json['seen'] as String?,
    restored: json['restored'] == true,
  );

  Json toJson() => {
    'server': server,
    'tag': tag,
    'head': head.toJson(),
    'before': ?before?.toJson(),
    'folderHere': folderHere,
    'title': title,
    'seen': ?seen,
    if (restored) 'restored': true,
  };

  Future<void> write(Directory notebook) async {
    final file = fileIn(notebook);
    // Not recursive: a notebook that went away must not leave a ghost.
    await file.parent.create();
    await writeFileAtomically(file, utf8.encode(jsonEncode(toJson())));
  }
}
