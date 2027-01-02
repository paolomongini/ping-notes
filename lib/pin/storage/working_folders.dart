import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/merge/notebook_merge.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/file_place.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';
import 'package:ping_notes/pin/sync/sync_head.dart';

/// What [WorkingFolders.open] found. [problems]: the pages and assets that are
/// missing or damaged in the file, of which a copy was kept.
typedef WorkingFolder = ({Directory folder, List<String> problems});

/// Where the notebooks that are `.ping` files are worked on.
///
/// Writing inside a zip would write all of it, PDFs included, at every save.
/// So each has a folder here, `<root>/<notebook id>/`, where everything is
/// saved at once; its file is written from it now and then.
///
/// What is in a file is never lost: if somebody else changed it, the two are
/// merged before it is written over; if it is damaged, a copy is kept.
class WorkingFolders {
  new({
    required this.root,
    required this.library,
    required this.store,
    this.device = '',
    this.now = DateTime.now,
  });

  static final log = Logger('WorkingFolders');

  final Directory root;

  /// Where the places of the files are counted from.
  final Directory library;
  final NotebookStore store;

  /// The name of this device, shown where two versions are compared.
  final String device;
  final DateTime Function() now;

  /// A file that cannot be read and is younger than this may still be
  /// arriving: it is not touched.
  static const arrivalTime = Duration(seconds: 10);

  /// Copies of the files that could not be read whole.
  Directory get damaged => Directory(p.join(root.path, 'damaged'));

  // ---- Where they are ----

  /// By the name of the folder. Null if it does not say, or cannot be read.
  Future<Map<String, FilePlace?>>? _places;

  Future<Map<String, FilePlace?>> _read() async {
    final places = <String, FilePlace?>{};
    if (!root.existsSync()) return places;
    await for (final folder in root.list(followLinks: false)) {
      final name = p.basename(folder.path);
      if (folder is! Directory || name.startsWith('.')) continue;
      if (!NotebookDirectory(folder).manifestFile.existsSync()) continue;
      try {
        places[name] = await FilePlace.read(folder);
      } on Object catch (e) {
        log.warning('It is not known where the file of $name is', e);
        places[name] = null;
      }
    }
    return places;
  }

  Directory _folder(String name) => Directory(p.join(root.path, name));

  Future<void> _put(String name, FilePlace place) async {
    await place.write(_folder(name));
    (await (_places ??= _read()))[name] = place;
  }

  String _pathOf(File file) {
    final path = p.normalize(p.absolute(file.path));
    final inside = p.normalize(p.absolute(library.path));
    if (!p.isWithin(inside, path)) return path;
    return p.split(p.relative(path, from: inside)).join('/');
  }

  File? _fileAt(String? path) => path == null
      ? null
      : File(
          p.isAbsolute(path)
              ? path
              : p.joinAll([library.path, ...path.split('/')]),
        );

  /// The file of the notebook worked on in [folder], if it has one.
  Future<File?> fileOf(Directory folder) async =>
      _fileAt((await (_places ??= _read()))[p.basename(folder.path)]?.path);

  /// The file of the notebook worked on in [folder] was moved to [file].
  Future<void> moved(Directory folder, File file) =>
      _locked(p.basename(folder.path), () async {
        final name = p.basename(folder.path);
        final place = (await (_places ??= _read()))[name];
        if (place == null) throw StateError('$name has no file');
        await _put(name, place.at(_pathOf(file)));
      });

  // ---- One at a time ----

  final _locks = <String, Future<void>>{};

  Future<T> _locked<T>(String key, Future<T> Function() action) {
    final run = (_locks[key] ?? Future.value()).then((_) => action());
    final over = run.then<void>((_) {}, onError: (_) {});
    _locks[key] = over;
    over.whenComplete(() {
      if (identical(_locks[key], over)) _locks.remove(key);
    });
    return run;
  }

  // ---- From the file ----

  /// The folder where the notebook in [file] is worked on, with what the file
  /// says now. Opening it is up to the [store].
  ///
  /// Throws [PingFileException] if [file] is not a notebook.
  Future<WorkingFolder> open(File file) =>
      // '' is the name of no folder. Two copies opened together must not both
      // be taken for the original.
      _locked('', () => _open(file));

