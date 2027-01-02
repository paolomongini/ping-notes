import 'dart:io';
import 'dart:math';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/merge/notebook_merge.dart';
import 'package:ping_notes/pin/merge/three_way.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/sync/remote_store.dart';
import 'package:ping_notes/pin/sync/sync_head.dart';
import 'package:ping_notes/pin/sync/sync_state.dart';

/// The notebook on the server was written by a newer Ping: it is left alone.
class NewerRemoteException implements Exception {
  @override
  String toString() => 'NewerRemoteException: update Ping to sync this one';
}

/// A file that the server should have is missing or damaged.
class RemoteDamagedException implements Exception {
  new(this.path);
  final String path;
  @override
  String toString() => 'RemoteDamagedException: $path';
}

/// What an exchange did. [folder] is where the notebook goes in the library.
typedef Exchanged = ({bool sent, bool received, String folder});

/// Keeps a notebook the same here and on the server.
///
/// ```text
/// notebooks/<id>/head.json               the only file ever replaced
/// notebooks/<id>/pages/<page file>.gz
/// notebooks/<id>/assets/<asset>
/// ```
///
/// Everything a head names is there before it, here and on the server, so
/// stopping at any moment leaves both with a whole notebook.
///
/// The server is not trusted to refuse one of two heads sent at the same
/// moment: see [SyncHead.parents].
class NotebookSync {
  new({
    required this.remote,
    required this.server,
    required this.device,
    this.now = DateTime.now,
    this.retryDelay = const Duration(milliseconds: 300),
  });

  static final log = Logger('NotebookSync');

  final RemoteStore remote;

  /// The account, to tell it from another one.
  final String server;

  /// The name of this device, shown where two versions are compared.
  final String device;
  final DateTime Function() now;
  final Duration retryDelay;

  /// Transfers at the same time.
  static const _parallel = 4;

  /// Times to start again because somebody else was faster.
  static const _attempts = 5;

  static String _folder(String id) => 'notebooks/$id';
  static String _head(String id) => '${_folder(id)}/head.json';
  static String _page(String id, String file) =>
      '${_folder(id)}/pages/$file.gz';
  static String _asset(String id, String file) => '${_folder(id)}/assets/$file';

  /// Sends what changed here and takes in what changed there.
  ///
  /// [folder] is where the notebook is in the library. Nothing is taken in
  /// while [canApply] says no (a pen is down): then it throws nothing, and
  /// the next exchange does it.
  Future<Exchanged> exchange(
    NotebookSession session, {
    String folder = '',
    bool Function()? canApply,
  }) async {
    final root = session.directory.root;
    final id = session.notebook.outline.id;
    if (!SyncHead.isSafeName(id)) throw FormatException('Bad notebook id', id);
    var sent = false, received = false;
    if (session.notebook.readOnly) {
      return (sent: false, received: false, folder: folder);
    }

    for (var attempt = 0; attempt < _attempts; attempt++) {
      await session.saver.flush();
      var state = await _stateOf(root);
      final found = await remote.read(_head(id));

      if (found != null && found.tag != state?.tag) {
        final theirs = _decode(id, found.bytes);
        final ours = session.saver.committed;
        final base = state?.baseFor(theirs);
        if (state != null && base != state.head) {
          log.info('What this device sent of $id was replaced: merged again');
        }
        if (!sameContent(ours, theirs.manifest)) {
          final taken = await _receive(
            session,
            theirs,
            base?.manifest,
            canApply,
          );
          if (!taken) {
            if (canApply?.call() ?? true) continue; // Written meanwhile.
            return (sent: sent, received: received, folder: folder);
          }
          received = true;
        }
        // Moved by both: as the server says.
        folder = threeWay(
          base?.folder,
          folder,
          theirs.folder,
          onBoth: () => theirs.folder,
        )!;
        state = SyncState(
          server: server,
          tag: found.tag,
          head: theirs,
          before: base,
        );
        await state.write(root);
      }

      final ours = session.saver.committed;
      if (found != null &&
          state != null &&
          state.head.folder == folder &&
          sameContent(ours, state.head.manifest)) {
        return (sent: sent, received: received, folder: folder);
      }
      try {
        final head = SyncHead.after(
          found == null ? null : state?.head,
          manifest: ours,
          device: device,
          time: now().toUtc(),
          folder: folder,
        );
        final tag = await _send(session.directory, head, tag: found?.tag);
        sent = true;
        await SyncState(
          server: server,
          tag: tag,
          head: head,
          before: found == null ? null : state?.head,
        ).write(root);
        return (sent: sent, received: received, folder: folder);
      } on RemoteChangedException {
        log.fine('$id changed while sending');
        // Two that try again together would meet again.
        await Future<void>.delayed(retryDelay * (1 + Random().nextDouble()));
      }
    }
    throw RemoteChangedException(_head(id));
  }

  /// Makes here the notebook [id] of the server, in a folder inside
  /// [library]. Null if it is not there.
  Future<NotebookDirectory?> fetch(String id, Directory library) async {
    if (!SyncHead.isSafeName(id)) throw FormatException('Bad notebook id', id);
    final found = await remote.read(_head(id));
    if (found == null) return null;
    final head = _decode(id, found.bytes);
    final parent = Directory(
      p.joinAll([library.path, ...head.folder.split('/')]),
    );
    await parent.create(recursive: true);
    // Seen in the library only when it is whole.
    final temp = Directory(
      p.join(parent.path, '.${PinId.generate('new')}$tempFileSuffix'),
    );
    try {
      final staging = await NotebookDirectory.prepare(temp);
      await _download(staging, head.manifest);
      await staging.commit(head.manifest);
      await SyncState(server: server, tag: found.tag, head: head).write(temp);
      final target = uniqueNotebookFolder(parent, head.manifest.title);
      await temp.rename(target.path);
      return NotebookDirectory(target);
    } catch (_) {
      if (temp.existsSync()) await temp.delete(recursive: true);
      rethrow;
    }
  }

