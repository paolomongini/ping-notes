import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/readable/notebook_markdown.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/sync/remote_store.dart';
import 'package:ping_notes/pin/sync/sync_state.dart';

/// A copy of each notebook on the server that anyone can read, without the
/// app: `Readable/<folder>/<name>/<name>.md`. It goes one way only: what is
/// changed there is written over.
///
/// `notebooks/<id>/readable.txt` on the server says where the copy is, so
/// that any device can take it away when the notebook has another name.
class ReadableCopy {
  new(this.remote);

  static final log = Logger('ReadableCopy');

  final RemoteStore remote;

  static File _noteIn(Directory notebook) =>
      File(p.join(notebook.path, SyncState.folderName, 'readable.json'));
  static String _pointer(String id) => 'notebooks/$id/readable.txt';

  static String _pathOf(Directory notebook, String folder) => [
    'Readable',
    if (folder.isNotEmpty) folder,
    p.basenameWithoutExtension(notebook.path),
  ].join('/');

  /// What the copy is made from.
  static String _hashOf(NotebookSession session, String path) {
    final json = session.saver.committed.toJson()
      ..remove('revision')
      ..remove('parentRevisionHash')
      ..remove('savedAt');
    return sha256.convert(utf8.encode('$path\n${jsonEncode(json)}')).toString();
  }

  /// Writes the copy of a notebook, if it changed since the last time.
  Future<void> write(NotebookSession session, {required String folder}) async {
    final root = session.directory.root;
    final id = session.notebook.outline.id;
    final path = _pathOf(root, folder);
    final hash = _hashOf(session, path);
    final note = _noteIn(root);
    if (await _hashIn(note) == hash) return;

    final up = '../' * path.split('/').length;
    final text = await notebookMarkdown(
      session.saver.committed,
      readPage: session.peekPage,
      link: (asset) => '${up}notebooks/$id/assets/$asset',
    );
    final before = await _pathThere(id);
    await remote.write('$path/${path.split('/').last}.md', utf8.encode(text));
    if (before != path) {
      await remote.write(_pointer(id), utf8.encode(path));
      if (before != null) await remote.delete(before);
    }
    await note.parent.create(recursive: true);
    await writeFileAtomically(note, utf8.encode(jsonEncode({'hash': hash})));
  }

  /// Takes away the copy of a notebook that was deleted.
  Future<void> delete(String id) async {
    final path = await _pathThere(id);
    if (path == null) return;
    await remote.delete(path);
    await remote.delete(_pointer(id));
  }

  Future<String?> _hashIn(File note) async {
    if (!note.existsSync()) return null;
    try {
      return (jsonDecode(await note.readAsString()) as Json)['hash'] as String?;
    } on Object {
      return null;
    }
  }

  /// Where the copy is now. It is going to be deleted, so it must be one.
  Future<String?> _pathThere(String id) async {
    final found = await remote.read(_pointer(id));
    if (found == null) return null;
    final path = utf8.decode(found.bytes, allowMalformed: true);
    final parts = path.split('/');
    if (parts.length >= 2 &&
        parts.first == 'Readable' &&
        parts.every((part) => part.isNotEmpty && part != '.' && part != '..')) {
      return path;
    }
    log.warning('The pointer to the readable copy of $id is damaged');
    return null;
  }
}
