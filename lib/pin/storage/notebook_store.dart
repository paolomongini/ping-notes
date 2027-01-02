import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/history/notebook_history.dart';
import 'package:ping_notes/pin/merge/versions_beside.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/manifest_repair.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_saver.dart';

/// A notebook opened through the [NotebookStore]: its model, where it lives
/// on disk, and the saver keeping them in step.
class NotebookSession {
  new _(this.directory, this.notebook, this.saver, this._registry);

  final NotebookDirectory directory;
  final OpenNotebook notebook;
  final NotebookSaver saver;
  final ElementRegistry _registry;

  /// The versions of the pages in doubt, shared by the panes.
  late final versions = VersionsBeside(notebook, directory);

  /// A page for reading only (search, export): the model's copy if loaded
  /// (it may hold unsaved changes), otherwise read from disk without
  /// keeping it in memory, so reading a whole notebook does not load it.
  Future<PageData> peekPage(String pageId) async {
    final loaded = notebook.loadedPage(pageId);
    if (loaded != null) return loaded;
    final entry = saver.committed.pages[pageId];
    if (entry == null) throw StateError('Page $pageId has no file on disk');
    return directory.readPage(pageId, entry, _registry);
  }

  /// A page as it is in one of its files.
  Future<PageData> readPageFile(String pageId, String file) =>
      directory.readPage(pageId, PageEntry(file: file), _registry);

  /// Each says whether something is being done on the notebook that must not
  /// be disturbed: a pen down, a text being written.
  final busyChecks = <bool Function()>{};
  bool get isBusy => busyChecks.any((check) => check());

  /// How many have it open.
  int get users => _users;
  var _users = 0;

  /// Incremented by every release that brings [_users] to zero. Only the
  /// latest such release may tear the session down.
  var _releases = 0;
}

/// A user of an open notebook (a pane, a search, an export…).
///
/// Every [NotebookStore.open] returns a new handle; call [close] exactly once
/// when done. The notebook stays open while any handle is open.
class NotebookHandle {
  new _(this.session, this._release);

  final Future<void> Function() _release;
  final NotebookSession session;
  var _closed = false;

  OpenNotebook get notebook => session.notebook;

  /// Saves pending changes now (e.g. when the app goes to the background).
  Future<void> flush() => session.saver.flush();

  Future<void> close() {
    if (_closed) return Future.value();
    _closed = true;
    return _release();
  }
}

/// Keeps exactly one [OpenNotebook] per notebook folder, however many panes
/// show it, so two panes never hold diverging copies.
class NotebookStore {
  new({
    this.registry,
    this.saveDelay = const Duration(seconds: 2),
    this.now = DateTime.now,
  });

  static final log = Logger('NotebookStore');

  /// Element types to read; defaults to [standardElements].
  final ElementRegistry? registry;
  final Duration saveDelay;

  /// The clock, for tests.
  final DateTime Function() now;

  /// Called with the folder of a notebook after every save of something
  /// written here.
  void Function(Directory root)? onSaved;

  /// Called when nobody has the notebook in that folder open any more, and all
  /// of it is saved.
  final onClosed = <void Function(Directory root)>[];

  final _sessions = <String, Future<NotebookSession>>{};

  /// Opens the notebook in [root], or joins it if it is already open.
  ///
  /// Throws [NotebookFormatException] if the manifest is missing or corrupt.
  /// A notebook from a newer Pin opens read-only.
  Future<NotebookHandle> open(Directory root) async {
    final key = p.canonicalize(root.path);
    final future = _sessions.putIfAbsent(key, () => _load(root));
    final NotebookSession session;
    try {
      session = await future;
    } catch (_) {
      // Let a later open retry (e.g. after the user repairs the folder).
      if (identical(_sessions[key], future)) _sessions.remove(key);
      rethrow;
    }
    session._users++;
    return NotebookHandle._(session, () => _release(key));
  }

  /// Opens the notebook in [root] as it was at [point], read-only. The
  /// present stays open too, as long as the handle.
  Future<NotebookHandle> openPast(Directory root, HistoryPoint point) =>
      _openReadOnly(root, (present) => present.directory.history.read(point));

