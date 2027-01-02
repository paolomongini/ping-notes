import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart'
    show
        ArchiveFile,
        CompressionType,
        InputFileStream,
        InputStream,
        OutputFileStream,
        ZipDecoder,
        ZipEncoder,
        getCrc32;
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/readable/notebook_markdown.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/sync/sync_head.dart';

/// The file is not a notebook, or too damaged to be one.
class PingFileException implements Exception {
  new(this.message, [this.cause]);
  final String message;
  final Object? cause;
  @override
  String toString() =>
      'PingFileException: $message${cause == null ? '' : ' ($cause)'}';
}

/// The file was written by a newer Ping in a way this one does not know.
class NewerPingFileException extends PingFileException {
  new(int version) : super('Written by a newer Ping (version $version)');
}

/// Somebody else wrote the file while it was being written here.
class PingFileChangedException extends PingFileException {
  new(String path) : super('$path was changed by somebody else');
}

/// Pages or assets of the notebook are missing or damaged, and it was to be
/// written only whole.
class NotWholeException extends PingFileException {
  new(this.problems) : super('Some of its pages or files are damaged');

  /// The names of those pages and assets.
  final List<String> problems;
}

/// What [PingFile.write] wrote: [assets] are those in the file and as they
/// should be, [problems] the pages and assets missing or damaged in the
/// notebook.
typedef WrittenFile = ({
  Manifest manifest,
  Set<String> assets,
  List<String> problems,
});

/// A notebook as one file, `Name.ping`: a zip, so that whoever opens it
/// without Ping finds its texts, PDFs and images.
///
/// ```text
/// README.txt                     what this is
/// <title>.md                     the texts; only to be read
/// files/<name>.pdf, …            PDFs and images
/// ping/files.json                which asset each of them is
/// ping/manifest.json             as in the folder of a notebook
/// ping/pages/<id>.<hash>.json
/// ```
///
/// Neither the history nor the state of the sync is in it: who receives a
/// notebook must not find what was deleted from it.
abstract final class PingFile {
  /// Of what is around the notebook. The notebook has its own format.
  static const version = 1;

  static const _readme =
      'This is a notebook of Ping Notes, a free app for handwritten notes and '
      'PDFs:\r\nhttps://github.com/paolomongini/ping-notes\r\n\r\n'
      'A .ping file is a zip. Inside there are the texts of the notebook '
      '(.md) and its\r\nPDFs and images (files). The folder "ping" has '
      'everything as the app needs it,\r\nhandwriting included. Changes made '
      'to the texts here are not read by Ping.\r\n';

  static const _manifest = 'ping/manifest.json';
  static const _files = 'ping/files.json';
  static const _pages = 'ping/pages/';
  static const _assets = 'files/';

  /// Already compressed.
  static const _stored = {'pdf', 'png', 'jpg', 'jpeg', 'webp', 'gif', 'heic'};

  /// More than any page or manifest: what is larger is not one.
  static const _maxJson = 256 << 20;
  static const _chunk = 1 << 18;

  /// Writes the last saved state of [notebook] to [target], in one step: a
  /// file that is there stays whole until the new one is complete, checked
  /// and on the disk.
  ///
  /// Pages and assets missing or damaged in [notebook] do not stop the others
  /// from being in the file. With [onlyWhole] they do: [NotWholeException] is
  /// thrown, and [target] stays as it is.
  ///
  /// The content of the assets in [checked] is known to be good: hashing them
  /// is most of the time it takes. [replacing]: the size and time of the file
  /// that may be replaced; if it is another by then, it is left there and
  /// [PingFileChangedException] is thrown.
  static Future<WrittenFile> write(
    NotebookDirectory notebook,
    File target, {
    Set<String> checked = const {},
    ({int size, DateTime modified})? replacing,
    bool onlyWhole = false,
  }) {
    final from = notebook.root.path, to = target.path;
    return Isolate.run(
      () => _write(
        NotebookDirectory(Directory(from)),
        to,
        checked,
        replacing,
        onlyWhole: onlyWhole,
      ),
    );
  }

