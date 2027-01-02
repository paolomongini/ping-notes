import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/nextcloud/nextcloud_client_extension.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/sync/deletions.dart';
import 'package:ping_notes/pin/sync/library_sync.dart';
import 'package:ping_notes/pin/sync/nextcloud_remote.dart';
import 'package:ping_notes/pin/sync/notebook_sync.dart';
import 'package:ping_notes/pin/sync/remote_store.dart';
import 'package:ping_notes/pin/sync/sync_state.dart';

/// The synchronization of the whole app.
final pinSync = PinSync();

enum SyncStatus {
  /// Nobody is logged in.
  off,
  idle,
  working,

  /// Something went wrong: it tries again by itself.
  waiting,
}

/// Decides when the library is exchanged with the server: a few seconds after
/// something changes here, and regularly to see what changed there.
class PinSync extends ChangeNotifier with WidgetsBindingObserver {
  static final log = Logger('PinSync');

  /// How often to look for news while the app is in sight.
  static const _every = Duration(seconds: 30);

  /// From a save to sending it. Saves wait 2 s after the last change.
  static const _afterSave = Duration(seconds: 3);
  static const _firstRetry = Duration(seconds: 10);
  static const _lastRetry = Duration(minutes: 5);

  LibrarySync? _library;
  Deletions? _deletions;
  Timer? _ticker, _next;
  Future<void>? _running;
  var _again = false;
  var _visible = true;
  Duration? _retry;

  SyncStatus get status => _status;
  var _status = SyncStatus.off;

  /// How it is going, in words.
  String? get message => _message;
  String? _message;

  /// Whether the server was seen to have everything since the login.
  var _checked = false;

  /// Notebooks with something that the server has not, by folder.
  final _pending = <String>{};
  final _sending = <String>{};

  /// Whether something written in [notebook] is not on the server yet.
  bool isPending(Directory notebook) => _pending.contains(notebook.path);

  /// How far the pass going on is.
  String? _progress;

  /// What goes on in a moment is not worth showing.
  Timer? _shown;

  void _set(SyncStatus status, [String? message]) {
    if (_status == status && _message == message) return;
    _status = status;
    _message = message;
    notifyListeners();
  }

  Future<Deletions> _deletionsHere() async => _deletions ??= Deletions(
    File(
      p.join(
        (await getApplicationSupportDirectory()).path,
        'pin_deletions.json',
      ),
    ),
  );

  /// Begins, or waits for somebody to log in.
  Future<void> start() async {
    await Future.wait([
      stows.url.waitUntilRead(),
      stows.username.waitUntilRead(),
      stows.ncPassword.waitUntilRead(),
    ]);
    for (final stow in [stows.url, stows.username, stows.ncPassword]) {
      stow.addListener(_onAccount);
    }
    WidgetsBinding.instance.addObserver(this);
    pinNotebookStore.onSaved = _onSaved;
    FileManager.fileWriteStream.stream.listen((_) => soon(_afterSave));
    _ticker = Timer.periodic(_every, (_) {
      if (_visible && _status != SyncStatus.waiting) soon();
    });
    _onAccount();
  }

  /// Another account, or none: the three values change one after the other.
  void _onAccount() {
    _library?.stop();
    _library = null;
    _retry = null;
    _checked = false;
    _pending.clear();
    _next?.cancel();
    _next = null;
    _set(stows.loggedIn ? SyncStatus.working : SyncStatus.off, 'Syncing…');
    if (stows.loggedIn) soon(const Duration(milliseconds: 500));
  }

  /// Exchanges everything that changed, [delay] from now or before.
  void soon([Duration delay = Duration.zero]) {
    if (!stows.loggedIn) return;
    final pending = _next;
    if (pending != null && pending.isActive && delay > Duration.zero) return;
    pending?.cancel();
    _next = Timer(delay, () => unawaited(run()));
  }

  /// Asked by the user: now, whatever went wrong before.
  void now() {
    if (!stows.loggedIn) return;
    _retry = null;
    _set(SyncStatus.working, 'Syncing…');
    soon();
  }

  /// Exchanges everything that changed. Never throws.
  Future<void> run() {
    if (_running case final running?) {
      _again = true;
      return running;
    }
    return _running = _run().whenComplete(() {
      _running = null;
      if (!_again) return;
      _again = false;
      soon();
    });
  }

  Future<void> _run() async {
    if (!stows.loggedIn) return;
    if (_paused > 0) return;
    LibrarySync? library;
    _progress = 'Syncing…';
    if (!_checked) _set(SyncStatus.working, _progress);
    try {
      library = await _current();
      await library.pass();
      if (!identical(library, _library)) return;
      _retry = null;
      if (library.problems.entries.firstOrNull case final problem?) {
        _set(
          SyncStatus.waiting,
          '“${problem.key}” is not synced: ${messageFor(problem.value)}',
        );
        if (!(_next?.isActive ?? false)) soon(_every);
      } else {
        _checked = true;
        if (library.isWaiting) {
          soon(_afterSave);
        } else {
          _pending.removeWhere(
            (path) => !_saved.containsKey(path) && !_sending.contains(path),
          );
        }
        _status = SyncStatus.idle;
        _message = null;
        notifyListeners();
      }
    } on SyncStoppedException {
      // Another account.
    } on Object catch (e, st) {
      if (library != null && !identical(library, _library)) return;
      log.warning('Sync failed: $e', e, st);
      final wait = _retry = switch (_retry) {
        null => _firstRetry,
        final last => Duration(
          seconds: min(last.inSeconds * 2, _lastRetry.inSeconds),
        ),
      };
      _next?.cancel();
      _next = Timer(wait, () => unawaited(run()));
      _set(SyncStatus.waiting, messageFor(e));
    } finally {
      _shown?.cancel();
      _shown = null;
    }
  }

