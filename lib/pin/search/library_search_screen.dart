import 'dart:async';
import 'dart:io';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/app/notebook_screen.dart';
import 'package:saber/pin/app/pin_app.dart';
import 'package:saber/pin/search/library_search.dart';
import 'package:saber/pin/search/pdf_text_store.dart';
import 'package:saber/pin/search/search_ui.dart';
import 'package:saber/pin/search/text_matcher.dart';

/// The search button of Saber's Home (Recent: everything) and Browse (the
/// folder shown and its subfolders). // Pin
class PinSearchButton extends StatelessWidget {
  const new({super.key, this.folder = '/'});

  /// Saber-style folder, `/` = the whole library.
  final String folder;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Cerca nei quaderni',
    icon: const Icon(Icons.search),
    onPressed: () => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LibrarySearchScreen(folder: folder),
      ),
    ),
  );
}

/// Searches the text of all Pin notebooks (PDF text, Markdown, titles) with
/// the same options as Ctrl+F.
///
/// Results are in a sidebar: each notebook with its full path, each match
/// with its page and the words around it. A click shows the notebook beside
/// it, on that page with the match highlighted, to look through results
/// quickly; "Apri a schermo intero" opens it for real. On narrow screens
/// there is only the list, and a tap opens the notebook.
class LibrarySearchScreen extends StatefulWidget {
  const new({super.key, this.folder = '/', this.store});

  final String folder;

  /// Defaults to the app's [pinTextStore].
  final PdfTextStore? store;

  /// Below this width there is no room for a preview beside the results.
  static const splitWidth = 800.0;
  static const sidebarWidth = 400.0;

  @override
  State<LibrarySearchScreen> createState() => _LibrarySearchScreenState();
}

class _LibrarySearchScreenState extends State<LibrarySearchScreen> {
  LibrarySearch? _search;
  final _controller = TextEditingController();
  var _options = NotebookSearchBar.savedOptions();
  late var _onlyFolder = widget.folder != '/';
  Timer? _debounce;

  /// Notebooks whose results are all shown (not just the first few).
  final _expanded = <String>{};
  static const _shownPerNotebook = 5;

