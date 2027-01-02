import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';

/// Where the file of a notebook is, and what was in it the last time it was
/// written or read. Kept in the `local/` folder of the working folder.
final class FilePlace {
  const new({
    required this.path,
    required this.manifest,
    this.size,
    this.modified,
    this.checked = const {},
    this.mustWrite = false,
  });

  /// Relative to the library, with `/`: on iOS the library itself moves with
  /// every update of the app. Null if there is no such file any more.
  final String? path;

  /// What the file says: where a merge starts from, if somebody else changes
  /// it. Its id is that of the file, which a copy has in common with the
  /// original.
  final Manifest manifest;

  /// Of the file at that moment. Null: it was never there, or it has to be
  /// looked at again.
  final int? size;
  final DateTime? modified;

  /// The assets known to be good: they never change.
  final Set<String> checked;

  /// The file is damaged: it is written again even if nothing changed.
  final bool mustWrite;

  /// The same file, somewhere else.
  FilePlace at(String? path) => FilePlace(
    path: path,
    manifest: manifest,
    size: size,
    modified: modified,
    checked: checked,
    mustWrite: mustWrite,
  );

  /// The same, to be written again whatever it says.
  FilePlace toWrite() => FilePlace(
    path: path,
    manifest: manifest,
    checked: checked,
    mustWrite: true,
  );

  /// [manifest] is what the file says, as [stat] found it.
  FilePlace seen(FileStat stat, Manifest manifest, {bool mustWrite = false}) =>
      FilePlace(
        path: path,
        manifest: manifest,
        size: stat.size,
        modified: stat.modified.toUtc(),
        checked: checked,
        mustWrite: mustWrite,
      );

  bool isAsLeft(FileStat stat) =>
      stat.size == size && stat.modified.toUtc() == modified;

  static File fileIn(Directory folder) =>
      File(p.join(folder.path, 'local', 'file.json'));

  /// Null if there is none. Throws if it cannot be read.
  static Future<FilePlace?> read(Directory folder) async {
    final file = fileIn(folder);
    if (!file.existsSync()) return null;
    final json = jsonDecode(await file.readAsString()) as Json;
    return FilePlace(
      path: json['path'] as String?,
      manifest: Manifest.fromJson(json['manifest']! as Json),
      size: json['size'] as int?,
      modified: switch (json['modified']) {
        final int time => DateTime.fromMicrosecondsSinceEpoch(
          time,
          isUtc: true,
        ),
        _ => null,
      },
      checked: {...?(json['checked'] as List<Object?>?)?.cast<String>()},
      mustWrite: json['mustWrite'] == true,
    );
  }

  Future<void> write(Directory folder) async {
    final file = fileIn(folder);
    // Not recursive: a notebook that went away must not leave a ghost.
    await file.parent.create();
    await writeFileAtomically(
      file,
      utf8.encode(
        jsonEncode({
          'path': path,
          'manifest': manifest.toJson(),
          'size': ?size,
          'modified': ?modified?.microsecondsSinceEpoch,
          'checked': checked.toList(),
          if (mustWrite) 'mustWrite': true,
        }),
      ),
    );
  }
}