  /// The ids of the notebooks on the server.
  Future<Set<String>> ids() async =>
      (await remote.list('notebooks')).where(SyncHead.isSafeName).toSet();

  static SyncHead _decode(String id, List<int> bytes) {
    final SyncHead head;
    try {
      head = SyncHead.decode(bytes);
    } on FormatException catch (e) {
      log.warning('The head of $id cannot be read', e);
      throw RemoteDamagedException(_head(id));
    }
    if (head.manifest.id != id) throw RemoteDamagedException(_head(id));
    if (head.manifest.isNewerFormat) throw NewerRemoteException();
    return head;
  }

  /// Without it a merge deletes nothing, so a damaged one is as none.
  Future<SyncState?> _stateOf(Directory root) async {
    try {
      final state = await SyncState.read(root);
      return state?.server == server ? state : null;
    } on Object catch (e) {
      log.warning('The sync state of ${root.path} cannot be read', e);
      return null;
    }
  }

  // ---- Receiving ----

  /// Whether [theirs] was taken in: not if something was written meanwhile.
  Future<bool> _receive(
    NotebookSession session,
    SyncHead theirs,
    Manifest? base,
    bool Function()? canApply,
  ) async {
    final directory = session.directory;
    final arriving = directory.history.arriving;
    final files = theirs.manifest.pageFiles;
    arriving.addAll(files);
    try {
      await _download(directory, theirs.manifest);
      return await session.saver.takeIn((ours) async {
        if (base != null && sameContent(ours, base)) return theirs.manifest;
        final merged = await mergeNotebooks(
          base: base,
          ours: ours,
          theirs: theirs.manifest,
          oursFrom: (device: device, time: ours.savedAt ?? now().toUtc()),
          theirsFrom: (device: theirs.device, time: theirs.time),
          now: now().toUtc(),
          readPage: (id, file) => session.readPageFile(id, file),
        );
        for (final page in merged.pages) {
          await directory.writePage(page);
        }
        return merged.manifest;
      }, canApply: canApply);
    } finally {
      arriving.removeAll(files);
    }
  }

  /// Puts in [directory] the pages [manifest] names and their assets.
  Future<void> _download(NotebookDirectory directory, Manifest manifest) async {
    final id = manifest.id;
    final assets = <String>{};
    await _each(manifest.pageFiles, (file) async {
      final target = directory.pageFile(file);
      final List<int> bytes;
      if (target.existsSync()) {
        bytes = await target.readAsBytes();
      } else if (directory.history.hasPageFile(file)) {
        bytes = await directory.history.readPageFile(file);
        await writeFileAtomically(target, bytes);
      } else {
        bytes = await _get(_page(id, file), file, gzip.decode);
        await writeFileAtomically(target, bytes);
      }
      try {
        assets.addAll(assetsIn(bytes));
      } on FormatException {
        // Damaged here since before: that page shows it.
      }
    });
    await _each(assets, (asset) async {
      final target = directory.assetFile(asset);
      if (target.existsSync()) return;
      await writeFileAtomically(
        target,
        await _get(_asset(id, asset), asset, (bytes) => bytes),
      );
    });
  }

  Future<List<int>> _get(
    String path,
    String name,
    List<int> Function(List<int> bytes) open,
  ) async {
    final found = await remote.read(path);
    try {
      if (found != null) {
        final bytes = open(found.bytes);
        if (matchesName(name, bytes)) return bytes;
      }
    } on FormatException {
      // Not even compressed.
    }
    throw RemoteDamagedException(path);
  }

  // ---- Sending ----

  Future<String> _send(
    NotebookDirectory directory,
    SyncHead head, {
    required String? tag,
  }) async {
    final manifest = head.manifest, id = manifest.id;
    // Also what an interrupted exchange has sent, and what the server lost.
    final there = await remote.list('${_folder(id)}/pages');
    final assetsThere = await remote.list('${_folder(id)}/assets');
    final assets = <String>{};
    await _each(manifest.pageFiles, (file) async {
      final source = directory.pageFile(file);
      if (!source.existsSync()) {
        if (there.contains('$file.gz')) return;
        // The others could not read a head that names it.
        throw FileSystemException('A page is missing', source.path);
      }
      final bytes = await source.readAsBytes();
      try {
        assets.addAll(assetsIn(bytes));
      } on FormatException {
        // Damaged: checked just below.
      }
      if (there.contains('$file.gz')) return;
      if (!matchesName(file, bytes)) {
        throw FileSystemException('A page is damaged', source.path);
      }
      await remote.write(_page(id, file), gzip.encode(bytes));
    });
    await _each(assets, (asset) async {
      if (assetsThere.contains(asset)) return;
      final source = directory.assetFile(asset);
      if (!source.existsSync()) {
        throw FileSystemException('A file is missing', source.path);
      }
      await remote.write(_asset(id, asset), await source.readAsBytes());
    });
    return remote.replace(_head(id), head.encode(), tag: tag);
  }

  /// Runs [action] on each, a few at a time. After an error no more start,
  /// and it waits for those going on.
  static Future<void> _each(
    Iterable<String> all,
    Future<void> Function(String each) action,
  ) async {
    final left = all.iterator;
    var failed = false;
    Future<void> work() async {
      while (!failed && left.moveNext()) {
        try {
          await action(left.current);
        } catch (_) {
          failed = true;
          rethrow;
        }
      }
    }

    await Future.wait([for (var i = 0; i < _parallel; i++) work()]);
  }
}
