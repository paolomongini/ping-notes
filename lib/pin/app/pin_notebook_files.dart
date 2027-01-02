import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// The notebook is open and cannot be moved or deleted under it.
class NotebookInUseException implements Exception {
  const new(this.path);
  final String path;
  @override
  String toString() => 'The notebook is open: close it and try again.';
}

/// Delete, rename and move for Pin notebooks, used by the note actions
/// in Recent and Browse. Paths are library paths (`/folder/Name.pin`).
abstract final class PinNotebookFiles {
  static Directory directoryOf(String path) => Directory(
    p.join(FileManager.documentsDirectory, path.replaceFirst('/', '')),
  );

  /// The folder name [rename] would use for [name] (without `.pin`).
  static String folderNameFor(String name) => safeFolderName(name);

  /// Waits briefly for a notebook that is still closing (e.g. just left,
  /// saving in the background). Throws [NotebookInUseException] if it stays
  /// open, e.g. because its last save failed.
  static Future<void> _requireClosed(String path) async {
    final dir = directoryOf(path);
    for (var i = 0; i < 40 && pinNotebookStore.isOpen(dir); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (pinNotebookStore.isOpen(dir)) throw NotebookInUseException(path);
  }

  /// Deletes a notebook. The folder is first renamed to a hidden temporary
  /// name (atomic), then removed: an interrupted delete never leaves a
  /// half-deleted notebook that still looks like one.
  ///
  /// If it is on a server, the other devices delete it too.
  static Future<void> delete(String path) =>
      pinSync.hold(directoryOf(path), () => _delete(path));

  static Future<void> _delete(String path) async {
    await _requireClosed(path);
    final dir = directoryOf(path);
    await pinSync.noteDeleted(dir);
    if (dir.existsSync()) {
      final trash = Directory(
        p.join(dir.parent.path, '.${PinId.generate('del')}.tmp'),
      );
      await dir.rename(trash.path);
      try {
        await trash.delete(recursive: true);
      } on FileSystemException catch (e) {
        // The notebook is gone from the library; leftovers are hidden.
        debugPrint('Pin: could not fully remove ${trash.path}: $e');
      }
    }
    placed(path, null);
  }

  /// Renames the notebook to [newName] (without `.pin`): its folder and its
  /// title. Returns the new path.
  static Future<String> rename(String path, String newName) =>
      pinSync.hold(directoryOf(path), () => _rename(path, newName));

  static Future<String> _rename(String path, String newName) async {
    await _requireClosed(path);
    final folderName = folderNameFor(newName);
    var target = path;
    if ('$folderName${NotebookDirectory.extension}' != p.posix.basename(path)) {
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
  /// when needed), without `.pin`. For the Move dialog's preview.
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
    final target = uniqueNotebookFolder(directoryOf(toFolder), name);
    await directoryOf(path).rename(target.path);
    final targetPath = PinLibrary.relativePath(target);
    placed(path, targetPath);
    return targetPath;
  }

  /// Tells Recent and Browse that a notebook came ([from] null), went away
  /// ([to] null) or moved.
  static void placed(String? from, String? to) {
    if (from != null) {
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
