import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/search/text_matcher.dart';
import 'package:ping_notes/pin/text/pdf_text_cache.dart';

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

/// Reads a page for searching without keeping it in memory
/// ([NotebookSession.peekPage]).
typedef PageReader = Future<PageData> Function(String pageId);

/// Searches one open notebook (Ctrl+F): PDF text of every page, Markdown
/// blocks (also on the sheets at the sides of the pages), chapter and bookmark titles. Pages are read in order starting
/// from the one on screen; results appear as they are found and a new query
/// cancels the running search.
///
/// Matches on a page come in the same order as in the search from Home (PDF
/// text, then Markdown), so a result picked there is found here by its
/// index on the page.
class NotebookSearch extends ChangeNotifier {
  new({required this.notebook, required this.texts, required this.readPage});

  final OpenNotebook notebook;
  final PdfTextCache texts;
  final PageReader readPage;

  var _query = '';
  String get query => _query;
  var _options = const SearchOptions();
  SearchOptions get options => _options;

  /// Title matches (no page to read), then page matches by page.
  var _titles = <SearchHit>[];
  final _byPage = <String, List<SearchHit>>{};

  /// Results in notebook order, rebuilt only when something was found.
  List<SearchHit> get hits {
    if (_hitsDirty) {
      _hits = [
        ..._titles,
        for (final (:pageId, number: _) in notebook.outline.readingOrder)
          ...?_byPage[pageId],
      ];
      _currentIndex = null;
      _hitsDirty = false;
    }
    return _hits;
  }

  var _hits = <SearchHit>[];
  var _hitsDirty = false;

  /// The results on [pageId], for painting only the pages on screen.
  List<SearchHit> hitsOn(String pageId) => _byPage[pageId] ?? const [];

  /// The result shown, or -1. Tracked by identity: results found later
  /// (pages before the one on screen) do not move it.
  int get current {
    final hit = _currentHit;
    if (hit == null) return -1;
    return _currentIndex ??= hits.indexOf(hit);
  }

  int? _currentIndex;
  SearchHit? _currentHit;
  SearchHit? get currentHit => _currentHit;

  void _setCurrent(SearchHit? hit) {
    _currentHit = hit;
    _currentIndex = null;
  }

  /// Whether pages are still being read.
  bool get running => _running;
  var _running = false;

  /// Set when the query is not a valid regular expression.
  String? get error => _error;
  String? _error;

  var _generation = 0;
  var _disposed = false;

  /// Starts a new search. [startPageId] (the page on screen) is read first
  /// and its [startMatch]-th match becomes the current result.
  void search(
    String query,
    SearchOptions options, {
    String? startPageId,
    int startMatch = 0,
  }) {
    _query = query;
    _options = options;
    _generation++;
    _titles = [];
    _byPage.clear();
    _hits = [];
    _hitsDirty = false;
    _setCurrent(null);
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
    unawaited(_run(_generation, matcher, startPageId, startMatch));
  }

  Future<void> _run(
    int generation,
    TextMatcher matcher,
    String? startPageId,
    int startMatch,
  ) async {
    bool stale() => _disposed || generation != _generation;
    final ids = [for (final page in notebook.outline.readingOrder) page.pageId];

    _titles = [..._titleHits(matcher)];
    _hitsDirty = true;
    notifyListeners();

    // From the page on screen to the end, then from the start.
    final start = startPageId == null ? 0 : ids.indexOf(startPageId);
    final sequence = [
      ...ids.skip(start < 0 ? 0 : start),
      ...ids.take(start < 0 ? 0 : start),
    ];
    for (final id in sequence) {
      if (stale()) return;
      final PageData page;
      try {
        page = await readPage(id);
      } on Object {
        continue; // An unreadable page has nothing to find.
      }
      if (stale()) return;
      final found = await _pageHits(page, matcher);
      if (stale()) return;
      if (found.isEmpty) continue;
      _byPage[id] = found;
      _hitsDirty = true;
      if (_currentHit == null) {
        // The picked match on the start page, else the first one found.
        _setCurrent(
          id == startPageId && startMatch < found.length
              ? found[startMatch]
              : found.first,
        );
      }
      notifyListeners();
    }
    if (stale()) return;
    // Only titles matched: show the first.
    if (_currentHit == null) _setCurrent(hits.firstOrNull);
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
    final all = hits;
    if (all.isEmpty) return;
    final index = current;
    final next = index == -1
        ? 0
        : back
        ? (index - 1 + all.length) % all.length
        : (index + 1) % all.length;
    _setCurrent(all[next]);
    _currentIndex = next;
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
