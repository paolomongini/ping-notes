import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/file_place.dart';
import 'package:ping_notes/pin/sync/sync_state.dart';

/// A past state of a notebook: a manifest it had, kept in `history/`.
@immutable
final class HistoryPoint {
  const new({required this.name, required this.time, required this.revision});

  /// File name inside `history/`.
  final String name;

  /// When that state was saved (UTC).
  final DateTime time;
  final int revision;

  static const _suffix = '.json.gz';
  static final _pattern = RegExp(
    r'^(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)Z-(\d+)-[0-9a-f]+\.json\.gz$',
  );

  factory of(Manifest manifest, DateTime time) {
    final utc = time.toUtc();
    String two(int n) => '$n'.padLeft(2, '0');
    final stamp =
        '${'${utc.year}'.padLeft(4, '0')}${two(utc.month)}${two(utc.day)}'
        'T${two(utc.hour)}${two(utc.minute)}${two(utc.second)}Z';
    final hash = manifest.revisionHash.substring(0, 8);
    return HistoryPoint(
      name: '$stamp-${manifest.revision}-$hash$_suffix',
      time: DateTime.utc(
        utc.year,
        utc.month,
        utc.day,
        utc.hour,
        utc.minute,
        utc.second,
      ),
      revision: manifest.revision,
    );
  }

  /// Null if [name] is not the name of a point.
  static HistoryPoint? tryParse(String name) {
    final match = _pattern.firstMatch(name);
    if (match == null) return null;
    int part(int group) => int.parse(match[group]!);
    return HistoryPoint(
      name: name,
      time: DateTime.utc(part(1), part(2), part(3), part(4), part(5), part(6)),
      revision: int.tryParse(match[7]!) ?? 0,
    );
  }

  @override
  bool operator ==(Object other) => other is HistoryPoint && other.name == name;

  @override
  int get hashCode => name.hashCode;
}

/// What happened to the page files in a [NotebookHistory.tidy].
typedef TidyResult = ({List<String> deleted, List<String> archived});

/// The past states of a notebook on disk.
///
/// ```text
/// history/<UTC time>-<revision>-<hash>.json.gz   a past manifest
/// history/pages/<page file>.gz                   pages only the past uses
/// ```
///
/// Page files are immutable, so a past state is only its manifest, plus the
/// page files it names that must not be deleted.
class NotebookHistory {
  new(this._root)
    : directory = Directory(p.join(_root.path, 'history')),
      _livePages = Directory(p.join(_root.path, 'pages'));

  static final log = Logger('NotebookHistory');

  /// Work is cut into slots this long; each keeps its last state.
  static const slot = Duration(minutes: 5);

  /// Every point younger than this is kept, then one a day…
  static const keepAll = Duration(hours: 24);

  /// …up to this age, then one a month.
  static const keepDaily = Duration(days: 30);

  final Directory _root;
  final Directory directory;
  final Directory _livePages;

  Directory get pagesDir => Directory(p.join(directory.path, 'pages'));
  File _file(HistoryPoint point) => File(p.join(directory.path, point.name));
  File _archived(String pageFile) =>
      File(p.join(pagesDir.path, '$pageFile.gz'));

  /// While it is above zero someone is looking at the past: [tidy] does
  /// nothing.
  var viewers = 0;

  /// Page files just received, that no manifest names yet.
  final arriving = <String>{};

  /// The page files of each point. Points never change.
  final _pageFiles = <String, Set<String>>{};

  /// Whether a commit at [now] starts a new slot, so that the state saved at
  /// [savedAt] must be kept. Also if the clock went back.
  static bool startsNewSlot(DateTime savedAt, DateTime now) {
    int slotOf(DateTime time) =>
        time.millisecondsSinceEpoch ~/ slot.inMilliseconds;
    return slotOf(savedAt) != slotOf(now);
  }

  /// Keeps [manifest], saved at [time]. Nothing to do if it is already here.
  Future<HistoryPoint> add(Manifest manifest, DateTime time) async {
    final point = HistoryPoint.of(manifest, time);
    final file = _file(point);
    if (!file.existsSync()) {
      await directory.create(recursive: true);
      await writeFileAtomically(file, gzip.encode(manifest.encode()));
    }
    return point;
  }

  /// Every point, the newest first.
  Future<List<HistoryPoint>> points() async {
    if (!directory.existsSync()) return [];
    final points = [
      await for (final entity in directory.list())
        if (entity is File) ?HistoryPoint.tryParse(p.basename(entity.path)),
    ];
    return points..sort(_newestFirst);
  }