  /// The setting of a notebook with what its files were called, by asset.
  static const fileNamesKey = 'fileNames';

  /// Which notebook [file] is, without unpacking it.
  static Future<Manifest> readManifest(File file) {
    final path = file.path;
    return Isolate.run(() => _reading(path, (zip) => zip.manifest));
  }

  /// Makes the folder [target], which must not exist, from [file]. It is there
  /// only when it is complete.
  ///
  /// Returns also the pages and assets that are missing or damaged in
  /// [file]. If there are any, [file] must not be written over without
  /// keeping a copy: something may still be saved from it.
  static Future<({NotebookDirectory notebook, List<String> problems})> unpack(
    File file,
    Directory target,
  ) async {
    final from = file.path, to = target.path;
    final problems = await Isolate.run(() => _unpack(from, to));
    return (notebook: NotebookDirectory(target), problems: problems);
  }

  // ---- Writing ----

  static Future<WrittenFile> _write(
    NotebookDirectory notebook,
    String target,
    Set<String> checked,
    ({int size, DateTime modified})? replacing, {
    required bool onlyWhole,
  }) async {
    final List<int> manifestBytes;
    final Manifest manifest;
    try {
      // As it is, also what only a newer Ping understands.
      manifestBytes = await notebook.manifestFile.readAsBytes();
      manifest = Manifest.decode(manifestBytes);
    } on Object catch (e) {
      throw NotebookFormatException('Cannot read ${notebook.root.path}', e);
    }

    final problems = <String>{};
    final temp = File(
      p.join(
        p.dirname(target),
        // Without the name of the file, which may be as long as it can be.
        '.${PinId.generate('w')}$tempFileSuffix',
      ),
    );
    try {
      final pages = <String, Digest>{};
      final assets = <String>{};
      final output = OutputFileStream(temp.path);
      final Map<String, String> names;
      try {
        final zip = ZipEncoder()..startEncode(output);
        void add(String name, List<int> bytes) =>
            zip.add(ArchiveFile.bytes(name, bytes));

        add('README.txt', utf8.encode(_readme));
        for (final file in manifest.pageFiles) {
          final bytes = await _pageBytes(notebook, file);
          if (bytes == null) {
            problems.add(file);
            continue;
          }
          if (!matchesName(file, bytes)) problems.add(file);
          assets.addAll(_assetsOf(bytes));
          pages[file] = sha256.convert(bytes);
          add('$_pages$file', bytes);
        }
        assets.removeWhere((asset) {
          final isMissing = !notebook.assetFile(asset).existsSync();
          if (isMissing) problems.add(asset);
          return isMissing;
        });

        names = _namesFor(assets, manifest);
        for (final MapEntry(key: asset, value: name) in names.entries) {
          final input = InputFileStream(notebook.assetFile(asset).path);
          final isStored = _stored.contains(p.extension(asset).substring(1));
          zip.add(
            ArchiveFile.stream(name, input)
              ..compression = isStored
                  ? CompressionType.none
                  : CompressionType.deflate,
          );
          input.closeSync();
        }
        final text = await notebookMarkdown(
          manifest,
          readPage: (id) =>
              notebook.readPage(id, manifest.pages[id]!, standardElements),
          link: (asset) => Uri(path: names[asset] ?? asset).toString(),
        );
        add(
          '${safeFolderName(manifest.title)}.md',
          utf8.encode(
            '<!-- A copy to be read: Ping does not see what is changed '
            'here. -->\n\n$text',
          ),
        );
        add(
          _files,
          utf8.encode(
            jsonEncode({
              'version': version,
              'files': {
                for (final MapEntry(:key, :value) in names.entries) value: key,
              },
            }),
          ),
        );
        add(_manifest, manifestBytes);
        zip.endEncode();
      } finally {
        output.closeSync();
      }
      final handle = temp.openSync(mode: FileMode.append);
      try {
        handle.flushSync();
      } finally {
        handle.closeSync();
      }
      problems.addAll(
        _check(
          temp.path,
          notebook,
          sha256.convert(manifestBytes),
          pages,
          names,
          checked,
        ),
      );
      if (onlyWhole && problems.isNotEmpty) {
        throw NotWholeException(problems.toList()..sort());
      }
      if (replacing != null) {
        final now = File(target).statSync();
        if (now.type != FileSystemEntityType.notFound &&
            (now.size != replacing.size ||
                now.modified != replacing.modified)) {
          throw PingFileChangedException(target);
        }
      }
      temp.renameSync(target);
      return (
        manifest: manifest,
        assets: assets.difference(problems),
        problems: problems.toList()..sort(),
      );
    } catch (_) {
      if (temp.existsSync()) temp.deleteSync();
      rethrow;
    }
  }