  static String messageFor(Object error) => switch (error) {
    RemoteRefusedException(isLoggedOut: true) =>
      'The server no longer accepts this login. Log out and in again.',
    RemoteRefusedException(isFull: true) => 'There is no space on the server.',
    RemoteRefusedException(isBusy: true) =>
      'The server is busy. Trying again in a while.',
    RemoteRefusedException(:final status) =>
      'The server answered with error $status.',
    NewerRemoteException() => 'It was written by a newer Ping. Update the app.',
    RemoteDamagedException() => 'A file on the server is missing or damaged.',
    RemoteChangedException() => 'Another device is writing it.',
    NotebookFormatException() => 'It cannot be read on this device.',
    FileSystemException(:final message) => '$message.',
    _ => 'The server cannot be reached. Your notes are saved on this device.',
  };

  /// That of the account and of the folder in use now.
  Future<LibrarySync> _current() async {
    final folder = Directory(p.normalize(FileManager.documentsDirectory));
    final known = _library;
    if (known != null && known.library.path == folder.path) return known;
    known?.stop();
    final device = await _deviceName();
    final deletions = await _deletionsHere();
    // Logged out, or something else began, in the meantime.
    if (!stows.loggedIn || _paused > 0) throw SyncStoppedException();
    return _library = LibrarySync(
      library: folder,
      store: pinNotebookStore,
      deletions: deletions,
      onPlaced: _onPlaced,
      onWork: () {
        if (_running == null) return;
        _shown ??= Timer(const Duration(milliseconds: 400), () {
          if (_status == SyncStatus.idle) {
            _set(SyncStatus.working, _progress);
          }
        });
      },
      onProgress: (done, total) {
        _progress = 'Syncing: $done of $total notebooks';
        if (_status == SyncStatus.working) _set(_status, _progress);
      },
      sync: NotebookSync(
        server: '${stows.username.value} ${stows.url.value}',
        device: device,
        remote: NextcloudRemote(
          server: Uri.parse(stows.url.value),
          user: stows.username.value,
          password: stows.ncPassword.value,
          client: NextcloudClientExtension.newHttpClient(),
        ),
      ),
    );
  }

  /// Shown beside the versions of a page in doubt. Not the name of the
  /// computer, which often says who it belongs to.
  static Future<String> _deviceName() async {
    try {
      if (Platform.isIOS) return (await DeviceInfoPlugin().iosInfo).model;
      if (Platform.isAndroid) {
        return (await DeviceInfoPlugin().androidInfo).model;
      }
    } on Object catch (e) {
      log.info('No name for this device', e);
    }
    return switch (Platform.operatingSystem) {
      'linux' => 'Linux',
      'windows' => 'Windows',
      'macos' => 'Mac',
      'ios' => 'iPad',
      final other => other,
    };
  }

  // ---- What happens in the app ----

  final _saved = <String, Timer>{};

  /// Only that notebook, without looking for anything else.
  void _onSaved(Directory root) {
    if (!stows.loggedIn) return;
    if (_pending.add(root.path)) notifyListeners();
    if (_saved.containsKey(root.path)) return;
    _saved[root.path] = Timer(_afterSave, () {
      _saved.remove(root.path);
      unawaited(_send(root));
    });
  }

  Future<void> _send(Directory root) async {
    final library = _library;
    if (library == null || _status == SyncStatus.waiting) return;
    _sending.add(root.path);
    try {
      await library.exchange(root);
      if (library.isWaiting || library.problems.isNotEmpty) {
        soon(_afterSave);
      } else if (!_saved.containsKey(root.path)) {
        _pending.remove(root.path);
        notifyListeners();
      }
    } on Object catch (e) {
      // The next pass says what is wrong.
      log.fine('Not sent: $e');
      soon();
    } finally {
      _sending.remove(root.path);
    }
  }

  /// Something was written in the background: shown by the library screens.
  void _onPlaced(Directory? from, Directory? to) {
    if (from?.path != to?.path) {
      PinNotebookFiles.placed(
        from == null ? null : PinLibrary.relativePath(from),
        to == null ? null : PinLibrary.relativePath(to),
      );
    }
    if (to != null && from?.path != to.path && from != null) return;
    if (to != null)
      unawaited(PinLibrary.updateThumbnail(NotebookDirectory(to)));
  }

  /// Runs [action], which renames, moves or deletes [notebook], while nothing
  /// is exchanged for it.
  Future<T> hold<T>(Directory notebook, Future<T> Function() action) =>
      _library?.hold(notebook, action) ?? action();

  var _paused = 0;

  /// Runs [action], which moves many notebooks at once, while nothing at all
  /// is exchanged.
  Future<T> pausedWhile<T>(Future<T> Function() action) async {
    _paused++;
    try {
      final library = _library;
      library?.stop();
      _library = null;
      await _running;
      await library?.idle;
      return await action();
    } finally {
      _paused--;
      soon();
    }
  }

  /// To be called before [notebook] is deleted by the user.
  Future<void> noteDeleted(Directory notebook) async {
    // Never on a server.
    if (!SyncState.fileIn(notebook).existsSync()) return;
    await (await _deletionsHere()).add(notebook);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        if (!_visible) now();
        _visible = true;
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        // The system may stop the app in a moment.
        if (_visible) {
          unawaited(pinNotebookStore.flushAll().then((_) => soon()));
        }
        _visible = false;
      case AppLifecycleState.inactive || AppLifecycleState.detached:
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _next?.cancel();
    for (final timer in _saved.values) {
      timer.cancel();
    }
    _library?.stop();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
