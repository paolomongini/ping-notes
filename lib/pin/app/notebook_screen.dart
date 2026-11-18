import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/pin/app/pin_app.dart';
import 'package:saber/pin/app/pin_library.dart';
import 'package:saber/pin/editor/ink_controller.dart';
import 'package:saber/pin/editor/pin_toolbar.dart';
import 'package:saber/pin/editor/pin_tools.dart';
import 'package:saber/pin/editor/text_selection_controller.dart';
import 'package:saber/pin/editor/tool_input.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/storage/notebook_store.dart';
import 'package:saber/pin/text/pdf_links.dart';
import 'package:saber/pin/text/pdf_text_cache.dart';
import 'package:saber/pin/viewport/page_layout.dart';
import 'package:saber/pin/viewport/pdf/pdf_rasterizer.dart';
import 'package:saber/pin/viewport/pdf/tile_cache.dart';
import 'package:saber/pin/viewport/pin_page_view.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';
import 'package:saber/pin/viewport/viewport_camera.dart';
import 'package:url_launcher/url_launcher.dart';

/// A Pin notebook, full screen.
class PinNotebookScreen extends StatefulWidget {
  const new({super.key, required this.path});

  /// Notebook folder, relative to Saber's documents folder.
  final String path;

  @override
  State<PinNotebookScreen> createState() => _PinNotebookScreenState();
}