  /// The result shown in the preview.
  ({String path, LibraryHit hit, String query})? _previewed;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  Future<void> _init() async {
    final store = widget.store ?? await pinTextStore();
    if (!mounted) return;
    setState(() {
      _search = LibrarySearch(
        documents: Directory(FileManager.documentsDirectory),
        store: store,
      );
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search?.dispose();
    _controller.dispose();
    super.dispose();
  }

  String get _scope => _onlyFolder ? widget.folder : '/';

  void _run() {
    _debounce?.cancel();
    // Wait for a pause in typing: each search reads every notebook.
    _debounce = Timer(const Duration(milliseconds: 300), () {
      _expanded.clear();
      _search?.search(_controller.text, _options, folder: _scope);
    });
  }

  void _setOptions(SearchOptions options) {
    setState(() => _options = options);
    stows.pinSearchCaseSensitive.value = options.caseSensitive;
    stows.pinSearchWholeWord.value = options.wholeWord;
    stows.pinSearchRegex.value = options.regex;
    _run();
  }

  void _pick(NotebookResults notebook, LibraryHit hit, {required bool split}) {
    final query = _search?.query ?? _controller.text;
    if (split) {
      setState(
        () => _previewed = (path: notebook.path, hit: hit, query: query),
      );
      return;
    }
    unawaited(
      context.push(
        PinRoutes.notebookPath(
          notebook.path,
          page: hit.pageId,
          query: hit.pageId == null ? null : query,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final split = constraints.maxWidth >= LibrarySearchScreen.splitWidth;
      final sidebar = Scaffold(
        appBar: _appBar(),
        body: switch (_search) {
          null => const Center(child: CircularProgressIndicator()),
          final search => ListenableBuilder(
            listenable: search,
            builder: (context, _) => _results(search, split: split),
          ),
        },
      );
      if (!split) return sidebar;
      final previewed = _previewed;
      return Row(
        children: [
          SizedBox(width: LibrarySearchScreen.sidebarWidth, child: sidebar),
          const VerticalDivider(width: 1),
          Expanded(
            child: previewed == null
                ? const _PreviewHint()
                : PinNotebookScreen(
                    // Same notebook: follow the result, keep it open.
                    key: ValueKey(previewed.path),
                    path: previewed.path,
                    initialPageId: previewed.hit.pageId,
                    initialQuery: previewed.hit.pageId == null
                        ? null
                        : previewed.query,
                    preview: true,
                  ),
          ),
        ],
      );
    },
  );

  PreferredSizeWidget _appBar() => AppBar(
    title: TextField(
      controller: _controller,
      autofocus: true,
      decoration: const InputDecoration(
        hintText: 'Cerca nei quaderni',
        border: InputBorder.none,
      ),
      onChanged: (_) => _run(),
      onSubmitted: (_) => _run(),
    ),
    bottom: PreferredSize(
      preferredSize: const Size.fromHeight(44),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: Row(
          children: [
            SearchOptionToggle(
              label: 'Aa',
              tooltip: 'Maiuscole/minuscole e accenti',
              value: _options.caseSensitive,
              onChanged: (v) =>
                  _setOptions(_options.copyWith(caseSensitive: v)),
            ),
            SearchOptionToggle(
              label: 'ab',
              tooltip: 'Parola intera',
              value: _options.wholeWord,
              underline: true,
              onChanged: (v) => _setOptions(_options.copyWith(wholeWord: v)),
            ),
            SearchOptionToggle(
              label: '.*',
              tooltip: 'Espressione regolare',
              value: _options.regex,
              onChanged: (v) => _setOptions(_options.copyWith(regex: v)),
            ),
            const SizedBox(width: 12),
            if (widget.folder != '/')
              Flexible(
                child: FilterChip(
                  label: Text(
                    'Solo in ${p.posix.basename(widget.folder)}',
                    overflow: TextOverflow.ellipsis,
                  ),
                  selected: _onlyFolder,
                  onSelected: (v) {
                    setState(() => _onlyFolder = v);
                    _run();
                  },
                ),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _results(LibrarySearch search, {required bool split}) {
    final colors = Theme.of(context).colorScheme;
    final status = search.error != null
        ? 'Espressione non valida'
        : search.query.trim().isEmpty
        ? 'Cerca nel testo dei PDF, nel Markdown e nei titoli dei quaderni Pin.'
        : search.running && search.results.isEmpty
        ? 'Cerco… (${search.done} di ${search.total} quaderni)'
        : search.results.isEmpty
        ? 'Nessun risultato'
        : null;
    final count = search.results.fold(0, (n, r) => n + r.hits.length);
    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            status ??
                '$count risultati in ${search.results.length} quaderni'
                    '${search.running ? ' (cerco ancora…)' : ''}',
            style: TextStyle(
              color: search.error != null
                  ? colors.error
                  : colors.onSurfaceVariant,
            ),
          ),
        ),
        if (search.running) const LinearProgressIndicator(),
        for (final notebook in search.results)
          ..._notebook(notebook, colors, split: split),
      ],
    );
  }

  /// "Scuola › Fisica" for `/Scuola/Fisica/Analisi.pin`.
  static String _place(String path) {
    final folders = p.posix
        .split(p.posix.dirname(path))
        .where((part) => part != '/' && part.isNotEmpty);
    return folders.isEmpty ? 'Libreria' : folders.join(' › ');
  }

  List<Widget> _notebook(
    NotebookResults notebook,
    ColorScheme colors, {
    required bool split,
  }) {
    final all = _expanded.contains(notebook.path);
    final shown = all
        ? notebook.hits
        : notebook.hits.take(_shownPerNotebook).toList();
    bool isPreviewed(LibraryHit hit) =>
        _previewed?.path == notebook.path && identical(_previewed?.hit, hit);
    return [
      ListTile(
        leading: const Icon(Icons.menu_book_outlined),
        title: Text(
          notebook.title,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Row(
          children: [
            Icon(Icons.folder_outlined, size: 14, color: colors.outline),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                _place(notebook.path),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        trailing: Text('${notebook.hits.length}'),
        onTap: () => _pick(notebook, notebook.hits.first, split: split),
      ),
      for (final hit in shown)
        ListTile(
          dense: true,
          selected: isPreviewed(hit),
          selectedTileColor: colors.secondaryContainer,
          contentPadding: const EdgeInsets.only(left: 56, right: 16),
          title: hit.snippet == null
              ? const Text('Nel titolo')
              : Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: hit.snippet!.before),
                      TextSpan(
                        text: hit.snippet!.match,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: colors.primary,
                          decoration: TextDecoration.underline,
                          backgroundColor: const Color(0xffff9800)
                              .withValues(alpha: 0.25),
                        ),
                      ),
                      TextSpan(text: hit.snippet!.after),
                    ],
                  ),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
          trailing: hit.pageNumber == 0
              ? null
              : Text(
                  'pag. ${hit.pageNumber}',
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
          onTap: () => _pick(notebook, hit, split: split),
        ),
      if (!all && notebook.hits.length > _shownPerNotebook)
        Padding(
          padding: const EdgeInsets.only(left: 48),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _expanded.add(notebook.path)),
              child: Text(
                'Mostra altri ${notebook.hits.length - _shownPerNotebook}',
              ),
            ),
          ),
        ),
      const Divider(height: 1),
    ];
  }
}

class const _PreviewHint() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.surfaceContainerLow,
      child: Center(
        child: Text(
          'Clicca un risultato per vederlo qui.\n'
          'Poi "Apri a schermo intero" per lavorarci.',
          textAlign: TextAlign.center,
          style: TextStyle(color: colors.onSurfaceVariant),
        ),
      ),
    );
  }
}
