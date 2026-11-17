import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/elements/standard_elements.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/storage/notebook_directory.dart';
import 'package:saber/pin/storage/notebook_saver.dart';

/// A notebook opened through the [NotebookStore]: its model, where it lives
/// on disk, and the saver keeping them in step.
class NotebookSession {
  new _(this.directory, this.notebook, this.saver);

  final NotebookDirectory directory;
  final OpenNotebook notebook;
  final NotebookSaver saver;

  var _users = 0;
}

/// A user of an open notebook (a pane, a search, an export…).
///
/// Every [NotebookStore.open] returns a new handle; call [close] exactly once
/// when done. The notebook stays open while any handle is open.
class NotebookHandle {
  new _(this._store, this._key, this.session);

  final NotebookStore _store;
  final String _key;
  final NotebookSession session;
  var _closed = false;

  OpenNotebook get notebook => session.notebook;

  /// Saves pending changes now (e.g. when the app goes to the background).
  Future<void> flush() => session.saver.flush();

  Future<void> close() {
    if (_closed) return Future.value();
    _closed = true;
    return _store._release(_key);
  }
}

/// Keeps exactly one [OpenNotebook] per notebook folder, however many panes
/// show it, so two panes never hold diverging copies.
class NotebookStore {
  new({this.registry, this.saveDelay = const Duration(seconds: 2)});

  static final log = Logger('NotebookStore');

  /// Element types to read; defaults to [standardElements].
  final ElementRegistry? registry;
  final Duration saveDelay;

  final _sessions = <String, Future<NotebookSession>>{};

  /// Opens the notebook in [root], or joins it if it is already open.
  ///
  /// Throws [NotebookFormatException] if the manifest is missing or corrupt.
  /// A notebook from a newer Pin opens read-only.
  Future<NotebookHandle> open(Directory root) async {
    final key = p.canonicalize(root.path);
    final future = _sessions.putIfAbsent(key, () => _load(key));
    final NotebookSession session;
    try {
      session = await future;
    } catch (_) {
      // Let a later open retry (e.g. after the user repairs the folder).
      if (identical(_sessions[key], future)) _sessions.remove(key);
      rethrow;
    }
    session._users++;
    return NotebookHandle._(this, key, session);
  }

  /// Whether the notebook in [root] is open.
  bool isOpen(Directory root) =>
      _sessions.containsKey(p.canonicalize(root.path));

  Future<NotebookSession> _load(String key) async {
    final directory = NotebookDirectory(Directory(key));
    final manifest = await directory.readManifest();
    for (final problem in manifest.problems()) {
      log.warning('${manifest.id}: $problem');
    }

    final readOnly = manifest.isNewerFormat;
    if (!readOnly) {
      // Leftovers of an interrupted save.
      final deleted = await directory.deleteUnreferencedPageFiles([manifest]);
      if (deleted.isNotEmpty) log.info('Cleaned up $deleted');
    }

    final registry = this.registry ?? standardElements;
    late final NotebookSaver saver;
    final notebook = OpenNotebook(
      outline: NotebookOutline.fromManifest(manifest),
      readOnly: readOnly,
      loadPage: (pageId) {
        final entry = saver.committed.pages[pageId];
        if (entry == null) {
          throw StateError('Page $pageId has no file on disk');
        }
        return directory.readPage(pageId, entry, registry);
      },
    );
    saver = NotebookSaver(
      notebook: notebook,
      directory: directory,
      committed: manifest,
      delay: saveDelay,
    );
    return NotebookSession._(directory, notebook, saver);
  }

  Future<void> _release(String key) async {
    final session = await _sessions[key]!;
    session._users--;
    if (session._users > 0) return;

    // If this save fails, the error reaches the caller and the session stays
    // in memory with its unsaved changes: never drop data we could not write.
    await session.saver.flush();

    // Saving is async: someone may have reopened the notebook meanwhile.
    // They joined this same session, so only tear it down if nobody did.
    if (session._users == 0 && _sessions.containsKey(key)) {
      _sessions.remove(key);
      session.saver.dispose();
      session.notebook.dispose();
    }
  }

  /// Saves every open notebook now.
  Future<void> flushAll() async {
    for (final future in _sessions.values.toList()) {
      await (await future).saver.flush();
    }
  }
}
