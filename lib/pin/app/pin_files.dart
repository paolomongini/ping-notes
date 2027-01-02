import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/file_library.dart';
import 'package:ping_notes/pin/storage/library_folder.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/outside_files.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';
import 'package:ping_notes/pin/sync/sync_head.dart';

/// The `.ping` files of the library.
final pinFiles = PinFiles();

/// Decides when the files of the library and the folders the app works on are
/// made the same. Until [start] there are only folders, in the library.
///
/// Notifies when [vanished] changes.
class PinFiles extends ChangeNotifier with WidgetsBindingObserver {
  static final log = Logger('PinFiles');

  static const _afterChange = Duration(seconds: 1);
  static const _firstRetry = Duration(seconds: 6);
  static const _lastRetry = Duration(minutes: 2);
  static const _retryOutside = Duration(seconds: 30);

  /// How often the file of a notebook that stays open is written.
  static const _whileOpen = Duration(minutes: 5);

  FileLibrary? _library;
  OutsideFiles? _outside;
  Timer? _next, _nextOutside, _ticker;
  StreamSubscription<FileOperation>? _writes;
  Duration _retry = _firstRetry;
  Future<void>? _running, _following;

  /// Library paths of the notebooks whose files vanished together.
  List<String> get vanished => _vanished;
  var _vanished = const <String>[];

  /// To be called before any screen or the sync looks at the notebooks.
  /// Never throws: without it the library works as it is.
  Future<void> start() async {
    try {
      final support = await getApplicationSupportDirectory();
      final folders = Directory(p.join(support.path, 'work'));
      await folders.create(recursive: true);
      final library = FileLibrary(
        files: Directory(p.normalize(FileManager.documentsDirectory)),
        folders: folders,
        store: pinNotebookStore,
        hold: pinSync.hold,
        onPlaced: pinSync.placed,
        onGone: (folder) =>
            PinNotebookFiles.delete(PinLibrary.relativePath(folder)),
      );
      await library.bringFolders();
      PinLibrary.workDirectory = folders.path;
      _library = library;
      _outside = OutsideFiles(
        folders,
        libraryOf: (files, folders) => FileLibrary(
          files: files,
          folders: folders,
          store: pinNotebookStore,
        ),
      );
    } on Object catch (e, st) {
      log.severe('The notebooks stay folders', e, st);
    }
  }

  /// Begins to keep them the same, once the app is there.
  void begin() {
    if (_library == null) return;
    pinNotebookStore.onClosed.add(_onClosed);
    _writes = FileManager.fileWriteStream.stream.listen((_) {
      _retry = _firstRetry;
      soon();
    });
    WidgetsBinding.instance.addObserver(this);
    _ticker = Timer.periodic(_whileOpen, (_) => unawaited(_writeAll()));
    unawaited(_outside!.recover());
    soon(Duration.zero);
  }

  Future<void> _writeAll() async {
    await _library?.writeAll();
    await _outside?.writeAll();
  }

  // ---- Files outside of the library ----

  /// Whether a file of anybody can be written where it is. A tablet gives the
  /// app only a copy, and so does macOS, where the app is in a sandbox: there
  /// the notebook goes in the library.
  static var savesInPlace = Platform.isLinux || Platform.isWindows;

  /// The file of the notebook at [path], if it is not in the library.
  File? outsideFileOf(String path) => OutsideFiles.isOutside(path)
      ? _outside?.fileOf(PinNotebookFiles.directoryOf(path))
      : null;

  /// Files that could not be written where they are.
  Set<String> get unwritten => _unwritten.keys.toSet();
  final _unwritten = <String, Directory>{};

  /// The library path of the notebook [file] is, if it has one, and whether
  /// they say the same.
  Future<({String path, bool isSame})?> twinOf(File file) async {
    final library = _library;
    if (library == null || _pathInLibrary(file) != null) return null;
    final theirs = await PingFile.readManifest(file);
    for (final folder in await notebooksUnder(library.folders)) {
      final Manifest ours;
      try {
        ours = await NotebookDirectory(folder).readManifest();
      } on NotebookFormatException {
        continue;
      }
      if (ours.id != theirs.id) continue;
      return (
        path: PinLibrary.relativePath(folder),
        isSame: sameContent(ours, theirs),
      );
    }
    return null;
  }

