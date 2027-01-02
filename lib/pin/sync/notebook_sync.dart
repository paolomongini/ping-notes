import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/merge/notebook_merge.dart';
import 'package:ping_notes/pin/merge/three_way.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/library_trash.dart';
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

/// The exchange was asked to stop.
class SyncStoppedException implements Exception;

/// What an exchange did. [folder] is where the notebook goes in the library;
/// [deleted]: another device deleted it, and nothing was written here since;
/// [waiting]: something is there that could not be taken in now.
typedef Exchanged = ({
  bool sent,
  bool received,
  bool deleted,
  bool waiting,
  String folder,
});

/// Keeps a notebook the same here and on the server.
///
/// ```text
/// notebooks/<id>/head.json               the only file ever replaced
/// notebooks/<id>/pages/<page file>.gz
/// notebooks/<id>/assets/<asset>
/// notebooks/<id>/readable.txt            see [ReadableCopy]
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

  /// From this size on, a file is checked without stopping the screen.
  static const _big = 1 << 20;

  /// Times to start again because somebody else was faster.
  static const _attempts = 5;

  static const root = 'notebooks';
  static String _folder(String id) => '$root/$id';
  static String _head(String id) => '${_folder(id)}/head.json';
  static String _page(String id, String file) =>
      '${_folder(id)}/pages/$file.gz';
  static String _asset(String id, String file) => '${_folder(id)}/assets/$file';

  /// Sends what changed here and takes in what changed there.
  ///
  /// [folder] is where the notebook is in the library. Nothing is taken in
  /// while [canApply] says no (a pen is down): then it throws nothing, and
  /// the next exchange does it. When [isStopped] says yes it throws
  /// [SyncStoppedException] as soon as it can.
  Future<Exchanged> exchange(
    NotebookSession session, {
    String folder = '',
    bool Function()? canApply,
    bool Function()? isStopped,
  }) async {
    final here = folder;
    final root = session.directory.root;
    final id = session.notebook.outline.id;
    if (!SyncHead.isSafeName(id)) throw FormatException('Bad notebook id', id);
    var received = false;
    Exchanged result(
      String folder, {
      bool sent = false,
      bool deleted = false,
      bool waiting = false,
    }) => (
      sent: sent,
      received: received,
      deleted: deleted,
      waiting: waiting,
      folder: folder,
    );
    if (session.notebook.readOnly) return result(folder);
    void checkStopped() {
      if (isStopped?.call() ?? false) throw SyncStoppedException();
    }

    for (var attempt = 0; attempt < _attempts; attempt++) {
      checkStopped();
      await session.saver.flush();
      var state = await _stateOf(root);
      // Not moved by who is here: it goes, or is going, where the head says.
      folder = state != null && state.folderHere == here
          ? state.head.folder
          : here;
      final title = state?.title ?? session.saver.committed.title;
      final found = await remote.read(_head(id));

      if (found != null && found.tag != state?.tag) {
        final theirs = _decode(id, found.bytes);
        final ours = session.saver.committed;
        final base = state?.baseFor(theirs);
        if (state != null && base != state.head) {
          log.info('What this device sent of $id was replaced: merged again');
        }
        if (theirs.deleted &&
            !(state?.restored ?? false) &&
            base != null &&
            folder == base.folder &&
            sameContent(ours, base.manifest)) {
          return result(folder, deleted: true);
        }
        if (!sameContent(ours, theirs.manifest)) {
          final taken = await _receive(
            session,
            theirs,
            base?.manifest,
            canApply,
            checkStopped,
          );
          if (!taken) {
            if (canApply?.call() ?? true) continue; // Written meanwhile.
            return result(folder, waiting: true);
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
          folderHere: here,
          title: title,
        );
        await state.write(root);
      }

      final ours = session.saver.committed;
      if (found != null &&
          state != null &&
          !state.head.deleted &&
          state.head.folder == folder &&
          sameContent(ours, state.head.manifest)) {
        if (state.restored) await state.copyWith(restored: false).write(root);
        return result(folder);
      }
      try {
        final head = SyncHead.after(
          found == null ? null : state?.head,
          manifest: ours,
          device: device,
          time: now().toUtc(),
          folder: folder,
        );
        final tag = await _send(
          session.directory,
          head,
          tag: found?.tag,
          before: found == null ? null : state?.head,
          checkStopped: checkStopped,
        );
        await SyncState(
          server: server,
          tag: tag,
          head: head,
          before: found == null ? null : state?.head,
          folderHere: here,
          title: title,
        ).write(root);
        return result(folder, sent: true);
      } on RemoteChangedException {
        log.fine('$id changed while sending');
        // Two that try again together would meet again.
        await Future<void>.delayed(retryDelay * (1 + Random().nextDouble()));
      }
    }
    throw RemoteChangedException(_head(id));
  }

  /// Tells the other devices that the notebook was deleted here, when it was
  /// as [known] says. Returns false if somebody changed it since: then it
  /// stays, because a change is worth more than a deletion.
  Future<bool> delete(SyncState known) async {
    final id = known.head.manifest.id;
    for (var attempt = 0; attempt < _attempts; attempt++) {
      final found = await remote.read(_head(id));
      if (found == null) return true;
      final theirs = _decode(id, found.bytes);
      if (theirs.deleted) return true;
      if (theirs.id != known.head.id) return false;
      final head = SyncHead.after(
        theirs,
        manifest: theirs.manifest,
        device: device,
        time: now().toUtc(),
        folder: theirs.folder,
        deleted: true,
      );
      try {
        await remote.replace(_head(id), head.encode(), tag: found.tag);
        return true;
      } on RemoteChangedException {
        await Future<void>.delayed(retryDelay * (1 + Random().nextDouble()));
      }
    }
    throw RemoteChangedException(_head(id));
  }

  /// How long what was deleted stays on the server and in the trash.
  static const trashTime = LibraryTrash.keptFor;

  /// Whether the notebook [id] is deleted on the server, where it goes away
  /// for good after [trashTime].
  Future<bool> isDeleted(String id) async {
    final found = await remote.read(_head(id));
    if (found == null) return true;
    final head = _decode(id, found.bytes);
    if (!head.deleted) return false;
    if (now().toUtc().difference(head.time) > trashTime) {
      await remote.delete(_folder(id));
    }
    return true;
  }

  /// Makes here the notebook [id] of the server, in a folder inside
  /// [library]. Null if it is not there, or deleted. [onFound] is called before
  /// its pages are fetched.
  Future<NotebookDirectory?> fetch(
    String id,
    Directory library, {
    bool Function()? isStopped,
    void Function(SyncHead head)? onFound,
  }) async {
    if (!SyncHead.isSafeName(id)) throw FormatException('Bad notebook id', id);
    final found = await remote.read(_head(id));
    if (found == null) return null;
    final head = _decode(id, found.bytes);
    if (head.deleted) return null;
    onFound?.call(head);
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
      await _download(staging, head.manifest, () {
        if (isStopped?.call() ?? false) throw SyncStoppedException();
      });
      await staging.commit(head.manifest);
      await SyncState(
        server: server,
        tag: found.tag,
        head: head,
        folderHere: head.folder,
        title: head.manifest.title,
      ).write(temp);
      final target = uniqueNotebookFolder(parent, head.manifest.title);
      await temp.rename(target.path);
      return NotebookDirectory(target);
    } catch (_) {
      if (temp.existsSync()) await temp.delete(recursive: true);
      rethrow;
    }
  }

  /// The ids of the notebooks on the server, also deleted ones, each with a
  /// tag that changes when the notebook does.
  Future<Map<String, String>> ids() async => {
    for (final MapEntry(:key, :value) in (await remote.list(root)).entries)
      if (SyncHead.isSafeName(key)) key: value,
  };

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
    void Function() checkStopped,
  ) async {
    final directory = session.directory;
    final arriving = directory.history.arriving;
    final files = theirs.manifest.pageFiles;
    arriving.addAll(files);
    try {
      await _download(directory, theirs.manifest, checkStopped);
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
  Future<void> _download(
    NotebookDirectory directory,
    Manifest manifest,
    void Function() checkStopped,
  ) async {
    final id = manifest.id;
    final assets = <String>{};
    await _each(manifest.pageFiles, (file) async {
      checkStopped();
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
      checkStopped();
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
        final matches = bytes.length > _big
            ? await Isolate.run(() => matchesName(name, bytes))
            : matchesName(name, bytes);
        if (matches) return bytes;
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
    required SyncHead? before,
    required void Function() checkStopped,
  }) async {
    final manifest = head.manifest, id = manifest.id;
    // Also what an interrupted exchange has sent, and what the server lost.
    final there = await remote.list('${_folder(id)}/pages');
    final assetsThere = await remote.list('${_folder(id)}/assets');
    final assets = <String>{};
    Future<void> sendPage(String file) async {
      checkStopped();
      final source = directory.pageFile(file);
      if (!source.existsSync()) {
        if (there.containsKey('$file.gz')) return;
        // The others could not read a head that names it.
        throw FileSystemException('A page is missing', source.path);
      }
      final bytes = await source.readAsBytes();
      try {
        assets.addAll(assetsIn(bytes));
      } on FormatException {
        // Damaged: checked just below.
      }
      if (there.containsKey('$file.gz')) return;
      if (!matchesName(file, bytes)) {
        throw FileSystemException('A page is damaged', source.path);
      }
      await remote.write(_page(id, file), gzip.encode(bytes));
    }

    await _each(manifest.pageFiles, sendPage);
    await _each(assets, (asset) async {
      checkStopped();
      if (assetsThere.containsKey(asset)) return;
      final source = directory.assetFile(asset);
      if (!source.existsSync()) {
        throw FileSystemException('A file is missing', source.path);
      }
      await remote.write(_asset(id, asset), await source.readAsBytes());
    });
    final done = await remote.replace(_head(id), head.encode(), tag: tag);

    // Pages that were there unused: another device may have cleaned them up
    // just before the head named them.
    final inUse = before?.manifest.pageFiles ?? const <String>{};
    final found = [
      for (final file in manifest.pageFiles)
        if (there.containsKey('$file.gz') && !inUse.contains(file)) file,
    ];
    if (found.isNotEmpty) {
      there
        ..clear()
        ..addAll(await remote.list('${_folder(id)}/pages'));
      await _each(found, sendPage);
    }
    return done;
  }

  // ---- Cleaning ----

  /// How long a page must have been unused before it is deleted there: an
  /// upload going on sends the pages before the head that names them.
  static const _unusedTime = Duration(days: 1);

  static File _unusedIn(Directory root) =>
      File(p.join(root.path, SyncState.folderName, 'unused.json'));

  /// Deletes from the server the pages not used for a day, at most once a day.
  /// PDFs and images stay, as they do here.
  Future<void> clean(Directory notebook, String id) async {
    final file = _unusedIn(notebook), time = now().toUtc();
    var checked = DateTime.utc(0);
    final since = <String, DateTime>{};
    if (file.existsSync()) {
      try {
        final json = jsonDecode(await file.readAsString()) as Json;
        checked = DateTime.parse(json['checked']! as String);
        for (final MapEntry(:key, :value)
            in (json['unused']! as Json).entries) {
          since[key] = DateTime.parse(value! as String);
        }
      } on Object catch (e) {
        log.warning('Started again: cannot read ${file.path}', e);
        since.clear();
      }
    }
    // Also after a clock that was ahead.
    if (time.difference(checked).abs() < _unusedTime) return;

    final there = await remote.list('${_folder(id)}/pages');
    final found = await remote.read(_head(id));
    if (found == null) return;
    final used = {
      for (final name in _decode(id, found.bytes).manifest.pageFiles)
        '$name.gz',
    };
    final unused = <String, String>{};
    for (final name in there.keys) {
      if (used.contains(name)) continue;
      final from = since[name] ?? time;
      if (time.difference(from) >= _unusedTime) {
        await remote.delete('${_folder(id)}/pages/$name');
      } else {
        unused[name] = from.toIso8601String();
      }
    }
    await file.parent.create();
    await writeFileAtomically(
      file,
      utf8.encode(
        jsonEncode({'checked': time.toIso8601String(), 'unused': unused}),
      ),
    );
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
