import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/pin/app/pin_app.dart';
import 'package:saber/pin/app/pin_library.dart';
import 'package:saber/pin/editor/ink_controller.dart';
import 'package:saber/pin/editor/pin_toolbar.dart';
import 'package:saber/pin/editor/pin_tools.dart';
import 'package:saber/pin/storage/notebook_store.dart';
import 'package:saber/pin/viewport/pdf/pdf_rasterizer.dart';
import 'package:saber/pin/viewport/pdf/tile_cache.dart';
import 'package:saber/pin/viewport/pin_page_view.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';
import 'package:saber/pin/viewport/viewport_camera.dart';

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
      setState(() {
        _handle = handle;
        _ink = InkController(notebook: handle.notebook, tools: _tools);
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
        (final NotebookHandle handle, final TileCache tiles, _) => PinViewport(
          notebook: handle.notebook,
          camera: _camera,
          input: ink,
          overlayBuilder: ink == null
              ? null
              : (context, camera) => CustomPaint(
                  painter: LiveInkPainter(
                    live: ink.live,
                    origin: camera.origin,
                    scale: camera.scale,
                  ),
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
