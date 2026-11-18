import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/app/pin_app.dart';
import 'package:saber/pin/app/pin_library.dart';
import 'package:saber/pin/import/new_notebook.dart';

/// Delete, rename and move for Pin notebooks, used by Saber's note actions
/// in Recent and Browse. Paths are Saber-style (`/folder/Name.pin`).
abstract final class PinNotebookFiles {
  static Directory directoryOf(String path) => Directory(
    p.join(FileManager.documentsDirectory, path.replaceFirst('/', '')),
  );

  /// A notebook open on screen must not be moved or deleted under it.
  static void _requireClosed(String path) {
    if (pinNotebookStore.isOpen(directoryOf(path))) {
      throw StateError('Il quaderno è aperto: chiudilo prima.');
    }
  }

  static Future<void> delete(String path) async {
    _requireClosed(path);
    final dir = directoryOf(path);
    if (dir.existsSync()) await dir.delete(recursive: true);
    _replaceInRecents(path, null);
    _announce(FileOperationType.delete, path);
  }

  /// Renames the notebook folder to [newName] (without `.pin`) and its title
  /// to match. Returns the new path.
  static Future<String> rename(String path, String newName) async {
    _requireClosed(path);
    if (PinLibrary.displayName(path) == newName) return path;
    final target = await _moveFolder(path, p.posix.dirname(path), newName);
    // Keep the title in step with the name. The folder is already renamed;
    // if the notebook cannot be opened (e.g. a damaged manifest) the rename
    // still stands and the title stays as it was.
    try {
      final handle = await pinNotebookStore.open(directoryOf(target));
      if (!handle.notebook.readOnly) handle.notebook.rename(newName);
      await handle.close();
    } on Object catch (e) {
      debugPrint('Pin: renamed $path but could not update its title: $e');
    }
    return target;
  }

  /// Moves the notebook into [folder] (Saber-style, e.g. `/Scuola`),
  /// keeping its name, or adding " (2)" if taken. Returns the new path.
  static Future<String> move(String path, String folder) async {
    _requireClosed(path);
    final normalized = folder.endsWith('/') && folder.length > 1
        ? folder.substring(0, folder.length - 1)
        : folder;
    if (p.posix.dirname(path) == normalized) return path;
    return _moveFolder(path, normalized, PinLibrary.displayName(path));
  }

  static Future<String> _moveFolder(
    String path,
    String toFolder,
    String name,
  ) async {
    final target = uniqueNotebookFolder(directoryOf(toFolder), name);
    await directoryOf(path).rename(target.path);
    final targetPath = PinLibrary.relativePath(target);
    _replaceInRecents(path, targetPath);
    _announce(FileOperationType.delete, path);
    _announce(FileOperationType.write, targetPath);
    return targetPath;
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
}