  static Future<List<int>?> _pageBytes(
    NotebookDirectory notebook,
    String file,
  ) async {
    try {
      return await notebook.pageFile(file).readAsBytes();
    } on FileSystemException {
      try {
        // A version of a page in doubt may be only there.
        return await notebook.history.readPageFile(file);
      } on Object {
        return null;
      }
    }
  }

  static final _assetInText = RegExp(r'"([0-9a-f]{64}\.[a-z0-9]{1,8})"');

  /// Also those of a page that cannot be read: it may be repaired.
  static Set<String> _assetsOf(List<int> page) {
    try {
      return assetsIn(page);
    } on Object {
      return {
        for (final match in _assetInText.allMatches(latin1.decode(page)))
          match[1]!,
      };
    }
  }

  /// Names for people: what the files were called, if it is known.
  static Map<String, String> _namesFor(Set<String> assets, Manifest manifest) {
    final known = switch (manifest.settings[fileNamesKey]) {
      final Json names => names,
      _ => const <String, Object?>{},
    };
    final title = safeFolderName(manifest.title);
    final names = <String, String>{};
    // Unzipped, two names that differ in their case may be one file.
    final taken = <String>{};
    var images = 0;
    for (final asset in assets) {
      final extension = p.extension(asset);
      final base = switch (known[asset]) {
        final String name => safeFolderName(p.basenameWithoutExtension(name)),
        _ when extension == '.pdf' => title,
        _ => 'Image ${++images}',
      };
      var name = '$base$extension';
      for (var n = 2; !taken.add(name.toLowerCase()); n++) {
        name = '$base ($n)$extension';
      }
      names[asset] = '$_assets$name';
    }
    return names;
  }

  /// Reads what was written and compares it with [notebook]. Returns the
  /// assets that were already damaged there.
  static List<String> _check(
    String path,
    NotebookDirectory notebook,
    Digest manifest,
    Map<String, Digest> pages,
    Map<String, String> names,
    Set<String> checked,
  ) => _reading(path, (zip) {
    void same(String name, Digest expected) {
      if (zip.hashOf(name) != expected) {
        throw FileSystemException('Not written as it should be: $name', path);
      }
    }

    same(_manifest, manifest);
    for (final MapEntry(key: file, value: hash) in pages.entries) {
      same('$_pages$file', hash);
    }
    final damaged = <String>[];
    for (final MapEntry(key: asset, value: name) in names.entries) {
      if (checked.contains(asset)) {
        if (!zip.isWhole(name, notebook.assetFile(asset).lengthSync())) {
          throw FileSystemException('Not written as it should be: $name', path);
        }
        continue;
      }
      final hash = zip.hashOf(name);
      if (asset.startsWith('$hash')) continue;
      final source = InputFileStream(notebook.assetFile(asset).path);
      try {
        same(name, _hash((sink) => _copy(source, sink)));
      } finally {
        source.closeSync();
      }
      damaged.add(asset);
    }
    return damaged;
  });

  // ---- Reading ----

