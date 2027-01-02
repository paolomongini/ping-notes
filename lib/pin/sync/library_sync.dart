import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/file_place.dart';
import 'package:ping_notes/pin/storage/library_folder.dart';
import 'package:ping_notes/pin/storage/library_trash.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/sync/deletions.dart';
import 'package:ping_notes/pin/sync/notebook_sync.dart';
import 'package:ping_notes/pin/sync/readable_copy.dart';
import 'package:ping_notes/pin/sync/remote_store.dart';
import 'package:ping_notes/pin/sync/sync_head.dart';
import 'package:ping_notes/pin/sync/sync_state.dart';

/// What happens to one notebook.
enum SyncStep {
  working,

  /// The server has all of it and so has this device.
  same,
  sent,
  received,

  /// Deleted on another device: it is in the trash.
  deleted,

  /// What is there cannot be taken in now.
  waiting,
  failed,
}

/// Keeps the notebooks of the library and those on the server the same:
/// which there are, where they are, and what is in them.
class LibrarySync {
  new({
    required this.library,
    required this.store,
    required this.sync,
    required this.deletions,
    this.onPlaced,
    this.onProgress,
    this.onStep,
    this.onDeletion,
    this.isHeld,
  }) : _readable = ReadableCopy(sync.remote);

  static final log = Logger('LibrarySync');

  final Directory library;
  final NotebookStore store;
  final NotebookSync sync;
  final Deletions deletions;

  /// Called when a notebook arrives ([from] null), goes away ([to] null), or
  /// has another folder or name; the same twice: something in it changed.
  final void Function(Directory? from, Directory? to)? onPlaced;

  /// Called during a pass: how many notebooks are done, of how many.
  final void Function(int done, int total)? onProgress;

  /// Called for a single notebook, with the folder it has or will have.
  final void Function(Directory root, SyncStep step, [Object? error])? onStep;

  /// Called when a deletion made here was told to the server, or turned out
  /// not to be wanted ([done] false).
  final void Function(SyncState state, {required bool done})? onDeletion;

  /// Whether a notebook is to be left alone for now.
  final bool Function(Directory root)? isHeld;

  final ReadableCopy _readable;

  late final _trash = LibraryTrash(library);

  /// What went wrong with single notebooks in the last pass, by folder name.
  final problems = <String, Object>{};

  /// Whether something has to be taken in as soon as nobody is writing.
  var isWaiting = false;

  var _stopped = false;

  /// Ends what is going on as soon as possible, for good.
  void stop() => _stopped = true;

  /// While it is true nothing is exchanged, and what is going on ends as soon
  /// as possible.
  var isPaused = false;

  bool get _mustEnd => _stopped || isPaused;

  // ---- One at a time ----

  final _locks = <String, Future<void>>{};

  /// Those asked to let go of the notebook.
  final _wanted = <String>{};

  String _keyOf(Directory notebook) => p.canonicalize(notebook.path);

  Future<T> _locked<T>(String key, Future<T> Function() action) {
    final run = (_locks[key] ?? Future.value()).then((_) => action());
    final over = run.then<void>((_) {}, onError: (_) {});
    _locks[key] = over;
    over.whenComplete(() {
      if (identical(_locks[key], over)) _locks.remove(key);
    });
    return run;
  }

  /// Completes when no notebook is being exchanged.
  Future<void> get idle => Future.wait(_locks.values.toList());

  /// Runs [action] (a rename, a move, a deletion) while nothing is exchanged
  /// for [notebook]; an exchange going on is interrupted.
  Future<T> hold<T>(Directory notebook, Future<T> Function() action) {
    final key = _keyOf(notebook);
    _wanted.add(key);
    return _locked(key, () {
      _wanted.remove(key);
      return action();
    });
  }

  bool _mustStop(String key) => _mustEnd || _wanted.contains(key);

  // ---- The library ----

  /// How each notebook was when there was nothing more to do.
  final _settled = <String, _Settled>{};

  /// The deleted notebooks still on the server, with their tag.
  final _gone = <String, String>{};

