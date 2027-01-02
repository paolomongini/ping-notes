// Viewport demo: an in-memory notebook with many pages of mixed sizes, to try
// scrolling and zooming before real pages are drawn.
//
// Run with: ./dev.sh demo           (1000 pages)
//           ./dev.sh demo 5000      (any number)

import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

const _pageCount = int.fromEnvironment('PAGES', defaultValue: 1000);

PageSize _sizeOf(int i) => switch (i) {
  _ when i % 13 == 12 => PageSize.slide16x9,
  _ when i % 7 == 6 => PageSize.a4Landscape,
  _ => PageSize.a4Portrait,
};

void main() {
  final ids = [for (var i = 0; i < _pageCount; i++) 'pg_$i'];
  final notebook = OpenNotebook(
    outline: NotebookOutline(
      id: 'nb_demo',
      title: 'Demo',
      chapters: [
        Chapter(
          id: 'ch_demo',
          title: 'Demo',
          items: [for (final id in ids) PageRef(id)],
        ),
      ],
    ),
    loadPage: (id) async =>
        PageData(id: id, size: _sizeOf(int.parse(id.substring(3)))),
    knownPageSizes: {for (final (i, id) in ids.indexed) id: _sizeOf(i)},
  );
  runApp(_DemoApp(notebook));
}

class _DemoApp extends StatefulWidget {
  const new(this.notebook);

  final OpenNotebook notebook;

  @override
  State<_DemoApp> createState() => _DemoAppState();
}

class _DemoAppState extends State<_DemoApp> {
  final camera = ViewportCamera();
  var performance = false;

  @override
  Widget build(BuildContext context) => MaterialApp(
    showPerformanceOverlay: performance,
    home: Scaffold(
      appBar: AppBar(
        title: ListenableBuilder(
          listenable: camera,
          builder: (context, _) => Text(
            'Ping · viewport ($_pageCount pages) · '
            'zoom ${(camera.scale * 100).round()}%',
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Performance',
            icon: const Icon(Icons.speed),
            onPressed: () => setState(() => performance = !performance),
          ),
          IconButton(
            tooltip: 'Fit to width',
            icon: const Icon(Icons.fit_screen),
            onPressed: camera.fitWidth,
          ),
        ],
      ),
      body: PinViewport(notebook: widget.notebook, camera: camera),
    ),
  );
}