  static int _newestFirst(HistoryPoint a, HistoryPoint b) {
    final byTime = b.time.compareTo(a.time);
    if (byTime != 0) return byTime;
    final byRevision = b.revision.compareTo(a.revision);
    return byRevision != 0 ? byRevision : b.name.compareTo(a.name);
  }

  /// Throws if the point is gone or damaged.
  Future<Manifest> read(HistoryPoint point) async =>
      Manifest.decode(gzip.decode(await _file(point).readAsBytes()));

  /// The content of a page file that only the past uses. Throws
  /// [FileSystemException] if it is not here.
  Future<List<int>> readPageFile(String pageFile) async =>
      gzip.decode(await _archived(pageFile).readAsBytes());

  bool hasPageFile(String pageFile) => _archived(pageFile).existsSync();

  /// The [points] that are too many: past the first day one a day is enough,
  /// past the first month one a month, always the last of it.
  ///
  /// Ages count from the newest point up to [now], and not from [now]: what
  /// was kept does not thin out while nobody works. Points after [now] were
  /// saved with a wrong clock: they stay, and make no other look old.
  static List<HistoryPoint> superfluous(
    Iterable<HistoryPoint> points,
    DateTime now,
  ) {
    final sorted = [...points]..sort(_newestFirst);
    final newest = sorted
        .where((point) => !point.time.isAfter(now))
        .firstOrNull
        ?.time;
    if (newest == null) return const [];
    final seen = <String>{};
    return [
      for (final point in sorted)
        if (newest.difference(point.time) case final age when age >= keepAll)
          if (!seen.add(_period(point.time.toLocal(), daily: age < keepDaily)))
            point,
    ];
  }

  static String _period(DateTime time, {required bool daily}) =>
      '${time.year}-${time.month}${daily ? '-${time.day}' : ''}';

  /// Thins out the past, then deletes the page files that neither [current]
  /// nor the past uses. Those only the past uses are compressed.
  ///
  /// Must not run together with a save: a page written and not yet committed
  /// would look unused. Deletes nothing if any point cannot be read, because
  /// what it needs is not known.
  Future<TidyResult> tidy(Manifest current) async {
    final result = (deleted: <String>[], archived: <String>[]);
    if (viewers > 0) return result;
    final points = await this.points();
    for (final point in points) {
      if (_pageFiles.containsKey(point.name)) continue;
      try {
        final manifest = await read(point);
        _pageFiles[point.name] = manifest.pageFiles;
      } on Object catch (e) {
        log.warning('Nothing cleaned up: ${point.name} cannot be read: $e');
        return result;
      }
    }
    if (viewers > 0) return result;
    final time = current.savedAt ?? DateTime.now();
    for (final point in superfluous(points, time)) {
      await _file(point).delete();
      _pageFiles.remove(point.name);
    }

    // What the last exchange with the server left, and what was last written to
    // the file, is where the next merge starts from.
    final Set<String> synced;
    try {
      final state = await SyncState.read(_root);
      final place = await FilePlace.read(_root);
      synced = {...?state?.pageFiles, ...?place?.manifest.pageFiles};
    } on Object catch (e) {
      log.warning(
        'Nothing cleaned up: where a merge starts from cannot be read: $e',
      );
      return result;
    }

    final now = {...current.pageFiles, ...synced, ...arriving};
    final past = {for (final files in _pageFiles.values) ...files};
    if (_livePages.existsSync()) {
      await for (final entity in _livePages.list()) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.endsWith(tempFileSuffix) || now.contains(name)) continue;
        if (past.contains(name)) {
          await _archive(entity);
          result.archived.add(name);
        } else {
          await entity.delete();
          result.deleted.add(name);
        }
      }
    }
    if (pagesDir.existsSync()) {
      await for (final entity in pagesDir.list()) {
        final name = p.basename(entity.path);
        if (entity is! File || !name.endsWith('.gz')) continue;
        final page = name.substring(0, name.length - 3);
        if (past.contains(page) || now.contains(page)) continue;
        await entity.delete();
        result.deleted.add(name);
      }
    }
    return result;
  }

  /// Compresses a page file, and deletes it only once the compressed one has
  /// been read back and is the same.
  Future<void> _archive(File page) async {
    final target = _archived(p.basename(page.path));
    final bytes = await page.readAsBytes();
    Future<bool> isGood() async {
      if (!target.existsSync()) return false;
      try {
        return listEquals(gzip.decode(await target.readAsBytes()), bytes);
      } on Object {
        return false;
      }
    }

    if (!await isGood()) {
      await pagesDir.create(recursive: true);
      await writeFileAtomically(target, gzip.encode(bytes));
      if (!await isGood()) {
        throw FileSystemException('Not written correctly', target.path);
      }
    }
    await page.delete();
  }
}
