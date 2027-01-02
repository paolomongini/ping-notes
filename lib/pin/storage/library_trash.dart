import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/file_place.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/sync/sync_state.dart';

/// Something deleted, that can still come back.
typedef Trashed = ({
  /// Where it is now, inside the trash.
  Directory directory,

  /// Its file name: `Name.ping`, or `Name.sbn2` for a Saber note.
  String name,

  /// The folder of the library it was in, `''` for the library itself.
  String folder,
  DateTime deleted,
});

/// What was deleted from a library, kept for [keptFor] in a hidden folder of
/// it: one folder each, `<time>-<name>`, that says where it was.
class LibraryTrash {
  new(this.library);

  static final log = Logger('LibraryTrash');

  final Directory library;

  static const folderName = '.trash';
  static const keptFor = Duration(days: 30);

  Directory get directory => Directory(p.join(library.path, folderName));

  static final _dated = RegExp(r'^(\d{13,16})-(.+)$');

  static bool isNotebook(Trashed trashed) =>
      NotebookDirectory.isNotebook(trashed.name);

  /// The picture of its first page, which may not exist.
  static File thumbnailOf(Trashed trashed) => File(
    isNotebook(trashed)
        ? p.join(trashed.directory.path, PinLibrary.thumbnailName)
        : p.join(trashed.directory.path, '${trashed.name}.p'),
  );

  static File _infoOf(Directory directory, {required bool isNotebook}) => File(
    isNotebook
        ? p.join(directory.path, SyncState.folderName, 'trash.json')
        : p.join(directory.path, 'trash.json'),
  );

  /// The sync state of a notebook in the trash. Not with its own name: taken
  /// out by hand, the notebook must not seem deleted elsewhere.
  static File _stateOf(Directory notebook) =>
      File(p.join(notebook.path, SyncState.folderName, 'sync.trashed.json'));

  String _folderOf(FileSystemEntity entity) {
    final folder = p.relative(entity.parent.path, from: library.path);
    return folder == '.' ? '' : p.split(folder).join('/');
  }

  Directory _place(DateTime now, String name) {
    for (var time = now.millisecondsSinceEpoch; ; time++) {
      final place = Directory(p.join(directory.path, '$time-$name'));
      if (!place.existsSync()) return place;
    }
  }

  static Future<void> _writeInfo(File file, String folder) async {
    await file.parent.create(recursive: true);
    await writeFileAtomically(
      file,
      utf8.encode(jsonEncode({'folder': folder})),
    );
  }

  /// Takes [notebook] out of the library, in one step: nothing is ever half
  /// deleted. Returns false, and does nothing, if [isFree] says at the last
  /// moment that somebody uses it.
  Future<bool> put(
    Directory notebook, {
    DateTime? now,
    bool Function()? isFree,
  }) async {
    await directory.create(recursive: true);
    try {
      await _writeInfo(
        _infoOf(notebook, isNotebook: true),
        _folderOf(notebook),
      );
    } on FileSystemException catch (e) {
      // It would come back to the library itself.
      log.warning('Not noted where ${notebook.path} was', e);
    }
    if (!(isFree?.call() ?? true)) return false;
    final place = _place(now ?? DateTime.now(), p.basename(notebook.path));
    notebook.renameSync(place.path);
    final state = SyncState.fileIn(place);
    if (state.existsSync()) await state.rename(_stateOf(place).path);
    return true;
  }

  /// Takes a Saber note out of the library: [note] and its [attachments],
  /// whose names begin with that of the note.
  Future<void> putNote(
    File note,
    List<File> attachments, {
    DateTime? now,
  }) async {
    await directory.create(recursive: true);
    final place = _place(now ?? DateTime.now(), p.basename(note.path));
    await _writeInfo(_infoOf(place, isNotebook: false), _folderOf(note));
    for (final file in [note, ...attachments]) {
      await file.rename(p.join(place.path, p.basename(file.path)));
    }
  }