  /// Exchanges everything that changed, here or there. Something wrong with
  /// one notebook goes to [problems]; with the server, it is thrown.
  Future<void> pass() async {
    problems.clear();
    isWaiting = false;
    final there = await sync.ids();
    await _trash.expire(now: sync.now());
    var here = await _scan();

    for (final state in await deletions.read()) {
      if (state.server != sync.server) continue;
      final id = state.head.manifest.id;
      await _alone(id, state.head.manifest.title, null, () async {
        // Taken out of the trash: it is looked at again.
        for (final root in here[id] ?? const <Directory>[]) {
          _settled.remove(_keyOf(root));
        }
        final done = !here.containsKey(id) && await sync.delete(state);
        if (done) await _readable.delete(id);
        await deletions.remove(state);
        onDeletion?.call(state, done: done);
      });
    }

    for (final MapEntry(key: id, value: roots) in here.entries.toList()) {
      if (roots.length > 1) await _separate(id, roots);
    }
    here = await _scan();

    final missing = [
      for (final MapEntry(key: id, value: tag) in there.entries)
        if (!here.containsKey(id) && _gone[id] != tag) id,
    ];
    final total = here.length + missing.length;
    var done = 0;
    onProgress?.call(done, total);
    for (final MapEntry(key: id, value: roots) in here.entries) {
      for (final root in roots.take(1)) {
        await exchange(root, tag: there[id]);
      }
      onProgress?.call(++done, total);
    }

    if (missing.isEmpty) return;
    // Something moved while looking must not seem missing.
    here = await _scan();
    final deletedHere = {
      for (final state in await deletions.read()) state.head.manifest.id,
    };
    for (final id in missing) {
      onProgress?.call(done++, total);
      if (here.containsKey(id) || deletedHere.contains(id)) continue;
      await _alone(id, id, null, () async {
        if (await sync.isDeleted(id)) {
          _gone[id] = there[id]!;
          return;
        }
        Directory? expected;
        final made = await sync.fetch(
          id,
          library,
          isStopped: () => _mustEnd,
          onFound: (head) {
            expected = Directory(
              p.joinAll([
                library.path,
                ...head.folder.split('/'),
                '${safeFolderName(head.manifest.title)}'
                    '${NotebookDirectory.extension}',
              ]),
            );
            onStep?.call(expected!, SyncStep.working);
          },
        );
        if (made == null) return;
        if (expected case final expected?
            when expected.path != made.root.path) {
          // The name was taken.
          onStep?.call(expected, SyncStep.waiting);
        }
        onPlaced?.call(null, made.root);
        onStep?.call(made.root, SyncStep.received);
      });
    }
  }

  /// Exchanges one notebook. [tag]: that of its folder on the server, if it
  /// was just asked; then nothing is done when it is as the last time.
  Future<void> exchange(Directory root, {String? tag}) => _alone(
    p.basename(root.path),
    p.basenameWithoutExtension(root.path),
    root,
    () => _locked(_keyOf(root), () => _exchange(root, tag)),
  );

