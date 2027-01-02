import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/search/pdf_text_store.dart';
import 'package:ping_notes/pin/search/text_matcher.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';

/// A piece of text around a match: [before] [match] [after].
typedef Snippet = ({String before, String match, String after});

/// One match in a notebook.
final class LibraryHit {
  const new({
    required this.pageId,
    required this.pageNumber,
    this.onSheet = false,
    this.onPostIt = false,
    this.snippet,
    this.indexOnPage = 0,
  });

  /// Which match on its page this is (PDF text first, then Markdown, as in
  /// Ctrl+F), so the notebook can show exactly this one.
  final int indexOnPage;

  /// Null for a match in the notebook's title.
  final String? pageId;

  /// 1-based, in reading order; 0 for the title.
  final int pageNumber;

  /// Whether it is on a sheet at the side of that page.
  final bool onSheet;

  /// Whether it is on a post-it on that page.
  final bool onPostIt;
  final Snippet? snippet;
}

/// The matches of one notebook.
final class NotebookResults {
  new({required this.path, required this.title});

  /// Library path (`/folder/Name.pin`).
  final String path;
  final String title;
  final hits = <LibraryHit>[];
}

/// Searches every Pin notebook under a folder (and its subfolders): titles,
/// PDF text (through [PdfTextStore]) and Markdown blocks, with the same
/// options as Ctrl+F. Results arrive notebook by notebook; a new search
/// cancels the running one.
class LibrarySearch extends ChangeNotifier {
  new({required this.documents, required this.store, this.openSession});

  /// The session of a notebook that is open in the app, if any: it is
  /// searched in memory (with its unsaved changes) instead of on disk.
  final Future<NotebookSession?> Function(Directory root)? openSession;

  /// the documents folder: paths are relative to it.
  final Directory documents;
  final PdfTextStore store;

  /// Notebooks with matches, in the order found.
  List<NotebookResults> get results => _results;
  var _results = <NotebookResults>[];

  bool get running => _running;
  var _running = false;

  /// "Leggo i PDF…" progress: notebooks done of [total].
  int get done => _done;
  var _done = 0;
  int get total => _total;
  var _total = 0;

  String? get error => _error;
  String? _error;

  /// The query and options of the shown results.
  String get query => _query;
  var _query = '';
  SearchOptions get options => _options;
  var _options = const SearchOptions();

  var _generation = 0;
  var _disposed = false;

  /// Searches notebooks under [folder] (a library path, `/` = everything).
  void search(String query, SearchOptions options, {String folder = '/'}) {
    _generation++;
    _query = query;
    _options = options;
    _results = [];
    _error = null;
    _running = false;
    _done = _total = 0;
    if (query.trim().isEmpty) {
      notifyListeners();
      return;
    }
    final TextMatcher matcher;
    try {
      matcher = TextMatcher(query, options);
    } on FormatException catch (e) {
      _error = e.message;
      notifyListeners();
      return;
    }
    _running = true;
    notifyListeners();
    final generation = _generation;
    unawaited(
      _run(generation, matcher, folder).catchError((Object e, StackTrace st) {
        // Never leave "Cerco…" on screen forever.
        debugPrint('Pin: library search failed: $e\n$st');
        if (_disposed || generation != _generation) return;
        _running = false;
        _error = 'Search error: $e';
        notifyListeners();
      }),
    );
  }

  Future<void> _run(int generation, TextMatcher matcher, String folder) async {
    bool stale() => _disposed || generation != _generation;
    final root = Directory(
      p.join(documents.path, folder.replaceFirst(RegExp('^/+'), '')),
    );
    final notebooks = await _notebooksUnder(root);
    if (stale()) return;
    _total = notebooks.length;
    notifyListeners();
    for (final notebook in notebooks) {
      if (stale()) return;
      final found = await _searchNotebook(notebook, matcher, stale);
      if (stale()) return;
      _done++;
      if (found != null && found.hits.isNotEmpty)
        _results = [..._results, found];
      notifyListeners();
    }
    _running = false;
    notifyListeners();
  }

