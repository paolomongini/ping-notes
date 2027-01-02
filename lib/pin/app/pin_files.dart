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
import 'package:ping_notes/pin/storage/file_library.dart';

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

  /// How often the file of a notebook that stays open is written.
  static const _whileOpen = Duration(minutes: 5);

  FileLibrary? _library;
  Timer? _next, _ticker;
  StreamSubscription<FileOperation>? _writes;
  Duration _retry = _firstRetry;
  Future<void>? _running;
  var _again = false;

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
    _ticker = Timer.periodic(
      _whileOpen,
      (_) => unawaited(_library!.writeAll()),
    );
    soon(Duration.zero);
  }

  void _onClosed(Directory folder) {
    if (!p.isWithin(_library!.folders.path, folder.path)) return;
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
  Future<void> look() {
    if (_library == null) return Future.value();
    if (_running case final running?) {
      _again = true;
      return running;
    }
    return _running = _look().whenComplete(() {
      _running = null;
      if (!_again) return;
      _again = false;
      soon();
    });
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
              .then((_) => _library?.writeAll()),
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
    _ticker?.cancel();
    await _writes?.cancel();
    pinNotebookStore.onClosed.remove(_onClosed);
    WidgetsBinding.instance.removeObserver(this);
    PinLibrary.workDirectory = null;
    _library = null;
    _vanished = const [];
  }
}