  Future<void> _exchange(Directory root, String? tag) async {
    final key = _keyOf(root);
    if (!root.existsSync() || (isHeld?.call(root) ?? false)) return;
    if (tag != null && await _isSettled(root, tag)) {
      onStep?.call(root, SyncStep.same);
      return;
    }
    _settled.remove(key);
    onStep?.call(root, SyncStep.working);

    final folder = _folderOf(root);
    final handle = await store.open(root);
    final Exchanged done;
    var readable = false;
    try {
      final session = handle.session;
      if (session.notebook.readOnly) {
        onStep?.call(root, SyncStep.failed, NewerRemoteException());
        return;
      }
      done = await sync.exchange(
        session,
        folder: folder,
        canApply: () => !session.isBusy,
        isStopped: () => _mustStop(key),
      );
      if (!done.deleted && !done.waiting && !done.sent && !done.received) {
        await sync.clean(root, session.notebook.outline.id);
      }
      // Written by who changed it, when nobody has it open.
      if (!done.deleted && !done.waiting && session.users == 1) {
        final state = await SyncState.read(root);
        if (state != null && state.head.device == sync.device) {
          await _readable.write(session, folder: done.folder);
        }
        readable = true;
      }
    } finally {
      await handle.close();
    }
    if (done.waiting) {
      isWaiting = true;
      onStep?.call(root, SyncStep.waiting);
      return;
    }
    if (done.deleted) return _toTrash(root);
    if (done.received) onPlaced?.call(root, root);

    final placed = await _place(root);
    onStep?.call(
      placed ?? root,
      done.received
          ? SyncStep.received
          : done.sent
          ? SyncStep.sent
          : SyncStep.same,
    );
    if (placed == null || done.sent || tag == null) return;
    final state = await SyncState.read(placed);
    if (state == null) return;
    final stat = NotebookDirectory(placed).manifestFile.statSync();
    final manifest = await NotebookDirectory(placed).readManifest();
    // Something else may have been written or refused meanwhile.
    if (!sameContent(manifest, state.head.manifest)) return;
    await state.copyWith(seen: tag).write(placed);
    _settled[_keyOf(placed)] = (
      tag: tag,
      modified: stat.modified,
      size: stat.size,
      readable: readable,
    );
  }

  Future<bool> _isSettled(Directory root, String tag) async {
    final key = _keyOf(root);
    final file = NotebookDirectory(root).manifestFile;
    final stat = file.statSync();
    final known = _settled[key];
    if (known != null) {
      return known.tag == tag &&
          known.modified == stat.modified &&
          known.size == stat.size &&
          (known.readable || store.isOpen(root));
    }
    // The first time since the app started.
    try {
      final state = await SyncState.read(root);
      if (state == null ||
          state.server != sync.server ||
          state.seen != tag ||
          state.folderHere != _folderOf(root) ||
          state.head.folder != state.folderHere ||
          state.restored ||
          state.head.deleted) {
        return false;
      }
      final manifest = await NotebookDirectory(root).readManifest();
      if (!sameContent(manifest, state.head.manifest)) return false;
      _settled[key] = (
        tag: tag,
        modified: stat.modified,
        size: stat.size,
        readable: true,
      );
      return true;
    } on Object {
      return false;
    }
  }

  /// Runs [action]: what goes wrong with one notebook must not stop the
  /// others, unless it would happen to them all.
  Future<void> _alone(
    String id,
    String name,
    Directory? root,
    Future<void> Function() action,
  ) async {
    if (_mustEnd) throw SyncStoppedException();
    try {
      await action();
    } on SyncStoppedException {
      if (_mustEnd) rethrow;
    } on Object catch (e, st) {
      final onlyThis =
          e is RemoteDamagedException ||
          e is NewerRemoteException ||
          e is RemoteChangedException ||
          e is NotebookFormatException ||
          e is PageUnreadableException ||
          e is FileSystemException ||
          e is FormatException ||
          e is StateError;
      if (!onlyThis) rethrow;
      log.warning('Cannot sync $id', e, st);
      problems[name] = e;
      if (root != null) onStep?.call(root, SyncStep.failed, e);
    }
  }

  // ---- Folders ----

  String _folderOf(Directory root) {
    final folder = p.relative(root.parent.path, from: library.path);
    return folder == '.' ? '' : p.split(folder).join('/');
  }

  /// The notebooks here by id. Those that cannot be read are left out.
  Future<Map<String, List<Directory>>> _scan() async {
    final found = <String, List<Directory>>{};
    for (final root in await notebooksUnder(library)) {
      try {
        final manifest = await NotebookDirectory(root).readManifest();
        (found[manifest.id] ??= []).add(root);
      } on NotebookFormatException catch (e) {
        problems[p.basenameWithoutExtension(root.path)] = e;
        onStep?.call(root, SyncStep.failed, e);
        log.warning('Cannot read ${root.path}', e);
      }
    }
    return found;
  }

