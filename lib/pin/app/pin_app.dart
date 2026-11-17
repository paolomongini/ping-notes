import 'package:go_router/go_router.dart';
import 'package:saber/pin/app/notebook_screen.dart';
import 'package:saber/pin/storage/notebook_store.dart';

/// The one store of open notebooks for the whole app, so every screen and
/// pane shares the same in-memory notebook.
final pinNotebookStore = NotebookStore();

abstract final class PinRoutes {
  static const notebook = '/pin/notebook';

  /// [path] is relative to Saber's documents folder, like Saber's own paths.
  static String notebookPath(String path) =>
      '$notebook?path=${Uri.encodeQueryComponent(path)}';
}

/// Routes added to Saber's router.
final pinRoutes = <GoRoute>[
  GoRoute(
    path: PinRoutes.notebook,
    builder: (context, state) =>
        PinNotebookScreen(path: state.uri.queryParameters['path'] ?? '/'),
  ),
];
