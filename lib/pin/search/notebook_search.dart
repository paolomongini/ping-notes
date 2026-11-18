import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/search/text_matcher.dart';
import 'package:saber/pin/text/pdf_text_cache.dart';

/// Where a search result is.
enum SearchHitKind { pdf, markdown, chapter, bookmark }

/// One search result: on [pageId], with boxes to highlight (page points)
/// when it is PDF text.
final class SearchHit {
  const new({
    required this.pageId,
    required this.kind,
    this.rects = const [],
    this.y,
  });

  final String pageId;
  final SearchHitKind kind;
  final List<Rect> rects;

  /// For hits without boxes: a height on the page to show (bookmarks).
  final double? y;
}

/// Searches one open notebook (Ctrl+F): PDF text of every page, Markdown
/// blocks, chapter and bookmark titles. Pages are read in order starting
/// from the one on screen; results appear as they are found and a new query
/// cancels the running search.
class NotebookSearch extends ChangeNotifier {
  new({required this.notebook, required this.texts});

  final OpenNotebook notebook;
  final PdfTextCache texts;

  var _query = '';
  String get query => _query;
  var _options = const SearchOptions();
  SearchOptions get options => _options;

  /// Results in notebook order (titles first).
  List<SearchHit> get hits => _hits;
  var _hits = <SearchHit>[];

  /// The result shown, or -1. Tracked by identity: results found later
  /// (pages before the one on screen) do not move it.
  int get current => _currentHit == null ? -1 : _hits.indexOf(_currentHit!);
  SearchHit? _currentHit;
  SearchHit? get currentHit => _currentHit;

  /// Whether pages are still being read.
  bool get running => _running;
  var _running = false;

  /// Set when the query is not a valid regular expression.
  String? get error => _error;
  String? _error;

  var _generation = 0;
  var _disposed = false;

  /// Starts a new search ([startPageId]: the page on screen, read first).
  void search(String query, SearchOptions options, {String? startPageId}) {
    _query = query;
    _options = options;
    _generation++;
    _hits = [];
    _currentHit = null;
    _error = null;
    _running = false;
    if (query.isEmpty) {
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
    unawaited(_run(_generation, matcher, startPageId));
  }

  Future<void> _run(
    int generation,
    TextMatcher matcher,
    String? startPageId,
  ) async {
    bool stale() => _disposed || generation != _generation;
    final ids = notebook.outline.pageIds.toList();
    final order = {for (final (i, id) in ids.indexed) id: i};
    final found = <String, List<SearchHit>>{};

    // Titles: no page reading needed.
    final titles = <SearchHit>[..._titleHits(matcher)];

    void publish() {
      _hits = [...titles, for (final id in ids) ...?found[id]];
      notifyListeners();
    }

    publish();

    // From the page on screen to the end, then from the start.
    final start = startPageId == null ? 0 : (order[startPageId] ?? 0);
    final sequence = [...ids.skip(start), ...ids.take(start)];
    for (final id in sequence) {
      if (stale()) return;
      final PageData page;
      try {
        page = notebook.loadedPage(id) ?? await notebook.page(id);
      } on Object {
        continue; // An unreadable page has nothing to find.
      }
      if (stale()) return;
      final hits = await _pageHits(page, matcher);
      if (stale()) return;
      if (hits.isEmpty) continue;
      found[id] = hits;
      // The first result shown is the first one from the page on screen on.
      _currentHit ??= hits.first;
      publish();
    }
    if (stale()) return;
    // Only titles matched: show the first.
    _currentHit ??= _hits.firstOrNull;
    _running = false;
    notifyListeners();
  }

  Future<List<SearchHit>> _pageHits(PageData page, TextMatcher matcher) async {
    final hits = <SearchHit>[];
    if (page.background case PdfBackground(:final asset, page: final number)) {
      final text = await texts.of(asset, number, page.size);
      for (final (start, end) in matcher.findAll(text.text)) {
        hits.add(
          SearchHit(
            pageId: page.id,
            kind: SearchHitKind.pdf,
            rects: text.rectsFor(start, end),
          ),
        );
      }
    }
    for (final element in page.elements.whereType<MarkdownElement>()) {
      for (final _ in matcher.findAll(element.source)) {
        hits.add(SearchHit(pageId: page.id, kind: SearchHitKind.markdown));
      }
    }
    return hits;
  }

  Iterable<SearchHit> _titleHits(TextMatcher matcher) sync* {
    Iterable<SearchHit> chapters(Iterable<Chapter> list) sync* {
      for (final chapter in list) {
        final first = chapter.pageIds.firstOrNull;
        if (first != null && matcher.hasMatch(chapter.title)) {
          yield SearchHit(pageId: first, kind: SearchHitKind.chapter);
        }
        yield* chapters(chapter.items.whereType<Chapter>());
      }
    }

    yield* chapters(notebook.outline.chapters);
    for (final bookmark in notebook.outline.bookmarks) {
      if (matcher.hasMatch(bookmark.title)) {
        yield SearchHit(
          pageId: bookmark.pageId,
          kind: SearchHitKind.bookmark,
          y: bookmark.y,
        );
      }
    }
  }

  /// Moves to the next (or previous) result, wrapping around.
  void step({bool back = false}) {
    if (_hits.isEmpty) return;
    final index = current;
    final next = index == -1
        ? 0
        : back
        ? (index - 1 + _hits.length) % _hits.length
        : (index + 1) % _hits.length;
    _currentHit = _hits[next];
    notifyListeners();
  }

  /// Stops and forgets the search (the bar closed).
  void clear() => search('', _options);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