  /// Null if [file] is not one the library shows.
  String? _pathInLibrary(File file) {
    final root = p.normalize(p.absolute(_library!.files.path));
    final path = p.normalize(p.absolute(file.path));
    if (!p.isWithin(root, path)) return null;
    final parts = p.split(p.relative(path, from: root));
    return parts.any((each) => each.startsWith('.'))
        ? null
        : '/${parts.join('/')}';
  }

  /// Gets the notebook in [file] ready. Returns the library path to show it
  /// with. Throws if it cannot be read.
  Future<String> open(File file) async {
    final library = _library;
    if (library == null) {
      throw const FileSystemException('The library cannot be used now');
    }
    if (_pathInLibrary(file) case final path?) {
      if (!PinNotebookFiles.directoryOf(path).existsSync()) await look();
      if (PinNotebookFiles.directoryOf(path).existsSync()) return path;
      // It says what is wrong with it.
      await PingFile.readManifest(file);
      throw FileSystemException('It is not ready yet: try again', file.path);
    }
    if (!savesInPlace) return _bringIn(file);
    return PinLibrary.relativePath(await _outside!.open(file));
  }

  /// Puts a copy of the notebook at [path], which is outside, in the library.
  /// Returns its path there.
  Future<String> addToLibrary(String path) async {
    final library = _library!;
    final folder = PinNotebookFiles.directoryOf(path);
    await (await pinNotebookStore.sessionIfOpen(folder))?.saver.flush();
    final name = _freeName(p.basenameWithoutExtension(folder.path));
    await PingFile.write(
      NotebookDirectory(folder),
      library.fileAt(name),
      onlyWhole: true,
    );
    await look();
    return '/$name';
  }

  /// Puts a copy of [file] in the library. Returns its path there.
  Future<String> _bringIn(File file) async {
    final library = _library!;
    // It says what is wrong with it, before anything is copied.
    await PingFile.readManifest(file);
    final name = _freeName(p.basenameWithoutExtension(file.path));
    final target = library.fileAt(name);
    final temp = File(
      p.join(target.parent.path, '.${PinId.generate('in')}$tempFileSuffix'),
    );
    try {
      await file.copy(temp.path);
      await temp.rename(target.path);
    } finally {
      if (temp.existsSync()) await temp.delete();
    }
    await look();
    if (!PinNotebookFiles.directoryOf('/$name').existsSync()) {
      throw FileSystemException('It is not ready yet: try again', name);
    }
    return '/$name';
  }

  /// A name for a file at the top of the library that nothing there has.
  String _freeName(String base) {
    final library = _library!;
    var name = '$base${NotebookDirectory.extension}';
    for (
      var n = 2;
      library.fileAt(name).existsSync() ||
          PinNotebookFiles.directoryOf('/$name').existsSync();
      n++
    ) {
      name = '$base ($n)${NotebookDirectory.extension}';
    }
    return name;
  }

  /// Tries once more to write the [unwritten].
  void writeAgain() {
    for (final folder in _unwritten.values.toList()) {
      unawaited(_writeOutside(folder));
    }
  }

  Future<void> _writeOutside(Directory folder) async {
    final file = _outside!.fileOf(folder)?.path ?? folder.path;
    var isDone = false;
    try {
      // Twice: somebody may have written something during the first.
      isDone = await _outside!.write(folder) && await _outside!.write(folder);
    } on Object catch (e, st) {
      log.warning('$file is not written', e, st);
    }
    if (isDone) {
      if (_unwritten.remove(file) != null) notifyListeners();
    } else {
      _unwritten[file] = folder;
      notifyListeners();
      _nextOutside ??= Timer(_retryOutside, () {
        _nextOutside = null;
        writeAgain();
      });
    }
  }

