import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// The notebooks in [root] and its folders, without the hidden ones (deletes
/// in progress, the trash).
Future<List<Directory>> notebooksUnder(Directory root) async {
  final found = <Directory>[];
  if (!root.existsSync()) return found;
  Future<void> visit(Directory dir) async {
    final List<FileSystemEntity> children;
    try {
      // Not following links: a link to a parent folder would loop.
      children = await dir.list(followLinks: false).toList();
    } on FileSystemException {
      return;
    }
    children.sort((a, b) => a.path.compareTo(b.path));
    for (final child in children) {
      if (child is! Directory) continue;
      final name = p.basename(child.path);
      if (name.startsWith('.')) continue;
      if (name.endsWith(NotebookDirectory.extension)) {
        found.add(child);
      } else {
        await visit(child);
      }
    }
  }

  if (root.path.endsWith(NotebookDirectory.extension)) return [root];
  await visit(root);
  return found;
}