  Future<WorkingFolder> _open(File file) async {
    final places = await (_places ??= _read());
    final path = _pathOf(file);

    for (final MapEntry(key: name, value: place) in places.entries.toList()) {
      if (place == null || place.path != path) continue;
      if (place.isAsLeft(file.statSync())) {
        return (folder: _folder(name), problems: const <String>[]);
      }
      final Manifest theirs;
      try {
        theirs = await PingFile.readManifest(file);
      } on PingFileException catch (e) {
        if (e is NewerPingFileException) rethrow;
        // All that was written here is in the folder.
        log.warning('$path cannot be read: what is here is used', e);
        return (folder: _folder(name), problems: const <String>[]);
      }
      if (theirs.id == place.manifest.id) return _takeInto(name, file, place);
      // Another notebook has taken its place.
      await _locked(name, () => _forget(name));
    }

    final id = (await PingFile.readManifest(file)).id;
    final same = [
      for (final MapEntry(key: name, value: place) in places.entries)
        if (place == null ? name == id : place.manifest.id == id) name,
    ];
    for (final name in same) {
      final before = _fileAt(places[name]?.path);
      if (before != null && before.existsSync()) continue;
      // It was moved.
      final place = places[name]?.at(path);
      if (place != null) {
        await _locked(name, () => _put(name, place));
        return _takeInto(name, file, place);
      }
      // Not written down before the two are merged: what is here is not what
      // the file said.
      final ours = await NotebookDirectory(_folder(name)).readManifest();
      return _takeInto(
        name,
        file,
        FilePlace(path: path, manifest: ours),
        isBaseKnown: false,
      );
    }
    return _unpack(file, path, id, isCopy: same.isNotEmpty);
  }

  Future<WorkingFolder> _unpack(
    File file,
    String path,
    String id, {
    required bool isCopy,
  }) async {
    await root.create(recursive: true);
    final name = isCopy || _folder(id).existsSync() ? PinId.notebook() : id;
    final temp = Directory(
      p.join(root.path, '.${PinId.generate('new')}$tempFileSuffix'),
    );
    try {
      final stat = file.statSync();
      final (:notebook, :problems) = await PingFile.unpack(file, temp);
      if (problems.isNotEmpty) await _keepCopy(file);
      final manifest = await notebook.readManifest();
      if (manifest.id != id) throw PingFileException('$path is changing');
      final place = FilePlace(
        path: path,
        manifest: manifest,
        size: stat.size,
        modified: stat.modified.toUtc(),
      );
      if (name != id && !manifest.isNewerFormat) {
        await notebook.commit(manifest.copyWith(id: name), previous: manifest);
      }
      await place.write(temp);
      await temp.rename(_folder(name).path);
      (await _places!)[name] = place;
      return (folder: _folder(name), problems: problems);
    } catch (_) {
      if (temp.existsSync()) await temp.delete(recursive: true);
      rethrow;
    }
  }

  Future<WorkingFolder> _takeInto(
    String name,
    File file,
    FilePlace place, {
    bool isBaseKnown = true,
  }) => _locked(name, () async {
    final handle = await store.open(_folder(name));
    try {
      final (:problems, isTaken: _) = await _takeIn(
        name,
        file,
        // It may have been written while this was waiting.
        (await _places!)[name] ?? place,
        handle.session,
        isBaseKnown: isBaseKnown,
      );
      return (folder: _folder(name), problems: problems);
    } finally {
      await handle.close();
    }
  });

  /// Brings in what somebody else wrote in [file]. Not [isTaken]: to be tried
  /// again later, and until then [file] must not be written over.
  Future<({bool isTaken, List<String> problems})> _takeIn(
    String name,
    File file,
    FilePlace place,
    NotebookSession session, {
    bool isBaseKnown = true,
  }) async {
    const nothing = <String>[];
    final stat = file.statSync();
    if (place.isAsLeft(stat)) return (isTaken: true, problems: nothing);
    final temp = Directory(
      p.join(root.path, '.${PinId.generate('new')}$tempFileSuffix'),
    );
    final arriving = session.directory.history.arriving;
    final files = <String>{};
    try {
      final Manifest found;
      List<String> problems;
      try {
        found = await PingFile.readManifest(file);
        if (found.id != place.manifest.id) throw _OtherNotebookException(file);
        if (isBaseKnown && sameContent(found, place.manifest)) {
          // Only copied, or touched.
          await _put(name, place.seen(stat, found, mustWrite: place.mustWrite));
          return (isTaken: true, problems: nothing);
        }
        if (found.isNewerFormat) throw NewerPingFileException(found.format);
        (notebook: _, :problems) = await PingFile.unpack(file, temp);
      } on NewerPingFileException {
        rethrow;
      } on _OtherNotebookException {
        rethrow;
      } on PingFileException catch (e) {
        log.warning('${file.path} cannot be read', e);
        if (now().difference(stat.modified) < arrivalTime) {
          return (isTaken: false, problems: nothing);
        }
        await _keepCopy(file);
        await _put(name, place.seen(stat, place.manifest, mustWrite: true));
        return (isTaken: true, problems: nothing);
      }
      if (problems.isNotEmpty) {
        // Taking in the rest would delete here what is missing there.
        await _keepCopy(file);
        await _put(name, place.seen(stat, place.manifest, mustWrite: true));
        return (isTaken: true, problems: problems);
      }

      final id = session.notebook.outline.id;
      final theirs = found.copyWith(id: id);
      files.addAll(theirs.pageFiles);
      arriving.addAll(files);
      // A cleanup that began before does not know of them.
      await session.saver.idle;
      await _bring(NotebookDirectory(temp), session.directory);
      final base = isBaseKnown ? place.manifest.copyWith(id: id) : null;
      final isTaken = await session.saver.takeIn((ours) async {
        if (base != null && sameContent(ours, base) ||
            sameContent(ours, theirs)) {
          return theirs;
        }
        final merged = await mergeNotebooks(
          base: base,
          ours: ours,
          theirs: theirs,
          oursFrom: (device: device, time: ours.savedAt ?? now().toUtc()),
          theirsFrom: (
            device: p.basename(file.path),
            time: theirs.savedAt ?? stat.modified.toUtc(),
          ),
          now: now().toUtc(),
          readPage: session.readPageFile,
        );
        for (final page in merged.pages) {
          await session.directory.writePage(page);
        }
        return merged.manifest;
      }, canApply: () => !session.isBusy);
      if (isTaken) await _put(name, place.seen(stat, found));
      return (isTaken: isTaken, problems: nothing);
    } finally {
      arriving.removeAll(files);
      if (temp.existsSync()) await temp.delete(recursive: true);
    }
  }