  static bool _isNamed(Directory root, String title) {
    final name = p.basenameWithoutExtension(root.path);
    final wanted = safeFolderName(title);
    return name == wanted ||
        name.startsWith('$wanted (') &&
            RegExp(r'^\d+\)$').hasMatch(name.substring(wanted.length + 2));
  }

  /// A folder copied by hand has the id of the original: the copy becomes a
  /// notebook of its own.
  Future<void> _separate(String id, List<Directory> roots) async {
    final titles = <String, String>{};
    for (final root in roots) {
      titles[root.path] = (await NotebookDirectory(root).readManifest()).title;
    }
    // The original has the name of its title; an open one is not touched.
    int order(Directory root) =>
        (store.isOpen(root) ? 0 : 4) +
        (p.basenameWithoutExtension(root.path) ==
                safeFolderName(titles[root.path]!)
            ? 0
            : 2);
    final sorted = [...roots]
      ..sort((a, b) {
        final byOrder = order(a).compareTo(order(b));
        if (byOrder != 0) return byOrder;
        final byLength = a.path.length.compareTo(b.path.length);
        return byLength != 0 ? byLength : a.path.compareTo(b.path);
      });
    for (final root in sorted.skip(1)) {
      await _alone(id, p.basenameWithoutExtension(root.path), root, () {
        return _locked(_keyOf(root), () async {
          if (store.isOpen(root)) return;
          final directory = NotebookDirectory(root);
          final manifest = await directory.readManifest();
          if (manifest.id != id || manifest.isNewerFormat) return;
          // First what ties it to the original: without it nothing is lost.
          final local = Directory(p.join(root.path, SyncState.folderName));
          // But not what ties it to its own `.ping` file.
          final place = p.basename(FilePlace.fileIn(root).path);
          if (local.existsSync()) {
            for (final each in local.listSync(followLinks: false)) {
              if (p.basename(each.path) == place) continue;
              await each.delete(recursive: true);
            }
          }
          await directory.commit(
            manifest.copyWith(
              id: PinId.notebook(),
              title: p.basenameWithoutExtension(root.path),
            ),
            previous: manifest,
          );
          log.info('${root.path} was a copy: it has its own id now');
        });
      });
    }
  }

  /// Puts a notebook where another device moved it, with the name it gave.
  /// Returns where it is; null if it has to wait because it is open.
  Future<Directory?> _place(Directory root) async {
    final SyncState? state;
    final Manifest manifest;
    try {
      state = await SyncState.read(root);
      manifest = await NotebookDirectory(root).readManifest();
    } on Object catch (e) {
      log.warning('Cannot place ${root.path}', e);
      return null;
    }
    if (state == null) return root;
    final here = _folderOf(root);
    final folder = here == state.folderHere ? state.head.folder : here;
    final renamed =
        manifest.title != state.title && !_isNamed(root, manifest.title);
    if (folder == here && !renamed) {
      if (here != state.folderHere || manifest.title != state.title) {
        await state
            .copyWith(folderHere: here, title: manifest.title)
            .write(root);
      }
      return root;
    }
    final parent = Directory(p.joinAll([library.path, ...folder.split('/')]));
    await parent.create(recursive: true);
    final target = uniqueNotebookFolder(
      parent,
      renamed ? manifest.title : p.basenameWithoutExtension(root.path),
    );
    if (store.isOpen(root)) return null;
    root.renameSync(target.path);
    _settled.remove(_keyOf(root));
    onPlaced?.call(root, target);
    await state
        .copyWith(folderHere: folder, title: manifest.title)
        .write(target);
    return target;
  }

  /// For a notebook deleted on another device.
  Future<void> _toTrash(Directory root) async {
    // Still looked at: the next time, or it comes back if it is written.
    bool isFree() => !store.isOpen(root);
    if (!isFree()) return;
    if (!await _trash.put(root, now: sync.now(), isFree: isFree)) return;
    _settled.remove(_keyOf(root));
    onPlaced?.call(root, null);
    onStep?.call(root, SyncStep.deleted);
  }
}

typedef _Settled = ({String tag, DateTime modified, int size, bool readable});
