import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/history/notebook_history.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// Saves an [OpenNotebook] to its [NotebookDirectory] a short while after
/// the last change, and on [flush].
///
/// A save writes the changed pages (new immutable files), then commits a new
/// manifest. Only one save runs at a time. If a save fails, the changes stay
/// marked unsaved and the next change or [flush] tries again: nothing is
/// dropped.
///
/// Before the first save of every slot of time, the state on disk is kept in
/// the notebook's history.
class NotebookSaver {
  new({
    required this.notebook,
    required this.directory,
    required this._committed,
    required this.registry,
    this.delay = const Duration(seconds: 2),
    this.now = DateTime.now,
    this.onSaved,
  }) {
    // OpenNotebook notifies on every edit, page content included.
    notebook.addListener(_onChange);
  }

  static final log = Logger('NotebookSaver');

  final OpenNotebook notebook;
  final NotebookDirectory directory;
  final ElementRegistry registry;

  /// Wait this long after the last change before saving.
  final Duration delay;

  final DateTime Function() now;

  final void Function()? onSaved;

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

  /// Saves, then keeps that state in the history whatever the slot, so that
  /// what comes next can be taken back. Throws if it cannot be kept.
  Future<void> checkpoint() {
    flush().ignore();
    final run = _running.then((_) async {
      if (notebook.readOnly) return;
      if (lastError.value case final error?) throw error;
      await _keepCommitted();
    });
    _running = run.catchError((_) {});
    return run;
  }

  /// Replaces what is on disk, and the model, with what [change] makes of it:
  /// a merge with another device. Its page files must already be written.
  ///
  /// Returns false, with nothing changed, if something was written here
  /// meanwhile or [canApply] says no: ask again. What was there is kept in
  /// the history first.
  Future<bool> takeIn(
    Future<Manifest> Function(Manifest committed) change, {
    bool Function()? canApply,
  }) {
    flush().ignore();
    final run = _running.then((_) async {
      if (lastError.value case final error?) throw error;
      if (!(canApply?.call() ?? true)) return false;
      final before = _committed;
      final next = await change(before);
      final pages = <String, PageData?>{
        for (final id in before.pages.keys)
          if (!next.pages.containsKey(id)) id: null,
        for (final MapEntry(key: id, value: entry) in next.pages.entries)
          if (before.pages[id]?.file != entry.file)
            id: await directory.readPage(id, entry, registry),
      };
      await _keepCommitted();
      if (_disposed ||
          notebook.hasUnsavedChanges ||
          !(canApply?.call() ?? true)) {
        return false;
      }
      // From here to the commit nothing waits: what is written later is
      // written over this. If the commit fails it is saved like any change.
      final outline = NotebookOutline.fromManifest(next);
      notebook.applyOutside(outline: outline, pages: pages);
      await directory.commit(next, previous: before);
      _committed = next;
      notebook.markSaved(
        savedPages: {
          for (final MapEntry(:key, :value) in pages.entries) key: ?value,
        },
        savedOutline: outline,
      );
      return true;
    });
    _running = run.then((_) {}, onError: (_) {});
    return run;
  }

  /// Completes when the saves and cleanups asked so far are over.
  Future<void> get idle => _running;

  /// Cleans up the files no longer used, after the saves already asked.
  Future<void> tidy() => _running = _running.then((_) => _tidy());

  Future<void> _tidy() async {
    if (notebook.readOnly) return;
    try {
      final (:deleted, :archived) = await directory.history.tidy(_committed);
      if (deleted.isNotEmpty) log.info('Cleaned up $deleted');
      if (archived.isNotEmpty) log.fine('Only in the history now: $archived');
    } on Object catch (e, st) {
      // Only space on disk: the notebook is fine, and the next time retries.
      log.warning('Could not clean up ${notebook.outline.id}', e, st);
    }
  }

  Future<void> _keepCommitted() async =>
      directory.history.add(_committed, _committedAt());

  /// Notebooks from before format 3 do not say when they were saved.
  DateTime _committedAt() =>
      _committed.savedAt ?? directory.manifestFile.lastModifiedSync();

  /// Keeps the state about to be replaced by [next] if it is the last of its
  /// slot, or if it has versions of a page in doubt that [next] has not: they
  /// may be the only copy of what a device wrote.
  /// A problem here must not stop the new changes from being saved.
  Future<bool> _keepForHistory(Manifest next, DateTime time) async {
    try {
      final versions = {
        for (final entry in _committed.pages.values) ...?entry.conflict?.files,
      };
      if (!NotebookHistory.startsNewSlot(_committedAt(), time) &&
          next.pageFiles.containsAll(versions)) {
        return false;
      }
      await _keepCommitted();
      return true;
    } on Object catch (e, st) {
      log.warning('No history point for ${notebook.outline.id}', e, st);
      return false;
    }
  }

  Future<void> _save() async {
    if (notebook.readOnly || !notebook.hasUnsavedChanges) return;

    final outline = notebook.outline;
    final time = now().toUtc();
    var kept = false;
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
        savedAt: time,
      );
      kept = await _keepForHistory(manifest, time);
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

    onSaved?.call();
    if (kept) await _tidy();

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
