import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// Saves an [OpenNotebook] to its [NotebookDirectory] a short while after
/// the last change, and on [flush].
///
/// A save writes the changed pages (new immutable files), then commits a new
/// manifest. Only one save runs at a time. If a save fails, the changes stay
/// marked unsaved and the next change or [flush] tries again: nothing is
/// dropped.
class NotebookSaver {
  new({
    required this.notebook,
    required this.directory,
    required this._committed,
    this.delay = const Duration(seconds: 2),
  }) {
    // OpenNotebook notifies on every edit, page content included.
    notebook.addListener(_onChange);
  }

  static final log = Logger('NotebookSaver');

  final OpenNotebook notebook;
  final NotebookDirectory directory;

  /// Wait this long after the last change before saving.
  final Duration delay;

  Manifest _committed;

  /// The manifest currently on disk.
  Manifest get committed => _committed;

  /// The error of the last failed save, cleared by the next successful one.
  final lastError = ValueNotifier<Object?>(null);

  Timer? _timer;
  Future<void> _running = Future.value();
  var _disposed = false;

  void _onChange() {
    if (!notebook.hasUnsavedChanges || notebook.readOnly || _disposed) return;
    _timer?.cancel();
    // A failed background save is reported through [lastError] and the log;
    // the changes stay unsaved and the next change retries.
    _timer = Timer(delay, () => flush().ignore());
  }

  /// Saves now and completes when everything changed so far is on disk.
  /// Throws if the save fails (the changes remain unsaved).
  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    final run = _running.then((_) => _save());
    // Keep the queue alive even if this save fails.
    _running = run.catchError((_) {});
    return run;
  }

  Future<void> _save() async {
    if (notebook.readOnly || !notebook.hasUnsavedChanges) return;

    final outline = notebook.outline;
    final pages = <String, PageData>{
      for (final id in notebook.dirtyPages) id: notebook.loadedPage(id)!,
    };

    try {
      final files = <String, String>{
        for (final MapEntry(:key, :value) in _committed.pages.entries)
          key: value.file,
      };
      final sizes = <String, PageSize>{
        for (final MapEntry(:key, :value) in _committed.pages.entries)
          if (value.size != null) key: value.size!,
      };
      // Record the real size of every page read so far, so manifests from
      // before sizes were stored fill in over time.
      for (final id in outline.allPageIds) {
        if (notebook.loadedPage(id) case final loaded?) sizes[id] = loaded.size;
      }
      for (final MapEntry(key: id, value: page) in pages.entries) {
        files[id] = await directory.writePage(page);
        sizes[id] = page.size;
      }
      final manifest = outline.toManifest(
        files: files,
        sizes: sizes,
        revision: _committed.revision + 1,
        parentRevisionHash: _committed.revisionHash,
      );
      await directory.commit(manifest, previous: _committed);
      _committed = manifest;
      notebook.markSaved(savedPages: pages, savedOutline: outline);
      lastError.value = null;
      log.fine('Saved ${outline.id} revision ${manifest.revision}');
    } catch (e, st) {
      log.severe('Save of ${outline.id} failed', e, st);
      lastError.value = e;
      rethrow;
    }

    // Changes made while saving get their own save.
    if (notebook.hasUnsavedChanges && !_disposed) _onChange();
  }

  /// Stops listening. Call [flush] first to keep pending changes.
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    notebook.removeListener(_onChange);
    lastError.dispose();
  }
}