class _PinNotebookScreenState extends State<PinNotebookScreen> {
  NotebookHandle? _handle;
  Object? _error;
  PdfRasterizer? _rasterizer;
  TileCache? _tiles;
  final _camera = ViewportCamera();
  final _tools = PinToolState();
  InkController? _ink;
  PdfTextCache? _texts;
  PdfLinkCache? _links;
  TextSelectionController? _selection;
  PinToolInput? _input;
  final _viewportKey = GlobalKey<PinViewportState>();
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // Save when the app goes to the background: the OS may kill it there.
    _lifecycle = AppLifecycleListener(onPause: _flush, onHide: _flush);
    _open();
  }

  Future<void> _open() async {
    try {
      final root = Directory(
        p.join(FileManager.documentsDirectory, _relative(widget.path)),
      );
      final handle = await pinNotebookStore.open(root);
      if (!mounted) {
        await handle.close();
        return;
      }
      PinLibrary.markRecentlyOpened(widget.path);
      final directory = handle.session.directory;
      if (!File(p.join(directory.root.path, PinLibrary.thumbnailName))
          .existsSync()) {
        PinLibrary.updateThumbnail(directory).ignore();
      }
      final rasterizer = PdfRasterizer(
        (asset) => handle.session.directory.assetFile(asset).path,
      );
      final texts = PdfTextCache(rasterizer.open);
      final links = PdfLinkCache(rasterizer.open);
      final ink = InkController(notebook: handle.notebook, tools: _tools);
      final selection = TextSelectionController(
        notebook: handle.notebook,
        texts: texts,
        links: links,
        onMessage: _showMessage,
        onLink: _followLink,
      );
      setState(() {
        _handle = handle;
        _ink = ink;
        _texts = texts;
        _links = links;
        _selection = selection;
        _input = PinToolInput(tools: _tools, ink: ink, text: selection);
        _rasterizer = rasterizer;
        _tiles = TileCache(
          rasterize: rasterizer.rasterize,
          budgetBytes: (Platform.isAndroid || Platform.isIOS ? 128 : 256) << 20,
        );
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  static String _relative(String path) =>
      path.startsWith('/') ? path.substring(1) : path;

  void _flush() => _handle?.flush().ignore();

  @override
  void dispose() {
    _lifecycle.dispose();
    _input?.dispose();
    _selection?.dispose();
    _texts?.dispose();
    _links?.dispose();
    _ink?.dispose();
    _tools.dispose();
    _tiles?.dispose();
    _rasterizer?.dispose().ignore();
    final handle = _handle;
    if (handle != null) {
      // Save, then refresh the preview Saber's home screens show.
      handle
          .close()
          .then((_) => PinLibrary.updateThumbnail(handle.session.directory))
          .ignore();
    }
    _camera.dispose();
    super.dispose();
  }

  void _undo() {
    final notebook = _handle?.notebook;
    if (notebook != null && !notebook.readOnly) notebook.undo();
  }

  void _redo() {
    final notebook = _handle?.notebook;
    if (notebook != null && !notebook.readOnly) notebook.redo();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _copySelection() {
    final selection = _selection?.selection.value;
    if (selection == null) return;
    Clipboard.setData(ClipboardData(text: selection.copyText));
    _showMessage('Testo copiato');
  }

  void _escape() => _selection?.clear();

  /// A tap with a finger (or with the hand tool) follows a PDF link.
  Future<void> _onTap(PageHit hit) async {
    final notebook = _handle?.notebook, links = _links;
    if (notebook == null || links == null) return;
    final source = notebook.loadedPage(hit.slot.pageId)?.background;
    if (source is! PdfBackground) return;
    final size = notebook.pageSize(hit.slot.pageId);
    // On touch screens nothing hovers first: load the links on the tap.
    final pageLinks =
        links.peek(source.asset, source.page, size) ??
        await links.of(source.asset, source.page, size);
    final link = pageLinks.at(hit.point);
    if (link != null && mounted) {
      await _followLink(hit.slot, source, link.target);
    }
  }

  MouseCursor _cursorAt(PageHit hit) {
    final selection = _selection;
    final tool = _tools.tool;
    if (selection == null || (tool != PinTool.text && tool != PinTool.hand)) {
      return MouseCursor.defer;
    }
    final cursor = selection.cursorAt(hit.slot, hit.point);
    if (_tools.tool == PinTool.text) return cursor;
    // Other tools: only show links, with the hand tool (pens draw on them).
    return _tools.tool == PinTool.hand && cursor == SystemMouseCursors.click
        ? cursor
        : MouseCursor.defer;
  }

  Future<void> _followLink(
    PageSlot slot,
    PdfBackground source,
    PdfLinkTarget target,
  ) async {
    final url = target.url;
    if (url != null) {
      // Only web and mail links: a PDF must not be able to open local files
      // or other apps.
      if (!_openableSchemes.contains(url.scheme.toLowerCase())) {
        _showMessage('Link non supportato: $url');
        return;
      }
      try {
        if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
          _showMessage('Impossibile aprire $url');
        }
      } on Object {
        _showMessage('Impossibile aprire $url');
      }
      return;
    }
    final pdfPage = target.pdfPage;
    final notebook = _handle?.notebook;
    if (pdfPage == null || notebook == null) return;
    final pageId = await _pageShowing(slot.pageId, source, pdfPage);
    if (!mounted) return;
    if (pageId == null) {
      _showMessage('La pagina ${pdfPage + 1} del PDF non è nel quaderno');
    } else {
      _viewportKey.currentState?.showPage(pageId);
    }
  }

  static const _openableSchemes = {'http', 'https', 'mailto'};

  /// How many unloaded pages a link may load while looking for its target.
  static const _maxPagesToLoad = 64;

  /// A page of the notebook that shows [pdfPage] of [from]'s PDF. Loaded
  /// pages first; then unloaded ones, starting where the target would be if
  /// the PDF's pages are in order around the page [fromPageId] holding the
  /// link, and loading at most [_maxPagesToLoad].
  Future<String?> _pageShowing(
    String fromPageId,
    PdfBackground from,
    int pdfPage,
  ) async {
    final notebook = _handle!.notebook;
    bool shows(PageData? data) => switch (data?.background) {
      PdfBackground(asset: final a, page: final n) =>
        a == from.asset && n == pdfPage,
      _ => false,
    };
    final ids = notebook.outline.pageIds.toList();
    for (final id in ids) {
      if (shows(notebook.loadedPage(id))) return id;
    }
    final guess = ids.indexOf(fromPageId) + (pdfPage - from.page);
    final unloaded = [
      for (final (i, id) in ids.indexed)
        if (notebook.loadedPage(id) == null) (i, id),
    ]..sort((a, b) => (a.$1 - guess).abs().compareTo((b.$1 - guess).abs()));
    for (final (_, id) in unloaded.take(_maxPagesToLoad)) {
      try {
        if (shows(await notebook.page(id))) return id;
      } on Object {
        // An unreadable page cannot be the target.
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final handle = _handle;
    final tiles = _tiles;
    final ink = _ink;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): _undo,
        const SingleActivator(
          LogicalKeyboardKey.keyZ,
          control: true,
          shift: true,
        ): _redo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redo,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true):
            _redo,
        const SingleActivator(LogicalKeyboardKey.keyC, control: true):
            _copySelection,
        const SingleActivator(LogicalKeyboardKey.keyC, meta: true):
            _copySelection,
        const SingleActivator(LogicalKeyboardKey.escape): _escape,
      },
      child: Focus(
        autofocus: true,
        child: _scaffold(context, handle, tiles, ink),
      ),
    );
  }

  Widget _scaffold(
    BuildContext context,
    NotebookHandle? handle,
    TileCache? tiles,
    InkController? ink,
  ) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          handle?.notebook.outline.title ??
              p.basenameWithoutExtension(widget.path),
        ),
        actions: [
          ListenableBuilder(
            listenable: _camera,
            builder: (context, _) =>
                Center(child: Text('${(_camera.scale * 100).round()}%')),
          ),
          IconButton(
            tooltip: 'Adatta alla larghezza',
            icon: const Icon(Icons.fit_screen),
            onPressed: handle == null ? null : _camera.fitWidth,
          ),
        ],
      ),
      body: switch ((handle, tiles, _error)) {
        (_, _, final Object error) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Impossibile aprire il quaderno:\n$error'),
          ),
        ),
        (final NotebookHandle handle, final TileCache tiles, _) => Stack(
          children: [
            Positioned.fill(
              child: PinViewport(
                key: _viewportKey,
                notebook: handle.notebook,
                camera: _camera,
                input: _input,
                onTap: (hit) => unawaited(_onTap(hit)),
                cursorAt: _cursorAt,
                overlayBuilder: (context, camera) => Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_selection case final selection?)
                      CustomPaint(
                        painter: TextSelectionPainter(
                          selection: selection.selection,
                          camera: camera,
                          color: Theme.of(context).colorScheme.primary
                              .withValues(alpha: 0.3),
                        ),
                      ),
                    if (ink != null)
                      CustomPaint(
                        painter: LiveInkPainter(
                          live: ink.live,
                          origin: camera.origin,
                          scale: camera.scale,
                        ),
                      ),
                  ],
                ),
                pageBuilder: (context, info) => PinPageView(
                  notebook: handle.notebook,
                  info: info,
                  tiles: tiles,
                  hidden: ink?.hidden,
                  assetPath: (asset) =>
                      handle.session.directory.assetFile(asset).path,
                ),
              ),
            ),
            if (_selection case final selection?)
              _SelectionMenu(
                selection: selection.selection,
                camera: _camera,
                onCopy: _copySelection,
              ),
          ],
        ),
        _ => const Center(child: CircularProgressIndicator()),
      },
      bottomNavigationBar: handle == null || handle.notebook.readOnly
          ? null
          : PinToolbar(
              tools: _tools,
              history: handle.notebook.history,
              historyChanges: handle.notebook,
              onUndo: _undo,
              onRedo: _redo,
            ),
    );
  }
}

