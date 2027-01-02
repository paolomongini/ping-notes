import 'dart:io';

import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/search/pdf_text_store.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';

/// The one store of open notebooks for the whole app, so every screen and
/// pane shares the same in-memory notebook.
final pinNotebookStore = NotebookStore();

Future<PdfTextStore>? _textStore;

/// The extracted text of PDFs, for the search from Home (app data folder).
/// One instance, even when two searches ask at once.
Future<PdfTextStore> pinTextStore() =>
    _textStore ??= getApplicationSupportDirectory().then(
      (dir) => PdfTextStore(Directory(p.join(dir.path, 'pin_text'))),
    );

/// Stores the text of [notebook]'s PDFs ahead of a search (no-op when
/// already stored).
Future<void> warmPdfText(Directory notebook) async {
  final store = await pinTextStore();
  final assets = Directory(p.join(notebook.path, 'assets'));
  if (!assets.existsSync()) return;
  for (final file in assets.listSync().whereType<File>()) {
    final name = p.basename(file.path);
    if (name.toLowerCase().endsWith('.pdf') && !store.has(name)) {
      await store.pagesOf(name, file);
    }
  }
}

abstract final class PinRoutes {
  static const notebook = '/pin/notebook';

  /// [path] is relative to the documents folder, like those of the notes.
  /// [page] opens it on that page; [query] with the search bar filled;
  /// [match]: which match on [page] to show first.
  static String notebookPath(
    String path, {
    String? page,
    String? query,
    int? match,
  }) => Uri(
    path: notebook,
    queryParameters: {
      'path': path,
      'page': ?page,
      'q': ?query,
      'm': ?match?.toString(),
    },
  ).toString();
}

/// Routes added to the app's router.
final pinRoutes = <GoRoute>[
  GoRoute(
    path: PinRoutes.notebook,
    builder: (context, state) => PinNotebookScreen(
      path: state.uri.queryParameters['path'] ?? '/',
      initialPageId: state.uri.queryParameters['page'],
      initialQuery: state.uri.queryParameters['q'],
      initialMatch: int.tryParse(state.uri.queryParameters['m'] ?? '') ?? 0,
    ),
  ),
];
