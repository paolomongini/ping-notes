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
import 'package:ping_notes/pin/storage/library_folder.dart';
import 'package:ping_notes/pin/storage/library_trash.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';
import 'package:ping_notes/pin/sync/sync_head.dart';

/// The library the user sees, where a notebook is one `.ping` file, and the
/// folders where the notebooks are worked on.
///
/// ```text
/// <files>/School/Physics.ping      a file
/// <folders>/School/Physics.ping/   the same notebook, as a folder
/// ```
///
/// Writing inside a zip would write all of it, PDFs included, at every save.
/// So everything in the app works on the folders, and this makes the files
/// follow them, and them follow what is done to the files outside of the app.
///
/// What is in a file is never lost: if somebody else changed it, the two are
/// merged before it is written over; if it is damaged, a copy is kept.
class FileLibrary {
  new({
    required this.files,
    required this.folders,
    required this.store,
    this.device = '',
    this.now = DateTime.now,
    this.hold,
    this.onPlaced,
    this.onGone,
  });

  static final log = Logger('FileLibrary');

  /// The user may choose another one.
  Directory files;
  final Directory folders;
  final NotebookStore store;

  /// The name of this device, shown where two versions are compared.
  String device;
  final DateTime Function() now;

  /// Runs an action that moves the folder of a notebook, while nobody else
  /// (the synchronization) does anything with it.
  final Future<void> Function(Directory folder, Future<void> Function() action)?
  hold;

  /// As that of the synchronization: a notebook came ([from] null) or moved,
  /// or something in it changed (the same twice).
  final void Function(Directory? from, Directory to)? onPlaced;

  /// Called for a notebook whose file was deleted outside of the app.
  final Future<void> Function(Directory folder)? onGone;

  /// A file that cannot be read and is younger than this may still be
  /// arriving: it is not touched.
  static const arrivalTime = Duration(seconds: 10);

  /// How long a file must be missing to be taken for deleted: it may be on
  /// its way from a folder to another.
  static const goneTime = Duration(seconds: 5);

  /// From this many on, files that vanish together are not taken for deleted:
  /// a disk may be missing.
  static const tooMany = 3;

  /// Copies of the files that could not be read whole.
  Directory get damaged => Directory(p.join(folders.path, '.damaged'));

  // ---- Paths ----

  /// Of a file or a folder, in the library, with `/`.
  static String _relative(FileSystemEntity entity, Directory root) =>
      p.split(p.relative(entity.path, from: root.path)).join('/');

  String _pathOf(Directory folder) => _relative(folder, folders);
  Directory _folderAt(String path) =>
      Directory(p.joinAll([folders.path, ...path.split('/')]));
  File fileAt(String path) => File(p.joinAll([files.path, ...path.split('/')]));

  /// [path] if nothing has that name, neither file nor folder, or that with
  /// a number.
  String _freePath(String path) {
    final parent = p.posix.dirname(path);
    final base = p.posix.basenameWithoutExtension(path);
    for (var n = 1; ; n++) {
      final name =
          '${n == 1 ? base : '$base ($n)'}${NotebookDirectory.extension}';
      final free = parent == '.' ? name : '$parent/$name';
      if (!_isThere(_folderAt(free)) && !_isThere(fileAt(free))) return free;
    }
  }

  static bool _isThere(FileSystemEntity entity) =>
      FileSystemEntity.typeSync(entity.path, followLinks: false) !=
      FileSystemEntityType.notFound;

  Directory _temporary() => Directory(
    p.join(folders.path, '.${PinId.generate('new')}$tempFileSuffix'),
  );

  // ---- What is known ----

  final _places = <String, (DateTime, int, FilePlace?)>{};
  final _manifests = <String, (DateTime, int, Manifest)>{};

  /// Null if it is not written down, or cannot be read.
  Future<FilePlace?> _placeOf(Directory folder) async {
    final stat = FilePlace.fileIn(folder).statSync();
    if (stat.type == FileSystemEntityType.notFound) return null;
    final known = _places[folder.path];
    if (known != null && known.$1 == stat.modified && known.$2 == stat.size) {
      return known.$3;
    }
    FilePlace? place;
    try {
      place = await FilePlace.read(folder);
    } on Object catch (e) {
      log.warning('It is not known what the file of ${folder.path} said', e);
    }
    _places[folder.path] = (stat.modified, stat.size, place);
    return place;
  }