  Future<NotebookHandle> _openReadOnly(
    Directory root,
    Future<Manifest> Function(NotebookSession present) read,
  ) async {
    final present = await open(root);
    final directory = present.session.directory;
    final history = directory.history..viewers += 1;
    try {
      // A cleanup already going on may be deleting this very point.
      await present.session.saver.idle;
      final (manifest, _) = repairManifest(await read(present.session));
      final past = _session(directory, manifest, readOnly: true);
      return NotebookHandle._(past, () async {
        history.viewers--;
        await present.close();
        past.saver.dispose();
        past.notebook.dispose();
      });
    } catch (_) {
      history.viewers--;
      await present.close();
      rethrow;
    }
  }

  /// The session of the notebook in [root] if it is open (or opening),
  /// without opening it or counting as a user.
  Future<NotebookSession?> sessionIfOpen(Directory root) async {
    final future = _sessions[p.canonicalize(root.path)];
    if (future == null) return null;
    try {
      return await future;
    } on Object {
      return null;
    }
  }

  /// Whether the notebook in [root] is open.
  bool isOpen(Directory root) =>
      _sessions.containsKey(p.canonicalize(root.path));

  Future<NotebookSession> _load(Directory root) async {
    // As it is written, and not as the key: on Windows that is in small
    // letters, and files are named after the folder.
    final directory = NotebookDirectory(
      Directory(p.normalize(p.absolute(root.path))),
    );
    final original = await directory.readManifest();
    final readOnly = original.isNewerFormat;

    // Repair before anything else: the cleanup deletes page files the
    // manifest does not reference, so pages in no chapter must be recovered
    // into one first.
    final (manifest, repairs) = repairManifest(original);
    for (final repair in repairs) {
      log.warning('${manifest.id}: $repair');
    }
    if (!readOnly) {
      if (repairs.isNotEmpty) {
        await directory.commit(manifest, previous: original);
      }
      // Leftovers of an interrupted save.
      final deleted = await directory.deleteTemporaryFiles();
      if (deleted.isNotEmpty) log.info('Cleaned up $deleted');
    }
    final session = _session(directory, manifest, readOnly: readOnly);
    // Nobody waits for it: with a long history it takes a moment.
    unawaited(session.saver.tidy());
    return session;
  }

  /// [manifest] of the notebook in [directory], in memory.
  NotebookSession _session(
    NotebookDirectory directory,
    Manifest manifest, {
    required bool readOnly,
  }) {
    final registry = this.registry ?? standardElements;
    late final NotebookSaver saver;
    final notebook = OpenNotebook(
      outline: NotebookOutline.fromManifest(manifest),
      readOnly: readOnly,
      knownPageSizes: {
        for (final MapEntry(:key, :value) in manifest.pages.entries)
          if (value.size != null) key: value.size!,
      },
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
      registry: registry,
      delay: saveDelay,
      now: now,
      onSaved: () => onSaved?.call(directory.root),
    );
    return NotebookSession._(directory, notebook, saver, registry);
  }

  Future<void> _release(String key) async {
    final session = await _sessions[key]!;
    session._users--;
    if (session._users > 0) return;
    final release = ++session._releases;

    // If this save fails, the error reaches the caller and the session stays
    // in memory with its unsaved changes: never drop data we could not write.
    await session.saver.flush();

    // While saving, someone may have reopened the notebook (they joined this
    // session) and maybe closed it again, queueing a later save. Only the
    // latest release tears down, and only once everything is on disk.
    if (session._users == 0 &&
        release == session._releases &&
        !session.notebook.hasUnsavedChanges &&
        _sessions.containsKey(key)) {
      _sessions.remove(key);
      session.saver.dispose();
      session.notebook.dispose();
      for (final each in onClosed.toList()) {
        each(session.directory.root);
      }
    }
  }

  /// Saves every open notebook now. Every notebook is attempted even if
  /// some fail; then the first error is rethrown.
  Future<void> flushAll() async {
    final errors = <(Object, StackTrace)>[];
    for (final future in _sessions.values.toList()) {
      try {
        await (await future).saver.flush();
      } catch (e, st) {
        errors.add((e, st));
      }
    }
    if (errors.isNotEmpty) {
      Error.throwWithStackTrace(errors.first.$1, errors.first.$2);
    }
  }
}