  static List<String> _unpack(String from, String to) => _reading(from, (zip) {
    if (FileSystemEntity.typeSync(to) != FileSystemEntityType.notFound) {
      throw ArgumentError.value(to, 'target', 'exists');
    }
    final problems = <String>[];
    final temp = Directory(
      p.join(p.dirname(to), '.${PinId.generate('new')}$tempFileSuffix'),
    );
    // Flushed: [from] may be written over from here.
    try {
      final notebook = NotebookDirectory(temp);
      notebook.pagesDir.createSync(recursive: true);
      notebook.assetsDir.createSync();
      final assets = <String>{};
      for (final file in zip.manifest.pageFiles) {
        List<int>? bytes;
        try {
          bytes = zip.read('$_pages$file');
        } on Object {
          // Damaged.
        }
        if (bytes != null) assets.addAll(_assetsOf(bytes));
        // A wrong content with that name would be taken for the right one
        // for ever.
        if (bytes == null || !matchesName(file, bytes)) {
          problems.add(file);
          continue;
        }
        notebook.pageFile(file).writeAsBytesSync(bytes, flush: true);
      }
      final names = zip.names;
      for (final asset in assets) {
        final file = notebook.assetFile(asset);
        final name = names[asset];
        if (name != null && zip.extract(name, file, asset)) continue;
        // Packed again by hand, with other names.
        final isFound = zip
            .entriesIn(_assets)
            .any((other) => other != name && zip.extract(other, file, asset));
        if (!isFound) problems.add(asset);
      }
      notebook.manifestFile.writeAsBytesSync(zip.read(_manifest)!, flush: true);
      temp.renameSync(to);
    } catch (_) {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
      rethrow;
    }
    return problems..sort();
  });

  static T _reading<T>(String path, T Function(_PingZip zip) action) {
    final input = InputFileStream(path);
    try {
      final _PingZip zip;
      try {
        zip = _PingZip(input);
      } on PingFileException {
        rethrow;
      } on FileSystemException {
        rethrow;
      } on Object catch (e) {
        // The package throws many things for a damaged zip.
        throw PingFileException('$path is not a notebook', e);
      }
      return action(zip);
    } finally {
      input.closeSync();
    }
  }

  static Digest _hash(void Function(Sink<List<int>> sink) write) {
    late Digest digest;
    final sink = sha256.startChunkedConversion(
      ChunkedConversionSink.withCallback((all) => digest = all.single),
    );
    write(sink);
    sink.close();
    return digest;
  }

  static void _copy(InputStream input, Sink<List<int>> sink) {
    for (var left = input.length; left > 0;) {
      final bytes = input.readBytes(min(left, _chunk)).toUint8List();
      if (bytes.isEmpty) break;
      sink.add(bytes);
      left -= bytes.length;
    }
  }
}

/// The notebook in a zip. What it contains is only looked up, by names that
/// the manifest gives: nothing in it decides where a file is written.
class _PingZip {
  new(InputFileStream input) {
    for (final entry in ZipDecoder().decodeStream(input)) {
      if (entry.isFile) _entries[entry.name] = entry;
    }
    // Packed again by hand, everything may be inside a folder.
    final found = [
      for (final name in _entries.keys)
        if (name == PingFile._manifest ||
            name.endsWith('/${PingFile._manifest}'))
          name,
    ]..sort((a, b) => a.length.compareTo(b.length));
    if (found.isEmpty) throw PingFileException('There is no notebook in it');
    _prefix = found.first.substring(
      0,
      found.first.length - PingFile._manifest.length,
    );
    _readNames();
    final bytes = read(PingFile._manifest)!;
    manifest = Manifest.decode(bytes);
    // It becomes the name of a folder.
    if (!SyncHead.isSafeName(manifest.id)) {
      throw PingFileException('Bad notebook id: ${manifest.id}');
    }
    for (final file in manifest.pageFiles) {
      if (!SyncHead.isSafeName(file)) {
        throw PingFileException('Bad file name: $file');
      }
    }
  }

  final _entries = <String, ArchiveFile>{};
  late final String _prefix;
  late final Manifest manifest;

  /// The name in the zip of each asset.
  final names = <String, String>{};

  void _readNames() {
    final Object? json;
    try {
      final bytes = read(PingFile._files);
      if (bytes == null) return;
      json = jsonDecode(utf8.decode(bytes));
    } on Object {
      // The assets are found by their content.
      return;
    }
    if (json is! Json) return;
    if (json['version'] case final int version
        when version > PingFile.version) {
      throw NewerPingFileException(version);
    }
    if (json['files'] case final Json files) {
      for (final MapEntry(:key, :value) in files.entries) {
        if (value is String) names[value] = key;
      }
    }
  }