  Future<void> _put(Directory folder, FilePlace place) async {
    await place.write(folder);
    _places.remove(folder.path);
  }

  /// Null if it cannot be read.
  Future<Manifest?> _manifestOf(Directory folder) async {
    final notebook = NotebookDirectory(folder);
    final stat = notebook.manifestFile.statSync();
    final known = _manifests[folder.path];
    if (known != null && known.$1 == stat.modified && known.$2 == stat.size) {
      return known.$3;
    }
    try {
      final manifest = await notebook.readManifest();
      _manifests[folder.path] = (stat.modified, stat.size, manifest);
      return manifest;
    } on NotebookFormatException {
      return null;
    }
  }

  static bool _isChanged(Manifest ours, FilePlace place) =>
      place.mustWrite ||
      !sameContent(ours.copyWith(id: place.manifest.id), place.manifest);

  // ---- One at a time ----

  Future<void> _last = Future.value();

  Future<T> _locked<T>(Future<T> Function() action) {
    final run = _last.then((_) => action());
    _last = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  /// Completes when what was asked so far is done.
  Future<void> get idle => _last;

  /// Runs [action], which moves things in the library, while nothing is done
  /// here. It must not ask for anything else here.
  Future<T> exclusive<T>(Future<T> Function() action) => _locked(action);

  Future<void> _held(Directory folder, Future<void> Function() action) =>
      hold == null ? _locked(action) : hold!(folder, () => _locked(action));

  // ---- Looking ----

  /// Files missing for now, and since when.
  final _missing = <String, DateTime>{};

  /// The notebooks whose files vanished together: whoever uses the app says
  /// whether they are to be written again or deleted.
  List<String> get vanished => _vanished;
  var _vanished = const <String>[];

  /// Files that are no notebooks, as they were when they were looked at.
  final _unreadable = <String, (DateTime, int)>{};

  /// Brings in the notebooks that are still folders in the library, as all
  /// were before. To be called before any screen shows the library.
  Future<void> bringFolders() => _locked(() async {
    for (final old in await notebooksUnder(files)) {
      try {
        final path = _relative(old, files);
        var target = p.posix.setExtension(path, NotebookDirectory.extension);
        for (var n = 2; _isThere(_folderAt(target)); n++) {
          target =
              '${p.posix.withoutExtension(path)} ($n)'
              '${NotebookDirectory.extension}';
        }
        final folder = _folderAt(target);
        await folder.parent.create(recursive: true);
        await _move(old, folder);
      } on FileSystemException catch (e, st) {
        log.severe('${old.path} stays a folder', e, st);
      }
    }
  });

  /// Renames [from], or copies it if [to] is on another disk: then the
  /// original stays, hidden.
  Future<void> _move(Directory from, Directory to) async {
    try {
      from.renameSync(to.path);
      return;
    } on FileSystemException {
      // Another disk; if it is something else, the copy fails too.
    }
    final temp = _temporary();
    try {
      await for (final each in from.list(recursive: true)) {
        if (each is! File) continue;
        final copy = File(
          p.join(temp.path, p.relative(each.path, from: from.path)),
        );
        await copy.parent.create(recursive: true);
        await each.copy(copy.path);
        if (await copy.length() != await each.length()) {
          throw FileSystemException('Not copied whole', each.path);
        }
      }
      temp.renameSync(to.path);
    } catch (_) {
      if (temp.existsSync()) await temp.delete(recursive: true);
      rethrow;
    }
    final kept = Directory(p.join(files.path, '.before-files'));
    await kept.create();
    var name = p.basename(from.path);
    while (Directory(p.join(kept.path, name)).existsSync()) {
      name = '_$name';
    }
    from.renameSync(p.join(kept.path, name));
  }

  Future<List<String>> _listFiles() async {
    final found = <String>[];
    Future<void> visit(Directory folder) async {
      await for (final each in folder.list(followLinks: false)) {
        final name = p.basename(each.path);
        if (name.startsWith('.')) continue;
        if (each is File) {
          if (name.endsWith(NotebookDirectory.extension)) {
            found.add(_relative(each, files));
          }
        } else if (each is Directory && !NotebookDirectory.isNotebook(name)) {
          await visit(each);
        }
      }
    }

    await visit(files);
    return found..sort();
  }

  /// Makes files and folders the same. Returns false if something has to be
  /// looked at again in a while.
  ///
  /// Something wrong with one notebook is logged and does not stop the others.
  Future<bool> look() async {
    if (!files.existsSync()) return false;
    var isOver = true;
    Future<void> alone(String path, Future<bool> Function() action) async {
      try {
        if (!await action()) isOver = false;
      } on Object catch (e, st) {
        log.warning('Cannot keep $path the same', e, st);
      }
    }

    await bringFolders();
    for (final folder in await notebooksUnder(folders)) {
      await alone(folder.path, () => _locked(() => _follow(folder)));
    }
    final there = await _listFiles();
    for (final path in there) {
      if (_isThere(_folderAt(path))) continue;
      await alone(path, () => _arrived(path));
    }

    final gone = <String>[];
    var written = 0;
    for (final folder in await notebooksUnder(folders)) {
      final path = _pathOf(folder);
      await alone(path, () async {
        final place = await _placeOf(folder);
        final file = fileAt(path);
        final manifest = await _manifestOf(folder);
        if (manifest == null) return true;
        if (place?.size != null) written++;
        if (place != null &&
            place.size != null &&
            !_isChanged(manifest, place) &&
            !file.existsSync()) {
          gone.add(path);
          return true;
        }
        final isTheSame =
            place != null &&
            file.existsSync() &&
            place.isAsLeft(file.statSync());
        if (isTheSame &&
            (!_isChanged(manifest, place) || store.isOpen(folder))) {
          return true;
        }
        if (await write(folder)) return true;
        return _makeRoom(folder);
      });
    }

    final time = now();
    _missing.removeWhere((path, _) => !gone.contains(path));
    final sure = [
      for (final path in gone)
        if (!store.isOpen(_folderAt(path)) &&
            time.difference(_missing.putIfAbsent(path, () => time)) >= goneTime)
          path,
    ];
    if (sure.length < gone.length) isOver = false;
    if (gone.length >= tooMany || gone.length == written) {
      _vanished = sure;
    } else {
      _vanished = const [];
      for (final path in sure) {
        await alone(path, () => _delete(path));
      }
    }
    return isOver;
  }

  Future<bool> _delete(String path) async {
    final folder = _folderAt(path);
    final isGone = await _locked(() async {
      final place = await _placeOf(folder);
      if (place == null || fileAt(path).existsSync()) return false;
      // Taken out of the trash of the computer, it is a file like any other.
      await _put(folder, place.at(null));
      return true;
    });
    if (isGone) await onGone?.call(folder);
    _missing.remove(path);
    return true;
  }

  /// The answer about those [vanished].
  Future<void> settleVanished({required bool delete}) async {
    final paths = _vanished;
    _vanished = const [];
    for (final path in paths) {
      if (delete) {
        await _delete(path);
        continue;
      }
      final folder = _folderAt(path);
      await _locked(() async {
        final place = await _placeOf(folder);
        if (place != null) await _put(folder, place.toWrite());
      });
      await write(folder);
    }
  }

  /// The folder was moved by the app: its file goes after it.
  Future<bool> _follow(Directory folder) async {
    if (!folder.existsSync()) return true;
    final path = _pathOf(folder);
    final place = await _placeOf(folder);
    if (place == null || place.path == path) return true;
    final file = fileAt(path);
    if (place.path case final before? when !_isThere(file)) {
      final old = fileAt(before);
      if (old.existsSync() && await _idOf(old) == place.manifest.id) {
        await file.parent.create(recursive: true);
        old.renameSync(file.path);
      }
    }
    final isIts = file.existsSync() && await _idOf(file) == place.manifest.id;
    await _put(folder, isIts ? place.at(path) : place.at(path).toWrite());
    return true;
  }

  static Future<String?> _idOf(File file) async {
    try {
      return (await PingFile.readManifest(file)).id;
    } on Exception {
      return null;
    }
  }

  /// Another notebook has the name of [folder]: that one stays, and this one
  /// gets a number.
  Future<bool> _makeRoom(Directory folder) async {
    var isDone = false;
    await _held(folder, () async {
      final manifest = await _manifestOf(folder);
      final path = _pathOf(folder);
      final file = fileAt(path);
      if (manifest == null || store.isOpen(folder) || !file.existsSync()) {
        return;
      }
      final place = await _placeOf(folder);
      final id = await _idOf(file);
      if (id == null || id == (place?.manifest.id ?? manifest.id)) return;
      final target = _folderAt(_freePath(path));
      folder.renameSync(target.path);
      if (place != null) {
        await _put(target, place.at(_pathOf(target)).toWrite());
      }
      onPlaced?.call(folder, target);
      isDone = true;
    });
    if (isDone) _again = true;
    return false;
  }

  /// Something was made that has to be looked at without waiting.
  bool takeAgain() {
    final again = _again;
    _again = false;
    return again;
  }

  var _again = false;

  /// For a file that no folder has the name of.
  Future<bool> _arrived(String path) async {
    final file = fileAt(path);
    Directory? moved;
    final isDone = await _locked(() async {
      if (!file.existsSync() || _isThere(_folderAt(path))) return true;
      final stat = file.statSync();
      if (await _isLeftover(path, stat)) return true;
      if (_unreadable[path] == (stat.modified, stat.size)) return true;
      final Manifest found;
      try {
        found = await PingFile.readManifest(file);
      } on PingFileException catch (e) {
        if (now().difference(stat.modified) < arrivalTime) return false;
        log.warning('$path is not taken in', e);
        _unreadable[path] = (stat.modified, stat.size);
        return true;
      }
      var isKnown = false;
      for (final folder in await notebooksUnder(folders)) {
        final place = await _placeOf(folder);
        final id = place?.manifest.id ?? (await _manifestOf(folder))?.id;
        if (id != found.id) continue;
        isKnown = true;
        if (place == null || place.size == null) continue;
        if (!fileAt(_pathOf(folder)).existsSync()) {
          moved = folder;
          return false;
        }
      }
      await _unpack(file, path, found.id, isCopy: isKnown);
      return true;
    });
    final folder = moved;
    if (folder == null) return isDone;
    if (store.isOpen(folder)) return false;
    await _held(folder, () async {
      final target = _folderAt(path);
      final place = await _placeOf(folder);
      if (place == null ||
          !folder.existsSync() ||
          store.isOpen(folder) ||
          _isThere(target) ||
          !file.existsSync() ||
          fileAt(_pathOf(folder)).existsSync()) {
        return;
      }
      await target.parent.create(recursive: true);
      folder.renameSync(target.path);
      await _put(target, place.at(path));
      await _nameAfter(target, before: folder);
      onPlaced?.call(folder, target);
    });
    return true;
  }

  /// A file that got another name gives it to the notebook.
  Future<void> _nameAfter(Directory folder, {required Directory before}) async {
    final name = p.basenameWithoutExtension(folder.path);
    final manifest = await _manifestOf(folder);
    if (manifest == null ||
        manifest.isNewerFormat ||
        name == p.basenameWithoutExtension(before.path)) {
      return;
    }
    await NotebookDirectory(folder)
        .commit(manifest.copyWith(title: name), previous: manifest);
  }

  /// Whether the file at [path] is that of a notebook the app has just put in
  /// the trash. Then it goes away.
  Future<bool> _isLeftover(String path, FileStat stat) async {
    final trash = Directory(p.join(folders.path, LibraryTrash.folderName));
    if (!trash.existsSync()) return false;
    await for (final each in trash.list(followLinks: false)) {
      if (each is! Directory) continue;
      final place = await _placeOf(each);
      if (place == null || place.path != path || !place.isAsLeft(stat)) {
        continue;
      }
      await fileAt(path).delete();
      // From now on a file with that name was put there by somebody.
      await _put(each, place.at(null));
      return true;
    }
    return false;
  }

  /// To be called after the folder at [path] went to the trash.
  Future<void> deleteFile(String path) => _locked(() async {
    final file = fileAt(path);
    if (!file.existsSync() || _isThere(_folderAt(path))) return;
    await _isLeftover(path, file.statSync());
  });

  // ---- From the file ----

  Future<void> _unpack(
    File file,
    String path,
    String id, {
    required bool isCopy,
  }) async {
    await folders.create(recursive: true);
    final temp = _temporary();
    final target = _folderAt(path);
    try {
      final stat = file.statSync();
      final (:notebook, :problems) = await PingFile.unpack(file, temp);
      if (problems.isNotEmpty) await _keepCopy(file);
      final manifest = await notebook.readManifest();
      if (manifest.id != id) throw PingFileException('$path is changing');
      if (isCopy && !manifest.isNewerFormat) {
        await notebook.commit(
          manifest.copyWith(
            id: PinId.notebook(),
            title: p.basenameWithoutExtension(file.path),
          ),
          previous: manifest,
        );
      }
      await FilePlace(
        path: path,
        manifest: manifest,
        size: stat.size,
        modified: stat.modified.toUtc(),
      ).write(temp);
      await target.parent.create(recursive: true);
      await temp.rename(target.path);
    } catch (_) {
      if (temp.existsSync()) await temp.delete(recursive: true);
      rethrow;
    }
    onPlaced?.call(null, target);
  }

  /// The folder of the file at [path], which may be anywhere: made from it, or
  /// with what somebody else wrote in it meanwhile. Throws if it cannot be
  /// read.
  Future<Directory> openFile(String path) => _locked(() async {
    final file = fileAt(path), folder = _folderAt(path);
    // While it is open here, [write] does this.
    if (store.isOpen(folder)) return folder;
    final found = await PingFile.readManifest(file);
    if (_isThere(folder)) {
      final place = await _placeOf(folder);
      if (place?.manifest.id == found.id) {
        if (!await _write(folder)) {
          throw PingFileException('$path is still arriving');
        }
        return folder;
      }
      // That of another notebook which was there. What is in it may be
      // nowhere else.
      folder.renameSync(
        p.join(folders.path, '.before-${PinId.generate('nb')}'),
      );
    }
    await _unpack(file, path, found.id, isCopy: false);
    return folder;
  });

  /// Brings in what somebody else wrote in [file]. Returns false if it has to
  /// be tried again later: until then [file] must not be written over.
  Future<bool> _takeIn(
    Directory folder,
    File file,
    FilePlace place,
    NotebookSession session, {
    required bool isBaseKnown,
  }) async {
    final stat = file.statSync();
    if (place.isAsLeft(stat)) return true;
    final temp = _temporary();
    final arriving = session.directory.history.arriving;
    final pages = <String>{};
    try {
      final Manifest found;
      final List<String> problems;
      try {
        found = await PingFile.readManifest(file);
        if (found.id != place.manifest.id) throw _OtherNotebookException(file);
        if (isBaseKnown && sameContent(found, place.manifest)) {
          // Only copied, or touched.
          await _put(
            folder,
            place.seen(stat, found, mustWrite: place.mustWrite),
          );
          return true;
        }
        if (found.isNewerFormat) throw NewerPingFileException(found.format);
        (notebook: _, :problems) = await PingFile.unpack(file, temp);
      } on NewerPingFileException {
        rethrow;
      } on _OtherNotebookException {
        rethrow;
      } on PingFileException catch (e) {
        log.warning('${file.path} cannot be read', e);
        if (now().difference(stat.modified) < arrivalTime) return false;
        await _keepCopy(file);
        await _put(folder, place.seen(stat, place.manifest, mustWrite: true));
        return true;
      }
      if (problems.isNotEmpty) {
        // Taking in the rest would delete here what is missing there.
        await _keepCopy(file);
        await _put(folder, place.seen(stat, place.manifest, mustWrite: true));
        return true;
      }

      final id = session.notebook.outline.id;
      final theirs = found.copyWith(id: id);
      pages.addAll(theirs.pageFiles);
      arriving.addAll(pages);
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
      if (!isTaken) return false;
      await _put(folder, place.seen(stat, found));
      onPlaced?.call(folder, folder);
      return true;
    } finally {
      arriving.removeAll(pages);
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

  /// Takes back from [file] the pages and assets in [names] that are missing or
  /// damaged in [to].
  Future<void> _mend(
    NotebookDirectory to,
    File file,
    List<String> names,
  ) async {
    final temp = _temporary();
    try {
      // Only what is as its name says is unpacked.
      final (:notebook, problems: _) = await PingFile.unpack(file, temp);
      for (final name in names) {
        for (final (source, target) in [
          (notebook.pageFile(name), to.pageFile(name)),
          (notebook.assetFile(name), to.assetFile(name)),
        ]) {
          if (!source.existsSync()) continue;
          await target.parent.create();
          await source.rename(target.path);
          log.warning('$name was damaged: it is back from ${file.path}');
        }
      }
    } on PingFileException catch (e) {
      log.warning('${file.path} cannot be read', e);
      await _keepCopy(file);
    } finally {
      if (temp.existsSync()) await temp.delete(recursive: true);
    }
  }

  Future<void> _keepCopy(File file) async {
    await damaged.create(recursive: true);
    final name = safeFolderName(p.basenameWithoutExtension(file.path));
    final time = now().toIso8601String().replaceAll(RegExp('[:.]'), '-');
    final copy = p.join(damaged.path, '$name $time${p.extension(file.path)}');
    await file.copy(copy);
    log.warning('${file.path} is damaged: a copy is in $copy');
  }

  // ---- To the file ----

  /// Writes the file of every notebook that changed, also of those open.
  Future<void> writeAll() async {
    for (final folder in await notebooksUnder(folders)) {
      try {
        await write(folder);
      } on Object catch (e, st) {
        log.warning('The file of ${folder.path} is not written', e, st);
      }
    }
  }

  /// Writes the file of the notebook in [folder], if something in it changed
  /// since. First takes in what somebody else wrote there.
  ///
  /// Returns false if it has to be asked again later: a pen is down, the file
  /// is still arriving, or it is another notebook.
  Future<bool> write(Directory folder) => _locked(() => _write(folder));

  final _inUse = <String>{};

  /// Whether the notebook in [folder] is open here, to write its file or to
  /// read it. When this closes it, nobody has finished working on it.
  bool isUsing(Directory folder) =>
      _inUse.contains(p.canonicalize(folder.path));

  Future<bool> _write(Directory folder) async {
    folder = _folderAt(_pathOf(folder));
    final ours = await _manifestOf(folder);
    // Moved or deleted meanwhile, or damaged.
    if (ours == null) return true;
    if (!files.existsSync()) {
      // A disk that is not connected.
      final place = await _placeOf(folder);
      return place != null && !_isChanged(ours, place);
    }
    await _follow(folder);
    final path = _pathOf(folder);
    final file = fileAt(path);
    var place = await _placeOf(folder);
    final isThere = file.existsSync();
    if (place != null && !_isChanged(ours, place)) {
      // If it is not there, [look] says what happened.
      if (!isThere && place.size != null) return true;
      if (isThere && place.isAsLeft(file.statSync())) return true;
    }

    final key = p.canonicalize(folder.path);
    _inUse.add(key);
    NotebookHandle? handle;
    try {
      handle = await store.open(folder);
      final session = handle.session;
      await session.saver.flush();
      if (isThere) {
        try {
          final isTaken = await _takeIn(
            folder,
            file,
            place ?? FilePlace(path: path, manifest: ours),
            session,
            isBaseKnown: place != null,
          );
          if (!isTaken) return false;
        } on _OtherNotebookException {
          return false;
        }
        place = await _placeOf(folder);
      }
      if (place != null &&
          place.size != null &&
          !_isChanged(session.saver.committed, place)) {
        return true;
      }

      await file.parent.create(recursive: true);
      // The pages it reads must stay while somebody goes on writing.
      final history = session.directory.history..viewers += 1;
      try {
        final before = file.existsSync() ? file.statSync() : null;
        Future<WrittenFile> put({required bool onlyWhole}) => PingFile.write(
          session.directory,
          file,
          checked: place?.checked ?? const {},
          // Somebody else may write it meanwhile.
          replacing: before == null
              ? null
              : (size: before.size, modified: before.modified),
          onlyWhole: onlyWhole,
        );
        WrittenFile written;
        try {
          written = await put(onlyWhole: before != null);
        } on NotWholeException catch (e) {
          // The file may be the only one that still has them.
          await _mend(session.directory, file, e.problems);
          written = await put(onlyWhole: false);
        }
        if (written.problems.isNotEmpty) {
          log.warning('In ${file.path} are missing: ${written.problems}');
        }
        final stat = file.statSync();
        await _put(
          folder,
          FilePlace(
            path: path,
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
      try {
        await handle?.close();
      } finally {
        _inUse.remove(key);
      }
    }
  }
}

/// Where the file of a notebook was there is another notebook now.
class _OtherNotebookException extends PingFileException {
  new(File file) : super('${file.path} is another notebook now');
}
