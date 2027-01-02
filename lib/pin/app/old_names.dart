import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

/// What the app was called before, and where its files are found under that
/// name. Notes and settings must survive the new one.
abstract final class OldNames {
  static final _log = Logger('OldNames');

  /// The folder of the notes, in the documents folder.
  static const notesFolder = 'Ping Notes';
  static const _oldNotesFolder = 'Saber';

  static const _oldAppId = 'com.adilhanney.saber';
  static const _settings = 'shared_preferences.json';

  /// The folder of the notes inside [documents].
  ///
  /// If there are notes in the old one it is renamed, but only where
  /// [documents] belongs to this app alone: elsewhere it may be that of the
  /// real Saber, and it is used as it is.
  static String notesFolderIn(String documents, {required bool isOnlyOurs}) {
    final now = Directory(p.join(documents, notesFolder));
    final before = Directory(p.join(documents, _oldNotesFolder));
    // A slash also on Windows, as the rest of the app expects.
    final nowPath = '$documents/$notesFolder';
    final beforePath = '$documents/$_oldNotesFolder';
    if (_hasFiles(now) || !_hasFiles(before)) return nowPath;
    if (!isOnlyOurs) return beforePath;
    try {
      // Empty, or it would not get here; this fails if it is not.
      if (now.existsSync()) now.deleteSync();
      before.renameSync(now.path);
      _log.info('The folder of the notes has its new name');
      return nowPath;
    } on FileSystemException catch (e, st) {
      _log.severe('The folder of the notes keeps its old name: $e', e, st);
      return _hasFiles(now) ? nowPath : beforePath;
    }
  }

  static bool _hasFiles(Directory folder) {
    try {
      return folder.existsSync() && folder.listSync().isNotEmpty;
    } on FileSystemException {
      // It cannot be read: whatever is in it is not to be touched.
      return true;
    }
  }

  /// On Linux the settings are in a folder named after the app's id. Copies
  /// the old ones in [support], the first time. The old ones stay: they may
  /// be those of the real Saber.
  ///
  /// To be called before any setting is read.
  static void bringSettings(Directory support) {
    final before = File(p.join(support.parent.path, _oldAppId, _settings));
    final now = File(p.join(support.path, _settings));
    try {
      if (now.existsSync() || !before.existsSync()) return;
      support.createSync(recursive: true);
      // Whole or not at all.
      final copy = before.copySync('${now.path}.tmp');
      copy.renameSync(now.path);
      _log.info('Settings copied from the old folder');
    } on FileSystemException catch (e, st) {
      _log.severe('Cannot copy the old settings: $e', e, st);
    }
  }
}