  /// Moves the pages and assets [to] has not.
  static Future<void> _bring(
    NotebookDirectory from,
    NotebookDirectory to,
  ) async {
    for (final (source, target) in [
      (from.pagesDir, to.pagesDir),
      (from.assetsDir, to.assetsDir),
    ]) {
      await target.create();
      await for (final file in source.list()) {
        final there = File(p.join(target.path, p.basename(file.path)));
        if (!there.existsSync()) await file.rename(there.path);
      }
    }
  }

  Future<void> _keepCopy(File file) async {
    await damaged.create(recursive: true);
    final name = p.basenameWithoutExtension(file.path);
    final time = now().toIso8601String().replaceAll(RegExp('[:.]'), '-');
    final copy = p.join(damaged.path, '$name $time${p.extension(file.path)}');
    await file.copy(copy);
    log.warning('${file.path} is damaged: a copy is in $copy');
  }

  Future<void> _forget(String name) async {
    final place = (await _places!)[name]!;
    await _put(name, place.at(null));
  }

  // ---- To the file ----

  /// Writes the file of the notebook worked on in [folder], if something in it
  /// changed since. First takes in what somebody else wrote there.
  ///
  /// Returns false if it has to be asked again later: a pen is down, or the
  /// file is still arriving.
  Future<bool> write(Directory folder) {
    final name = p.basename(folder.path);
    return _locked(name, () => _write(name));
  }

  Future<bool> _write(String name) async {
    var place = (await (_places ??= _read()))[name];
    var file = _fileAt(place?.path);
    if (place == null || file == null) return true;
    final handle = await store.open(_folder(name));
    try {
      final session = handle.session;
      await session.saver.flush();
      if (file.existsSync()) {
        try {
          final (:isTaken, problems: _) = await _takeIn(
            name,
            file,
            place,
            session,
          );
          if (!isTaken) return false;
        } on _OtherNotebookException {
          if (!_isChanged(session.saver.committed, place)) return true;
          // That one stays, and this one goes beside it.
          file = File(
            uniqueNotebookFolder(
              file.parent,
              p.basenameWithoutExtension(file.path),
            ).path,
          );
          await _put(
            name,
            FilePlace(
              path: _pathOf(file),
              manifest: place.manifest,
              mustWrite: true,
            ),
          );
        }
        place = (await _places!)[name]!;
      }
      if (!_isChanged(session.saver.committed, place)) return true;

      // The pages it reads must stay while somebody goes on writing.
      final history = session.directory.history..viewers += 1;
      try {
        final before = file.existsSync() ? file.statSync() : null;
        final written = await PingFile.write(
          session.directory,
          file,
          checked: place.checked,
          // Somebody else may write it meanwhile.
          replacing: before == null
              ? null
              : (size: before.size, modified: before.modified),
        );
        if (written.problems.isNotEmpty) {
          log.warning('In ${file.path} are missing: ${written.problems}');
        }
        final stat = file.statSync();
        await _put(
          name,
          FilePlace(
            path: place.path,
            manifest: written.manifest,
            size: stat.size,
            modified: stat.modified.toUtc(),
            checked: written.assets,
          ),
        );
        return true;
      } on PingFileChangedException {
        return false;
      } finally {
        history.viewers--;
      }
    } finally {
      await handle.close();
    }
  }

  /// The folders with something that is not in their file yet, e.g. because
  /// the app was closed suddenly.
  Future<List<Directory>> unwritten() async {
    final found = <Directory>[];
    final places = {...await (_places ??= _read())};
    for (final MapEntry(key: name, value: place) in places.entries) {
      if (place == null || place.path == null) continue;
      try {
        final ours = await NotebookDirectory(_folder(name)).readManifest();
        if (_isChanged(ours, place)) found.add(_folder(name));
      } on NotebookFormatException catch (e) {
        log.warning('Cannot read the working folder $name', e);
      }
    }
    return found;
  }

  static bool _isChanged(Manifest ours, FilePlace place) =>
      place.mustWrite ||
      !sameContent(ours.copyWith(id: place.manifest.id), place.manifest);
}

/// Where the file of a notebook was there is another notebook now.
class _OtherNotebookException extends PingFileException {
  new(File file) : super('${file.path} is another notebook now');
}