  /// What there is, the last deleted first.
  Future<List<Trashed>> list() async {
    if (!directory.existsSync()) return [];
    final found = <Trashed>[];
    await for (final each in directory.list(followLinks: false)) {
      if (each is! Directory) continue;
      final match = _dated.firstMatch(p.basename(each.path));
      if (match == null) continue;
      final name = match[2]!;
      var folder = '';
      try {
        final info = _infoOf(
          each,
          isNotebook: NotebookDirectory.isNotebook(name),
        );
        if (info.existsSync()) {
          folder =
              (jsonDecode(await info.readAsString()) as Map)['folder']
                  as String;
        }
      } on Object catch (e) {
        log.warning('Not known where ${each.path} was', e);
      }
      found.add((
        directory: each,
        name: name,
        folder: folder,
        deleted: DateTime.fromMillisecondsSinceEpoch(int.parse(match[1]!)),
      ));
    }
    return found..sort((a, b) => b.deleted.compareTo(a.deleted));
  }

  /// Puts it back where it was, as `Name (2)` if there is another one now.
  /// Returns the notebook or the note.
  Future<FileSystemEntity> restore(Trashed trashed) async {
    final parent = Directory(
      p.joinAll([library.path, ...trashed.folder.split('/')]),
    );
    await parent.create(recursive: true);
    return isNotebook(trashed)
        ? _restoreNotebook(trashed, parent)
        : _restoreNote(trashed, parent);
  }

  Future<Directory> _restoreNotebook(Trashed trashed, Directory parent) async {
    final from = trashed.directory;
    final kept = _stateOf(from);
    if (kept.existsSync()) {
      try {
        final state = await SyncState.parse(kept);
        await state.copyWith(restored: true).write(from);
      } on Object catch (e) {
        // As one that never met the server: a merge then deletes nothing.
        log.warning('The sync state of ${from.path} cannot be read', e);
      }
    }
    final target = uniqueNotebookFolder(
      parent,
      p.basenameWithoutExtension(trashed.name),
    );
    // Its `.ping` file is to be written again.
    final place = FilePlace.fileIn(from);
    if (place.existsSync()) await place.delete();
    await from.rename(target.path);
    for (final file in [_stateOf(target), _infoOf(target, isNotebook: true)]) {
      try {
        if (file.existsSync()) await file.delete();
      } on FileSystemException catch (e) {
        log.fine('Left behind: $e');
      }
    }
    return target;
  }

  Future<File> _restoreNote(Trashed trashed, Directory parent) async {
    final from = trashed.directory;
    final base = p.basenameWithoutExtension(trashed.name);
    final extension = p.extension(trashed.name);
    bool isTaken(String name) => const [
      '.sbn2',
      '.sbn',
    ].any((each) => File(p.join(parent.path, '$name$each')).existsSync());
    var name = base;
    for (var n = 2; isTaken(name); n++) {
      name = '$base ($n)';
    }
    final target = p.join(parent.path, '$name$extension');
    // The note last: in the library it is whole.
    final files = from.listSync().whereType<File>().toList()
      ..sort((a, b) => b.path.length.compareTo(a.path.length));
    for (final file in files) {
      final fileName = p.basename(file.path);
      if (!fileName.startsWith(trashed.name)) continue;
      await file.rename('$target${fileName.substring(trashed.name.length)}');
    }
    await from.delete(recursive: true);
    return File(target);
  }

  /// Deletes it for good.
  Future<void> delete(Trashed trashed) async {
    if (!trashed.directory.existsSync()) return;
    await trashed.directory.delete(recursive: true);
  }

  /// Deletes for good what has been there longer than [keptFor].
  Future<void> expire({DateTime? now}) async {
    final time = now ?? DateTime.now();
    for (final each in await list()) {
      if (time.difference(each.deleted) <= keptFor) continue;
      try {
        await delete(each);
      } on FileSystemException catch (e) {
        log.warning('Still in the trash: ${each.directory.path}', e);
      }
    }
  }
}
