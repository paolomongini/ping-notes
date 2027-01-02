import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/nextcloud/nextcloud_client_extension.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_files.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/outside_files.dart';
import 'package:ping_notes/pin/sync/deletions.dart';
import 'package:ping_notes/pin/sync/library_sync.dart';
import 'package:ping_notes/pin/sync/nextcloud_remote.dart';
import 'package:ping_notes/pin/sync/notebook_sync.dart';
import 'package:ping_notes/pin/sync/remote_store.dart';
import 'package:ping_notes/pin/sync/sync_mode.dart';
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

  /// By the user.
  paused,
}

/// What the symbol of a single notebook says.
enum SyncMark {
  /// The server has all of it.
  synced,
  syncing,

  /// Something in it cannot get to the server.
  problem,

  /// It waits for the notebook to be closed, or for the end of a pause.
  held,

  /// Nothing of it is missing, as far as is known, but the server cannot be
  /// reached.
  offline,
}

/// One line of the list of what goes on. [path] is that of the library.
typedef SyncItem = ({
  String path,
  SyncItemKind kind,
  String? message,
  DateTime? time,
});

enum SyncItemKind { syncing, held, deleting, problem, sent, received, deleted }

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

  // Notebooks by library path.

  /// With something that the server has not.
  final _pending = <String>{};
  final _sending = <String>{};

  /// As they are on the server.
  final _synced = <String>{};

  /// Being exchanged now.
  final _active = <String>{};

  /// What is wrong with them, and which were found wrong in this pass.
  final _failed = <String, String>{};
  final _failedNow = <String>{};

  /// Deleted here, which the server does not know yet: by id.
  final _deleting = <String, String>{};

  final _recent = <SyncItem>[];
  static const _maxRecent = 30;

  /// Whether the last try did not get to the server.
  var _unreachable = false;

  /// What to show for the notebook at [path]; null if nobody is logged in.
  ({SyncMark mark, String message})? markOf(
    String path, {
    bool hasUnsavedChanges = false,
  }) {
    if (_status == SyncStatus.off) return null;
    if (_failed[path] case final message?) {
      return (mark: SyncMark.problem, message: message);
    }
    if (isPaused) return (mark: SyncMark.held, message: pauseMessage);
    final isPending = hasUnsavedChanges || _pending.contains(path);
    if (_unreachable) {
      return (
        mark: isPending ? SyncMark.problem : SyncMark.offline,
        message: _message ?? 'Not connected',
      );
    }
    if (isPending && !_active.contains(path) && _isHeld(path)) {
      return (mark: SyncMark.held, message: 'Synced when you close it');
    }
    return isPending || _active.contains(path) || !_synced.contains(path)
        ? (mark: SyncMark.syncing, message: 'Syncing')
        : (mark: SyncMark.synced, message: 'Connected');
  }

  /// What is on its way or cannot go.
  List<SyncItem> get current => [
    for (final MapEntry(key: path, value: message) in _failed.entries)
      (path: path, kind: .problem, message: message, time: null),
    for (final path in _deleting.values)
      (path: path, kind: .deleting, message: null, time: null),
    for (final path in {..._active, ..._pending})
      if (!_failed.containsKey(path))
        (
          path: path,
          kind: !_active.contains(path) && (isPaused || _isHeld(path))
              ? .held
              : .syncing,
          message: null,
          time: null,
        ),
  ];

  /// What was exchanged since the app started, the last first.
  List<SyncItem> get recent => _recent.reversed.toList();

  void _add(String path, SyncItemKind kind) {
    _recent
      ..removeWhere((item) => item.path == path)
      ..add((path: path, kind: kind, message: null, time: DateTime.now()));
    if (_recent.length > _maxRecent) _recent.removeAt(0);
  }

  void _forget(String path) {
    _pending.remove(path);
    _synced.remove(path);
    _active.remove(path);
    _failed.remove(path);
  }

  void _onStep(Directory root, SyncStep step, [Object? error]) {
    final path = PinLibrary.relativePath(root);
    final wasActive = _active.remove(path);
    var changed = wasActive;
    switch (step) {
      case .working:
        _active.add(path);
        changed = !wasActive;
        _showWork();
      case .same || .sent || .received:
        changed |= _synced.add(path);
        changed |= _failed.remove(path) != null;
        if (step == .sent) _add(path, .sent);
        if (step == .received) _add(path, .received);
      case .deleted:
        _forget(path);
        _add(path, .deleted);
        changed = true;
      case .waiting:
        break;
      case .failed:
        final message = messageFor(error!);
        _failedNow.add(path);
        changed |= _failed[path] != message;
        _failed[path] = message;
    }
    if (changed) notifyListeners();
  }

  void _showWork() {
    if (_running == null) return;
    _shown ??= Timer(const Duration(milliseconds: 400), () {
      if (_status == SyncStatus.idle) _set(SyncStatus.working, _progress);
    });
  }

  static String _pathOf(SyncState state) => [
    '',
    if (state.folderHere.isNotEmpty) state.folderHere,
    '${state.title}${NotebookDirectory.extension}',
  ].join('/');

  void _onDeletion(SyncState state, {required bool done}) {
    final path = _deleting.remove(state.head.manifest.id);
    if (done) _add(path ?? _pathOf(state), .deleted);
    notifyListeners();
  }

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

  // ---- When ----

  /// Whether this pass also takes the notebooks that wait to be closed, and
  /// whether the next one has to: what is asked during a pass is for the next.
  var _evenOpen = false, _evenOpenNext = false;

  /// Whether the notebook at [path] waits to be closed.
  bool _isHeld(String path) =>
      stows.pinSyncMode.value == SyncMode.onClose &&
      !_evenOpen &&
      pinNotebookStore.isOpen(PinNotebookFiles.directoryOf(path));

  /// Lets go of what was waiting, or not any more.
  void setMode(SyncMode mode) {
    stows.pinSyncMode.value = mode;
    notifyListeners();
    soon();
  }

  static const _forever = -1;
  Timer? _resume;

  bool get isPaused {
    final until = stows.pinSyncPausedUntil.value;
    return until == _forever || until > DateTime.now().millisecondsSinceEpoch;
  }

  String get pauseMessage {
    final until = stows.pinSyncPausedUntil.value;
    if (until == _forever) return 'Paused';
    final time = DateTime.fromMillisecondsSinceEpoch(until);
    final now = DateTime.now();
    final isToday =
        time.day == now.day && time.difference(now) < const Duration(days: 1);
    return 'Paused until '
        '${(isToday ? DateFormat.Hm() : DateFormat('EEE HH:mm')).format(time)}';
  }

  /// Exchanges nothing for [time], or until [resume] if it is null. What is
  /// written meanwhile goes afterwards.
  void pause([Duration? time]) {
    stows.pinSyncPausedUntil.value = time == null
        ? _forever
        : DateTime.now().add(time).millisecondsSinceEpoch;
    _checkPause();
  }

  void resume() {
    stows.pinSyncPausedUntil.value = 0;
    _checkPause();
  }

  /// Makes things be as the pause says: it may have begun, or be over.
  void _checkPause() {
    _resume?.cancel();
    _resume = null;
    final isPaused = this.isPaused;
    _library?.isPaused = isPaused;
    if (!stows.loggedIn) return;
    if (isPaused) {
      _next?.cancel();
      _next = null;
      final until = stows.pinSyncPausedUntil.value;
      if (until != _forever) {
        _resume = Timer(
          DateTime.fromMillisecondsSinceEpoch(until)
                  .difference(DateTime.now()) +
              const Duration(milliseconds: 50),
          _checkPause,
        );
      }
      _set(SyncStatus.paused, pauseMessage);
    } else if (_status == SyncStatus.paused) {
      stows.pinSyncPausedUntil.value = 0;
      _look();
    }
  }

  /// Begins, or waits for somebody to log in.
  Future<void> start() async {
    await Future.wait([
      stows.url.waitUntilRead(),
      stows.username.waitUntilRead(),
      stows.ncPassword.waitUntilRead(),
      stows.pinSyncMode.waitUntilRead(),
      stows.pinSyncPausedUntil.waitUntilRead(),
    ]);
    for (final stow in [stows.url, stows.username, stows.ncPassword]) {
      stow.addListener(_onAccount);
    }
    WidgetsBinding.instance.addObserver(this);
    pinNotebookStore
      ..onSaved = _onSaved
      ..onClosed.add(_onClosed);
    FileManager.fileWriteStream.stream.listen((_) => soon(_afterSave));
    _ticker = Timer.periodic(_every, (_) {
      // A timer may be late after the computer was asleep.
      if (_status == SyncStatus.paused) _checkPause();
      if (_visible && _status != SyncStatus.waiting) soon();
    });
    _onAccount();
    // Also for who never logs in.
    unawaited(PinNotebookFiles.expireTrash());
  }

  /// Another account, or none: the three values change one after the other.
  void _onAccount() {
    _library?.stop();
    _library = null;
    _retry = null;
    _checked = false;
    _unreachable = false;
    for (final paths in [_pending, _synced, _active]) {
      paths.clear();
    }
    _failed.clear();
    _deleting.clear();
    _recent.clear();
    _next?.cancel();
    _next = null;
    _set(stows.loggedIn ? SyncStatus.working : SyncStatus.off, 'Syncing…');
    if (stows.loggedIn) soon(const Duration(milliseconds: 500));
    if (isPaused) _checkPause();
  }

  /// Exchanges everything that changed, [delay] from now or before.
  void soon([Duration delay = Duration.zero]) {
    if (!stows.loggedIn || isPaused) return;
    final pending = _next;
    if (pending != null && pending.isActive && delay > Duration.zero) return;
    pending?.cancel();
    _next = Timer(delay, () => unawaited(run()));
  }

  /// Asked by the user: now, whatever went wrong before, and also what is
  /// open. A pause stays.
  void now() {
    _evenOpenNext = true;
    _look();
  }

  void _look() {
    if (!stows.loggedIn || isPaused) return;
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
    if (_paused > 0 || isPaused) return;
    LibrarySync? library;
    _evenOpen = _evenOpenNext;
    _evenOpenNext = false;
    var isDone = false;
    _progress = 'Syncing…';
    _failedNow.clear();
    if (!_checked) _set(SyncStatus.working, _progress);
    try {
      library = await _current();
      await library.pass();
      if (!identical(library, _library) || isPaused) return;
      _retry = null;
      _unreachable = false;
      _failed.removeWhere((path, _) => !_failedNow.contains(path));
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
            (path) =>
                !_saved.containsKey(path) &&
                !_sending.contains(path) &&
                !_isHeld(path),
          );
        }
        isDone = true;
        _status = SyncStatus.idle;
        _message = null;
        notifyListeners();
      }
    } on SyncStoppedException {
      // Another account, or a pause.
      _active.clear();
      notifyListeners();
    } on Object catch (e, st) {
      if (library != null && !identical(library, _library) || isPaused) return;
      log.warning('Sync failed: $e', e, st);
      final wait = _retry = switch (_retry) {
        null => _firstRetry,
        final last => Duration(
          seconds: min(last.inSeconds * 2, _lastRetry.inSeconds),
        ),
      };
      _next?.cancel();
      _next = Timer(wait, () => unawaited(run()));
      _unreachable = true;
      _active.clear();
      _status = SyncStatus.waiting;
      _message = messageFor(e);
      notifyListeners();
    } finally {
      if (!isDone && _evenOpen) _evenOpenNext = true;
      _evenOpen = false;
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
    final folder = Directory(PinLibrary.notebooksDirectory);
    final known = _library;
    if (known != null && known.library.path == folder.path) return known;
    known?.stop();
    final device = await _deviceName();
    final deletions = await _deletionsHere();
    // Logged out, or something else began, in the meantime.
    if (!stows.loggedIn || _paused > 0) throw SyncStoppedException();
    final server = '${stows.username.value} ${stows.url.value}';
    for (final state in await deletions.read()) {
      if (state.server != server) continue;
      _deleting.putIfAbsent(state.head.manifest.id, () => _pathOf(state));
    }
    if (!stows.loggedIn || _paused > 0) throw SyncStoppedException();
    return _library = LibrarySync(
      library: folder,
      store: pinNotebookStore,
      deletions: deletions,
      onPlaced: _onPlaced,
      onStep: _onStep,
      onDeletion: _onDeletion,
      isHeld: (root) => _isHeld(PinLibrary.relativePath(root)),
      onProgress: (done, total) {
        _progress = 'Syncing: $done of $total notebooks';
        if (_status == SyncStatus.working) _set(_status, _progress);
      },
      sync: NotebookSync(
        server: server,
        device: device,
        remote: NextcloudRemote(
          server: Uri.parse(stows.url.value),
          user: stows.username.value,
          password: stows.ncPassword.value,
          client: NextcloudClientExtension.newHttpClient(),
        ),
      ),
    )..isPaused = isPaused;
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
    final path = PinLibrary.relativePath(root);
    // Only the library is on the server.
    if (OutsideFiles.isOutside(path)) return;
    if (_pending.add(path)) notifyListeners();
    if (!_isHeld(path)) _sendSoon(root, _afterSave);
  }

  void _onClosed(Directory root) {
    final path = PinLibrary.relativePath(root);
    // Also the synchronization opens and closes them.
    if (_sending.contains(path) || _active.contains(path)) return;
    if (_pending.contains(path)) _sendSoon(root, Duration.zero);
  }

  void _sendSoon(Directory root, Duration delay) {
    final path = PinLibrary.relativePath(root);
    if (_saved.containsKey(path)) return;
    _saved[path] = Timer(delay, () {
      _saved.remove(path);
      unawaited(_send(root));
    });
  }

  Future<void> _send(Directory root) async {
    final library = _library;
    final path = PinLibrary.relativePath(root);
    if (library == null ||
        _status == SyncStatus.waiting ||
        isPaused ||
        _isHeld(path)) {
      return;
    }
    _sending.add(path);
    try {
      await library.exchange(root);
      if (library.isWaiting || library.problems.isNotEmpty) {
        soon(_afterSave);
      } else if (!_saved.containsKey(path)) {
        _pending.remove(path);
        notifyListeners();
      }
    } on Object catch (e) {
      // The next pass says what is wrong.
      log.fine('Not sent: $e');
      if (_active.remove(path)) notifyListeners();
      soon();
    } finally {
      _sending.remove(path);
    }
  }

  /// The notebook at [path] went away from there, or another took its place.
  void forget(String path) {
    _forget(path);
    if (_status != SyncStatus.off) notifyListeners();
  }

  /// Something was written in the background: shown by the library screens.
  void _onPlaced(Directory? from, Directory? to) {
    _show(from, to);
    // The files follow.
    pinFiles.soon();
  }

  /// The same for what was found in the files of the library.
  void placed(Directory? from, Directory to) {
    _show(from, to);
    soon(_afterSave);
  }

  void _show(Directory? from, Directory? to) {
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
      _synced.clear();
      _active.clear();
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
    final noted = await (await _deletionsHere()).add(notebook);
    if (noted == null || !stows.loggedIn) return;
    _deleting[noted.head.manifest.id] = PinLibrary.relativePath(notebook);
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _checkPause();
        if (!_visible) _look();
        _visible = true;
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        // The system may stop the app in a moment.
        if (_visible) {
          // Whoever leaves the app may go on elsewhere.
          _evenOpenNext = true;
          unawaited(pinNotebookStore.flushAll().then((_) => soon()));
        }
        _visible = false;
      case AppLifecycleState.inactive || AppLifecycleState.detached:
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _resume?.cancel();
    _next?.cancel();
    for (final timer in _saved.values) {
      timer.cancel();
    }
    _library?.stop();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