  Iterable<String> entriesIn(String folder) => [
    for (final name in _entries.keys)
      if (name.startsWith('$_prefix$folder')) name.substring(_prefix.length),
  ];

  /// Sends the content of [name] to [sink], a piece at a time. Throws if it is
  /// more than [max]. Returns false if it is not there.
  bool _pour(String name, Sink<List<int>> sink, {int? max}) {
    final entry = _entries['$_prefix$name'];
    if (entry == null) return false;
    final raw = entry.rawContent?.getStream(decompress: false);
    if (raw == null) return true;
    raw.reset();
    final limited = _LimitedSink(sink, max ?? entry.size);
    switch (entry.compression) {
      case CompressionType.none || null:
        PingFile._copy(raw, limited);
      case CompressionType.deflate:
        final inflated = ZLibDecoder(raw: true).startChunkedConversion(limited);
        PingFile._copy(raw, inflated);
        inflated.close();
      case CompressionType.bzip2:
        throw FormatException('Compressed in an unknown way', name);
    }
    return true;
  }

  /// Null if it is not there. Throws if it is damaged.
  List<int>? read(String name) {
    final bytes = BytesBuilder();
    final isThere = _pour(name, _Collect(bytes), max: PingFile._maxJson);
    if (!isThere) return null;
    final found = bytes.takeBytes();
    if (getCrc32(found) != _entries['$_prefix$name']!.crc32) {
      throw FormatException('Damaged', name);
    }
    return found;
  }

  /// Null if it is not there.
  Digest? hashOf(String name) {
    var isThere = false;
    final hash = PingFile._hash((sink) => isThere = _pour(name, sink));
    return isThere ? hash : null;
  }

  /// Whether [name] is [size] long and as it was when it was put in. Much
  /// faster than [hashOf].
  bool isWhole(String name, int size) {
    final crc = _Crc();
    return _pour(name, crc) &&
        crc.length == size &&
        crc.value == _entries['$_prefix$name']!.crc32;
  }

  /// Writes [name] to [file] if its content is that of [asset].
  bool extract(String name, File file, String asset) {
    final handle = file.openSync(mode: FileMode.writeOnly);
    Digest? hash;
    try {
      var isThere = false;
      hash = PingFile._hash((sink) {
        isThere = _pour(name, _WriteAndPass(handle, sink));
      });
      if (!isThere) hash = null;
      handle.flushSync();
    } on FileSystemException {
      // The disk, and not a damaged zip.
      rethrow;
    } on Object {
      hash = null;
    } finally {
      handle.closeSync();
    }
    if (hash != null && asset.startsWith('$hash.')) return true;
    file.deleteSync();
    return false;
  }
}

/// A damaged zip, or one made on purpose, may grow without an end.
class _LimitedSink implements Sink<List<int>> {
  new(this._inner, this._left);
  final Sink<List<int>> _inner;
  int _left;

  @override
  void add(List<int> data) {
    _left -= data.length;
    if (_left < 0) throw const FormatException('Larger than it should be');
    _inner.add(data);
  }

  @override
  void close() {}
}

class _WriteAndPass implements Sink<List<int>> {
  new(this._file, this._next);
  final RandomAccessFile _file;
  final Sink<List<int>> _next;

  @override
  void add(List<int> data) {
    _file.writeFromSync(data);
    _next.add(data);
  }

  @override
  void close() {}
}

class _Crc implements Sink<List<int>> {
  var value = 0, length = 0;

  @override
  void add(List<int> data) {
    value = getCrc32(data, value);
    length += data.length;
  }

  @override
  void close() {}
}

class _Collect implements Sink<List<int>> {
  new(this._bytes);
  final BytesBuilder _bytes;

  @override
  void add(List<int> data) => _bytes.add(data);

  @override
  void close() {}
}