  void _onClosed(Directory folder) {
    if (_outside!.has(folder)) {
      // It closes what it opened to write it: no reason to write again.
      if (_outside!.isUsing(folder)) return;
      unawaited(_writeOutside(folder));
      return;
    }
    if (!p.isWithin(_library!.folders.path, folder.path)) return;
    if (_library!.isUsing(folder)) {
      // Somebody may have written something and closed it meanwhile.
      soon(_retry);
      return;
    }
    unawaited(
      _library!
          .write(folder)
          .then(
            (isDone) {
              if (!isDone) soon(_firstRetry);
            },
            onError: (Object e, StackTrace st) {
              log.warning('The file of ${folder.path} is not written', e, st);
              soon(_firstRetry);
            },
          ),
    );
  }

  /// Looks at the library [delay] from now, or before.
  void soon([Duration delay = _afterChange]) {
    if (_library == null) return;
    if ((_next?.isActive ?? false) && delay > Duration.zero) return;
    _next?.cancel();
    _next = Timer(delay, () => unawaited(look()));
  }

  /// Makes files and folders the same. Never throws.
  ///
  /// Whatever was there when it is called has been seen when it completes: if
  /// it is already being done, it is done once more.
  Future<void> look() {
    if (_library == null) return Future.value();
    if (_running case final running?) {
      return _following ??= running.then((_) {
        _following = null;
        return look();
      });
    }
    return _running = _look().whenComplete(() => _running = null);
  }

  Future<void> _look() async {
    final library = _library!
      ..files = Directory(p.normalize(FileManager.documentsDirectory));
    var isOver = false;
    try {
      isOver = await library.look();
    } on Object catch (e, st) {
      log.warning('Cannot look at the library', e, st);
    }
    if (library.takeAgain()) {
      soon(Duration.zero);
    } else if (isOver) {
      _retry = _firstRetry;
    } else {
      soon(_retry);
      _retry = _retry * 2 > _lastRetry ? _lastRetry : _retry * 2;
    }
    _setVanished([for (final path in library.vanished) '/$path']);
  }

  void _setVanished(List<String> paths) {
    if (paths.isEmpty && _vanished.isEmpty) return;
    _vanished = paths;
    notifyListeners();
  }

  /// The answer about those [vanished]: deletes them, or writes them again.
  Future<void> settleVanished({required bool delete}) async {
    _setVanished(const []);
    try {
      await _library?.settleVanished(delete: delete);
    } on Object catch (e, st) {
      log.warning('Not done for what vanished', e, st);
    }
    soon();
  }

  /// Completes when the files asked so far are written.
  Future<void> get idle => _library?.idle ?? Future.value();

  /// Runs [action], which moves things in the library, while nothing else
  /// does.
  Future<T> exclusive<T>(Future<T> Function() action) async {
    final library = _library;
    if (library == null) return action();
    try {
      return await library.exclusive(action);
    } finally {
      soon();
    }
  }

  /// To be called after the notebook at [path] went to the trash.
  Future<void> deleteFile(String path) async =>
      _library?.deleteFile(path.replaceFirst('/', ''));

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        // Not everywhere the system says what happened meanwhile.
        soon(Duration.zero);
      case AppLifecycleState.hidden:
        unawaited(
          pinNotebookStore
              .flushAll()
              .catchError((_) {})
              .then((_) => _writeAll()),
        );
      case AppLifecycleState.paused ||
          AppLifecycleState.inactive ||
          AppLifecycleState.detached:
    }
  }

  /// Back to folders only, for tests.
  @visibleForTesting
  Future<void> stop() async {
    _next?.cancel();
    _nextOutside?.cancel();
    _nextOutside = null;
    _ticker?.cancel();
    await _writes?.cancel();
    pinNotebookStore.onClosed.remove(_onClosed);
    WidgetsBinding.instance.removeObserver(this);
    PinLibrary.workDirectory = null;
    _library = null;
    _outside = null;
    _unwritten.clear();
    _vanished = const [];
  }
}
