import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pages/editor/editor.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_files.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/storage/library_trash.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// The notebook is open and cannot be moved or deleted under it.
class NotebookInUseException implements Exception {
  const new(this.path);
  final String path;
  @override
  String toString() => 'The notebook is open: close it and try again.';
}

/// Delete, rename and move for Pin notebooks, used by the note actions
/// in Recent and Browse. Paths are library paths (`/folder/Name.ping`).
abstract final class PinNotebookFiles {
  static Directory directoryOf(String path) => Directory(
    p.join(PinLibrary.notebooksDirectory, path.replaceFirst('/', '')),
  );

  /// The folder name [rename] would use for [name] (without `.ping`).
  static String folderNameFor(String name) => safeFolderName(name);

  /// Waits briefly for a notebook that is still closing (e.g. just left,
  /// saving in the background). Throws [NotebookInUseException] if it stays
  /// open, e.g. because its last save failed.
  static Future<void> _requireClosed(String path) async {
    final dir = directoryOf(path);
    await pinFiles.idle;
    for (var i = 0; i < 40 && pinNotebookStore.isOpen(dir); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (pinNotebookStore.isOpen(dir)) throw NotebookInUseException(path);
  }

  /// Where deleted notebooks stay for a while.
  static LibraryTrash get _trash =>
      LibraryTrash(Directory(PinLibrary.notebooksDirectory));

  /// The same for the notes of Saber, and for notebooks from when they were
  /// folders in the library.
  static LibraryTrash get _libraryTrash =>
      LibraryTrash(Directory(p.normalize(FileManager.documentsDirectory)));

  static List<LibraryTrash> get _trashes => [
    _trash,
    if (PinLibrary.workDirectory != null) _libraryTrash,
  ];

  /// What was deleted, the last first.
  static Future<List<Trashed>> trashed() async =>
      [for (final trash in _trashes) ...await trash.list()]
        ..sort((a, b) => b.deleted.compareTo(a.deleted));

  static Future<void> expireTrash() async {
    for (final trash in _trashes) {
      await trash.expire();
    }
  }

  static Future<void> deleteForGood(Trashed trashed) => _trash.delete(trashed);

  /// Moves a notebook to the trash.
  ///
  /// If it is on a server, the other devices delete it too.
  static Future<void> delete(String path) =>
      pinSync.hold(directoryOf(path), () => _delete(path));

  static Future<void> _delete(String path) async {
    await _requireClosed(path);
    final dir = directoryOf(path);
    // Its file must not be written while the folder goes away.
    await pinFiles.exclusive(() async {
      if (pinNotebookStore.isOpen(dir)) throw NotebookInUseException(path);
      await pinSync.noteDeleted(dir);
      if (dir.existsSync()) await _trash.put(dir);
    });
    await pinFiles.deleteFile(path);
    placed(path, null);
  }

  /// Moves the Saber note at [path] (without extension) to the trash, with its
  /// pictures and its preview.
  static Future<void> deleteNote(String path) async {
    for (final extension in [Editor.extension, Editor.extensionOldJson]) {
      final note = FileManager.getFile('$path$extension');
      if (!note.existsSync()) continue;
      final name = p.basename(note.path);
      await _libraryTrash.putNote(note, [
        for (final file in note.parent.listSync().whereType<File>())
          if (p.basename(file.path).startsWith('$name.') &&
              FileManager.assetFileRegex.hasMatch(file.path))
            file,
      ]);
    }
    placed(path, null);
  }

  /// Takes [trashed] out of the trash. Returns its library path.
  static Future<String> restore(Trashed trashed) async {
    final trash = _trashes.firstWhere(
      (each) => p.isWithin(each.library.path, trashed.directory.path),
    );
    final back = await trash.restore(trashed);
    var path = PinLibrary.libraryPath(back.path, from: trash.library.path);
    if (back is File) {
      path = p.posix.withoutExtension(path);
    } else {
      await pinFiles.look();
    }
    PinLibrary.markRecentlyOpened(path);
    placed(null, path);
    return path;
  }

  /// Renames the notebook to [newName] (without `.ping`): its folder and its
  /// title. Returns the new path.
  static Future<String> rename(String path, String newName) =>
      pinSync.hold(directoryOf(path), () => _rename(path, newName));

  static Future<String> _rename(String path, String newName) async {
    await _requireClosed(path);
    final folderName = folderNameFor(newName);
    var target = path;
    if (folderName != PinLibrary.displayName(path)) {
      target = await _moveFolder(path, p.posix.dirname(path), folderName);
    }
    await _setTitle(target, newName);
    return target;
  }

  /// Updates only the title in the manifest (an atomic commit), without
  /// opening the notebook. A damaged manifest leaves the title unchanged.
  static Future<void> _setTitle(String path, String title) async {
    try {
      final directory = NotebookDirectory(directoryOf(path));
      final manifest = await directory.readManifest();
      if (manifest.isNewerFormat || manifest.title == title) return;
      await directory.commit(
        manifest.copyWith(title: title),
        previous: manifest,
      );
    } on Object catch (e) {
      debugPrint('Pin: renamed $path but could not update its title: $e');
    }
  }

  /// Moves the notebook into [folder] (a library path, e.g. `/Scuola`),
  /// keeping its name, or adding " (2)" if taken. Returns the new path.
  static Future<String> move(String path, String folder) =>
      pinSync.hold(directoryOf(path), () => _move(path, folder));

  static Future<String> _move(String path, String folder) async {
    await _requireClosed(path);
    final normalized = _normalizeFolder(folder);
    if (p.posix.dirname(path) == normalized) return path;
    return _moveFolder(path, normalized, PinLibrary.displayName(path));
  }

  /// The name [move] would give the notebook in [folder] (with " (2)" etc.
  /// when needed), without `.ping`. For the Move dialog's preview.
  static String nameAfterMove(String path, String folder) {
    final normalized = _normalizeFolder(folder);
    if (p.posix.dirname(path) == normalized) {
      return PinLibrary.displayName(path);
    }
    return p.basenameWithoutExtension(
      uniqueNotebookFolder(
        directoryOf(normalized),
        PinLibrary.displayName(path),
      ).path,
    );
  }

  static String _normalizeFolder(String folder) =>
      folder.endsWith('/') && folder.length > 1
      ? folder.substring(0, folder.length - 1)
      : folder;

  static Future<String> _moveFolder(
    String path,
    String toFolder,
    String name,
  ) async {
    final from = directoryOf(path);
    final target = await pinFiles.exclusive(() async {
      if (pinNotebookStore.isOpen(from)) throw NotebookInUseException(path);
      final target = uniqueNotebookFolder(directoryOf(toFolder), name);
      await target.parent.create(recursive: true);
      await from.rename(target.path);
      return target;
    });
    final targetPath = PinLibrary.relativePath(target);
    placed(path, targetPath);
    return targetPath;
  }

  /// Tells Recent and Browse that a notebook came ([from] null), went away
  /// ([to] null) or moved.
  static void placed(String? from, String? to) {
    if (from != null) {
      pinSync.forget(from);
      _replaceInRecents(from, to);
      _announce(FileOperationType.delete, from);
    } else if (to != null) {
      // After those opened here.
      final recents = stows.recentFiles;
      if (!recents.value.contains(to) &&
          recents.value.length < FileManager.maxRecentlyAccessedFiles) {
        recents.value.add(to);
        recents.notifyListeners();
      }
    }
    if (to != null) _announce(FileOperationType.write, to);
  }

  static void _replaceInRecents(String from, String? to) {
    final recents = stows.recentFiles;
    final index = recents.value.indexOf(from);
    if (index == -1) return;
    if (to == null) {
      recents.value.removeAt(index);
    } else {
      recents.value[index] = to;
    }
    recents.notifyListeners();
  }

  /// Recent and Browse listen here to refresh.
  static void _announce(FileOperationType type, String path) =>
      FileManager.fileWriteStream.add(FileOperation(type, path));

  /// Runs a notebook action from a dialog and shows a message if it
  /// fails, instead of failing silently. Returns whether it succeeded.
  static Future<bool> guarded(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await action();
      return true;
    } on Object catch (e) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            e is NotebookInUseException ? '$e' : 'Operation failed: $e',
          ),
        ),
      );
      return false;
    }
  }
}