  /// `.pin` folders under [root], skipping hidden ones (deletes in progress).
  static Future<List<Directory>> _notebooksUnder(Directory root) async {
    final found = <Directory>[];
    if (!root.existsSync()) return found;
    Future<void> visit(Directory dir) async {
      final List<FileSystemEntity> children;
      try {
        // Not following links: a link to a parent folder would loop.
        children = await dir.list(followLinks: false).toList();
      } on FileSystemException {
        return;
      }
      children.sort((a, b) => a.path.compareTo(b.path));
      for (final child in children) {
        if (child is! Directory) continue;
        final name = p.basename(child.path);
        if (name.startsWith('.')) continue;
        if (name.endsWith(NotebookDirectory.extension)) {
          found.add(child);
        } else {
          await visit(child);
        }
      }
    }

    if (root.path.endsWith(NotebookDirectory.extension)) return [root];
    await visit(root);
    return found;
  }

  Future<NotebookResults?> _searchNotebook(
    Directory root,
    TextMatcher matcher,
    bool Function() stale,
  ) async {
    final directory = NotebookDirectory(root);
    // An open notebook: its model, which may hold unsaved changes.
    final session = await openSession?.call(root);
    final NotebookOutline outline;
    final Future<PageData> Function(String id) readPage;
    if (session != null) {
      outline = session.notebook.outline;
      readPage = session.peekPage;
    } else {
      final Manifest manifest;
      try {
        manifest = await directory.readManifest();
      } on Object {
        return null; // Damaged: nothing to search.
      }
      outline = NotebookOutline.fromManifest(manifest);
      readPage = (id) {
        final entry = manifest.pages[id];
        if (entry == null) throw StateError('No file for $id');
        return directory.readPage(id, entry, standardElements);
      };
    }
    final title = outline.title;
    final relative = p
        .relative(root.path, from: documents.path)
        .replaceAll(r'\', '/');
    final results = NotebookResults(path: '/$relative', title: title);
    if (matcher.hasMatch(title)) {
      results.hits.add(const LibraryHit(pageId: null, pageNumber: 0));
    }
    // Each PDF's text is read once per notebook, not once per page.
    final pdfTexts = <String, Future<List<String>?>>{};
    for (final (:pageId, :number) in outline.readingOrder.toList()) {
      if (stale()) return null;
      final PageData page;
      try {
        page = await readPage(pageId);
      } on Object {
        continue;
      }
      var onPage = 0;
      final attachment = outline.attachmentOf(pageId)?.attachment;
      void add(String text, (int, int) range) => results.hits.add(
        LibraryHit(
          pageId: pageId,
          pageNumber: number,
          onSheet: attachment?.isSheet ?? false,
          onPostIt: attachment?.isPostIt ?? false,
          snippet: snippetOf(text, range),
          indexOnPage: onPage++,
        ),
      );
      if (page.background case PdfBackground(:final asset, page: final n)) {
        final pages = await (pdfTexts[asset] ??= store.pagesOf(
          asset,
          directory.assetFile(asset),
        ));
        if (pages != null && n >= 0 && n < pages.length) {
          for (final range in matcher.findAll(pages[n])) {
            add(pages[n], range);
          }
        }
      }
      for (final markdown in page.elements.whereType<MarkdownElement>()) {
        for (final range in matcher.findAll(markdown.source)) {
          add(markdown.source, range);
        }
      }
      // Let the UI breathe between pages.
      await Future<void>.delayed(Duration.zero);
    }
    return results;
  }

  /// [range] of [text] with up to [context] characters around it, on one
  /// line (as printed: hyphenated words restored).
  static Snippet snippetOf(String text, (int, int) range, {int context = 40}) {
    final (start, end) = range;
    String clean(String s) =>
        s.replaceAll('\x02', '').replaceAll(RegExp(r'\s+'), ' ');
    final from = (start - context).clamp(0, text.length);
    final to = (end + context).clamp(0, text.length);
    return (
      before:
          '${from > 0 ? '…' : ''}${clean(text.substring(from, start)).trimLeft()}',
      match: clean(text.substring(start, end)),
      after:
          '${clean(text.substring(end, to)).trimRight()}${to < text.length ? '…' : ''}',
    );
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
