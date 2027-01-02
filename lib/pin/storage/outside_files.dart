import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/storage/atomic_file.dart';
import 'package:ping_notes/pin/storage/file_library.dart';

/// The `.ping` files that are not in the library: each is worked on in a folder
/// of its own and saved where it is, as those of the library are.
///
/// ```text
/// <work>/.outside/<place>/where.json       the folder its file is in
/// <work>/.outside/<place>/Physics.ping/    the notebook, as a folder
/// ```
///
/// The folder is hidden, so neither the library nor the synchronization see
/// them.
class OutsideFiles {
  new(this.work, {required this.libraryOf});

  static final log = Logger('OutsideFiles');
  static const folderName = '.outside';

  final Directory work;

  /// Keeps the files of one folder and those worked on in another the same.
  final FileLibrary Function(Directory files, Directory folders) libraryOf;

  final _libraries = <String, FileLibrary>{};

  Directory get directory => Directory(p.join(work.path, folderName));

  /// Whether the notebook at this library path is one of these.
  static bool isOutside(String path) => path.startsWith('/$folderName/');

  bool has(Directory folder) => p.isWithin(directory.path, folder.path);

  /// Opens [file], with what somebody else wrote in it meanwhile. Returns the
  /// folder to work on.
  Future<Directory> open(File file) async {
    // As it is written: the file keeps its capital letters also on Windows,
    // where they do not tell two folders apart.
    final path = p.normalize(p.absolute(file.path));
    final parent = Directory(p.dirname(path));
    final key = '${sha256.convert(utf8.encode(p.canonicalize(parent.path)))}'
        .substring(0, 24);
    final place = Directory(p.join(directory.path, key));
    await place.create(recursive: true);
    await writeFileAtomically(
      File(p.join(place.path, 'where.json')),
      utf8.encode(jsonEncode({'folder': parent.path})),
    );
    return _at(place, parent).openFile(p.basename(path));
  }

  FileLibrary _at(Directory place, Directory parent) =>
      _libraries[p.canonicalize(place.path)] ??= libraryOf(parent, place);

  FileLibrary? _libraryFor(Directory folder) =>
      _libraries[p.canonicalize(folder.parent.path)];

  /// The file of the notebook worked on in [folder].
  File? fileOf(Directory folder) =>
      _libraryFor(folder)?.fileAt(p.basename(folder.path));

  /// Writes the file of [folder]. Returns false if it has to be asked again.
  Future<bool> write(Directory folder) async =>
      await _libraryFor(folder)?.write(folder) ?? true;

  /// See [FileLibrary.isUsing].
  bool isUsing(Directory folder) =>
      _libraryFor(folder)?.isUsing(folder) ?? false;

  /// Writes the files of those in use that changed.
  Future<void> writeAll() async {
    for (final library in _libraries.values.toList()) {
      await library.writeAll();
    }
  }

  /// Writes what was saved here but not in the files yet, when the app ended
  /// all of a sudden.
  Future<void> recover() async {
    if (!directory.existsSync()) return;
    await for (final place in directory.list(followLinks: false)) {
      if (place is! Directory) continue;
      try {
        final where = File(p.join(place.path, 'where.json'));
        final json = jsonDecode(await where.readAsString()) as Map;
        final parent = Directory(json['folder'] as String);
        // A disk that is not connected now: the next time.
        if (parent.existsSync()) await _at(place, parent).writeAll();
      } on Object catch (e, st) {
        log.warning('${place.path} is not written', e, st);
      }
    }
  }
}
