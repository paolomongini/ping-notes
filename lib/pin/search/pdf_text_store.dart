import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:ping_notes/pin/storage/atomic_file.dart';

/// Reads the text of every page of a PDF (as one string per page).
typedef PdfPagesReader = Future<List<String>> Function(File pdf);

/// The text of every PDF Pin has seen, extracted once and kept as one
/// compressed file per PDF (`<sha256>.json.gz`), for the search from Home.
///
/// A cache: deleting the folder only means extracting again. A PDF asset
/// never changes (it is named by its hash), so a stored text never goes
/// stale. A PDF that cannot be read is remembered for the session and not
/// retried.
class PdfTextStore {
  new(this.directory, {PdfPagesReader? read}) : _read = read ?? readPdfPages;

  final Directory directory;
  final PdfPagesReader _read;

  static const _version = 1;

  final _failed = <String>{};

  /// Extractions running, so two searches never extract the same PDF twice.
  final _running = <String, Future<List<String>?>>{};

  File _fileFor(String asset) => File(
    p.join(directory.path, '${p.basenameWithoutExtension(asset)}.json.gz'),
  );

  /// Whether [asset]'s text is stored (no extraction needed).
  bool has(String asset) => _fileFor(asset).existsSync();

  /// The text of each page of [asset] (`<sha256>.pdf`, at [pdf]), extracting
  /// and storing it the first time. Null if the PDF cannot be read.
  Future<List<String>?> pagesOf(String asset, File pdf) async {
    final stored = await _load(asset);
    if (stored != null) return stored;
    if (_failed.contains(asset)) return null;
    // A block body: `=> _running.remove(asset)` would return this very
    // future to whenComplete, which would then wait for itself forever.
    return _running[asset] ??= _extract(asset, pdf).whenComplete(() {
      _running.remove(asset);
    });
  }

  Future<List<String>?> _load(String asset) async {
    final file = _fileFor(asset);
    if (!file.existsSync()) return null;
    try {
      final json = jsonDecode(
        utf8.decode(gzip.decode(await file.readAsBytes())),
      );
      if (json case {'v': _version, 'pages': final List<Object?> pages}) {
        return [for (final page in pages) page! as String];
      }
    } on Object catch (e) {
      debugPrint('Pin: stored text of $asset unreadable, extracting again: $e');
    }
    return null; // Corrupt or older: extract again.
  }

  Future<List<String>?> _extract(String asset, File pdf) async {
    try {
      final pages = await _read(pdf);
      final bytes = gzip.encode(
        utf8.encode(jsonEncode({'v': _version, 'pages': pages})),
      );
      await directory.create(recursive: true);
      await writeFileAtomically(_fileFor(asset), bytes);
      return pages;
    } on Object catch (e) {
      debugPrint('Pin: could not extract the text of $asset: $e');
      _failed.add(asset);
      return null;
    }
  }
}

/// Extracts the text of each page with pdfium, one page at a time.
Future<List<String>> readPdfPages(File pdf) async {
  final document = await PdfDocument.openFile(pdf.path);
  try {
    return [
      for (final page in document.pages)
        (await page.loadStructuredText(ensureLoaded: true)).fullText,
    ];
  } finally {
    await document.dispose();
  }
}