/// Paints the selected PDF text, in screen coordinates.
class TextSelectionPainter extends CustomPainter {
  new({required this.selection, required this.camera, required this.color})
    : super(repaint: Listenable.merge([selection, camera]));

  final ValueListenable<PdfTextSelection?> selection;
  final ViewportCamera camera;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final current = selection.value;
    if (current == null) return;
    final paint = Paint()..color = color;
    final origin = current.slot.rect.topLeft;
    for (final rect in current.rects) {
      canvas.drawRect(camera.rectToScreen(rect.shift(origin)), paint);
    }
  }

  @override
  bool shouldRepaint(TextSelectionPainter old) =>
      old.selection != selection || old.color != color || old.camera != camera;
}

/// The small menu above a text selection.
class _SelectionMenu extends StatelessWidget {
  const new({
    required this.selection,
    required this.camera,
    required this.onCopy,
  });

  final ValueListenable<PdfTextSelection?> selection;
  final ViewportCamera camera;
  final VoidCallback onCopy;

  static const _height = 40.0;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([selection, camera]),
      builder: (context, _) {
        final current = selection.value;
        final rects = current?.rects ?? const [];
        if (current == null || rects.isEmpty) return const SizedBox.shrink();
        final first = camera.rectToScreen(
          rects.first.shift(current.slot.rect.topLeft),
        );
        final view = camera.viewSize;
        // Above the first line, or below it when there is no room.
        var top = first.top - _height - 8;
        if (top < 4) top = first.bottom + 8;
        if (top > view.height - _height || first.bottom < 0) {
          return const SizedBox.shrink();
        }
        final left = first.left.clamp(
          4.0,
          (view.width - 120).clamp(4.0, double.infinity),
        );
        return Positioned(
          left: left,
          top: top,
          height: _height,
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton.icon(
                  onPressed: onCopy,
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('Copia'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
