import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/app/pin_app.dart';
import 'package:saber/pin/app/pin_library.dart';
import 'package:saber/pin/editor/ink_controller.dart';
import 'package:saber/pin/editor/lasso_controller.dart';
import 'package:saber/pin/editor/lasso_overlay.dart';
import 'package:saber/pin/editor/markdown_editing.dart';
import 'package:saber/pin/editor/pin_toolbar.dart';
import 'package:saber/pin/editor/pin_tools.dart';
import 'package:saber/pin/editor/text_selection_controller.dart';
import 'package:saber/pin/editor/text_selection_overlay.dart';
import 'package:saber/pin/editor/tool_input.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/text_mark/text_mark_element.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/paper/paper_dialog.dart';
import 'package:saber/pin/paper/text_grid.dart';
import 'package:saber/pin/search/notebook_search.dart';
import 'package:saber/pin/search/search_ui.dart';
import 'package:saber/pin/sheets/post_it.dart';
import 'package:saber/pin/sheets/sheet_strip_view.dart';
import 'package:saber/pin/sheets/sheets_controller.dart';
import 'package:saber/pin/sidebar/notebook_sidebar.dart';
import 'package:saber/pin/sidebar/outline_index.dart';
import 'package:saber/pin/sidebar/page_commands.dart';
import 'package:saber/pin/sidebar/pdf_outline.dart';
import 'package:saber/pin/sidebar/view_position.dart';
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
  const new({
    super.key,
    required this.path,
    this.initialPageId,
    this.initialQuery,
    this.initialMatch = 0,
    this.preview = false,
  });

  /// Notebook folder, relative to Saber's documents folder.
  final String path;

  /// Opens on this page (e.g. a result of the search from Home).
  final String? initialPageId;

  /// Opens with the search bar showing this query.
  final String? initialQuery;

  /// Which match on [initialPageId] the search shows first (the result
  /// picked in the search from Home).
  final int initialMatch;

  /// Shown beside the search results: no tools (only scrolling), not added
  /// to Recent, and a button opens it full screen at the same place.
  final bool preview;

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
  MarkdownEditing? _markdown;
  LassoController? _lasso;

  /// Whether the pages show their text margins (the Write tool is on).
  final _writingGuides = ValueNotifier(false);

  void _onToolsChanged() {
    _writingGuides.value = _tools.tool == PinTool.write;
    _markdown?.newFontSize = _tools.writeFontSize;
  }

  /// Writing in a text shows its size in the toolbar.
  void _onWritingChanged() {
    final size = _markdown?.fontSize;
    if (size != null) _tools.writeFontSize = size;
  }

  /// New texts are as big as the notebook says, also after it changes.
  void _onTextSizeOfNotebook() {
    final notebook = _handle?.notebook;
    if (notebook == null) return;
    final size = TextGrid.of(notebook.outline.settings).size;
    if (size == _textSize) return;
    _textSize = size;
    // The toolbar shows the size of the text being written, if any.
    _tools.writeFontSize = _markdown?.fontSize ?? size;
    _markdown?.newFontSize = size;
  }

  double? _textSize;

  void _onFontSizePicked(double size) {
    _markdown
      ?..newFontSize = size
      ..setFontSize(size);
  }

  PinToolInput? _input;
  final _viewportKey = GlobalKey<PinViewportState>();
  NotebookSearch? _search;
  var _searchOpen = false;
  final _searchFocus = FocusNode();
  SearchHit? _shownHit;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _tools.addListener(_onToolsChanged);
    _camera.addListener(_onCameraMoved);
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
      if (!widget.preview) PinLibrary.markRecentlyOpened(widget.path);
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
      final ink = InkController(
        notebook: handle.notebook,
        tools: _tools,
        texts: texts,
      );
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
        _markdown = MarkdownEditing(notebook: handle.notebook)
          ..onMessage = _showMessage
          // After writing, Ctrl+Z, Canc… act on the pages again.
          ..onStopped = (() {
            if (mounted && !_searchFocus.hasFocus) _pagesFocus.requestFocus();
          })
          ..onCaretMoved = _keepInView
          ..onFollowPage = ((id) => _viewportKey.currentState?.showPage(id))
          ..newFontSize = _tools.writeFontSize
          ..addListener(_onWritingChanged);
        _onTextSizeOfNotebook();
        handle.notebook.addListener(_onTextSizeOfNotebook);
        _lasso = LassoController(
          notebook: handle.notebook,
          hidden: ink.hidden,
          slotOf: (id) => _viewportKey.currentState?.layout.slotOf(id),
          targetAt: (world) =>
              _viewportKey.currentState?.layout.dropTarget(world),
          heightOf: (element) =>
              element is MarkdownElement ? _markdown?.heightOf(element) : null,
          onMessage: _showMessage,
        )..addListener(_onLassoChanged);
        _input = PinToolInput(
          tools: _tools,
          ink: ink,
          text: selection,
          markdown: _markdown,
          onPlacePostIt: _placePostIt,
          lasso: _lasso,
        );
        _search = NotebookSearch(
          notebook: handle.notebook,
          texts: texts,
          // Reads pages without keeping them: a search must not load the
          // whole notebook into memory.
          readPage: handle.session.peekPage,
        )..addListener(_onSearchChanged);
        final query = widget.initialQuery;
        if (query != null && query.isNotEmpty) {
          _searchOpen = true;
          _search!.search(
            query,
            savedSearchOptions(),
            startPageId: widget.initialPageId,
            startMatch: widget.initialMatch,
          );
        }
        selection.selectedMark.addListener(_onMarkPicked);
        _rasterizer = rasterizer;
        _tiles = TileCache(
          rasterize: rasterizer.rasterize,
          budgetBytes: (Platform.isAndroid || Platform.isIOS ? 128 : 256) << 20,
        );
      });
      final page = widget.initialPageId;
      if (page != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showPageOrSheet(page);
        });
      } else if (!widget.preview) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _restorePosition());
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  static String _relative(String path) =>
      path.startsWith('/') ? path.substring(1) : path;

  void _flush() {
    _rememberPosition();
    _handle?.flush().ignore();
  }

  // ---- Sidebar and position ----

  /// Narrower than this, the sidebar opens over the pages instead of
  /// beside them.
  static const _wideScreen = 720.0;
  static const _minSidebar = 240.0;
  static const _maxSidebar = 480.0;

  /// Whether the sidebar is open beside the pages (remembered).
  var _sidebarOpen = stows.pinSidebarOpen.value;

  /// Whether it is open over the pages, on narrow screens (not remembered:
  /// it would cover the pages of the next notebook).
  var _sidebarOver = false;
  double _sidebarWidth = stows.pinSidebarWidth.value.clamp(
    _minSidebar,
    _maxSidebar,
  );

  /// The page being looked at and the height at the top of the view.
  final _place = ValueNotifier<NotebookPlace?>(null);

  /// Where the camera and the page were after going to a place picked in the
  /// sidebar: that place stays the current one until either moves. The last
  /// pages may not reach the top of a tall window, and the commands must act
  /// on the page that was picked, not on the one above it.
  ({Offset origin, double scale, double top})? _openedAt;

  /// While pages are being moved or removed: the current place is settled
  /// once, at the end.
  var _changingPages = false;

  double? _topOf(String? pageId) =>
      _viewportKey.currentState?.layout.slotOf(pageId ?? '')?.rect.top;

  /// The place picked in the sidebar, if the view is still there.
  NotebookPlace? get _pickedPlace {
    final place = _place.value;
    final top = _topOf(place?.pageId);
    if (top == null) return null;
    final now = (origin: _camera.origin, scale: _camera.scale, top: top);
    return _openedAt == now ? place : null;
  }

  void _setPicked(NotebookPlace place) {
    _openedAt = (
      origin: _camera.origin,
      scale: _camera.scale,
      top: _topOf(place.pageId)!,
    );
    _place.value = place;
  }

  void _onCameraMoved() {
    if (_changingPages || _pickedPlace != null) return;
    _openedAt = null;
    _place.value = _placeOnScreen();
  }

  /// Made when the sidebar first opens: it reads every page once.
  OutlineIndex? _outlineIndex;

  bool _isWide(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= _wideScreen;

  void _toggleSidebar() => setState(() {
    if (_isWide(context)) {
      _sidebarOpen = !_sidebarOpen;
      stows.pinSidebarOpen.value = _sidebarOpen;
    } else {
      _sidebarOver = !_sidebarOver;
    }
  });

  void _openPlace(NotebookPlace place) {
    if (_sidebarOver) setState(() => _sidebarOver = false);
    _pagesFocus.requestFocus();
    // A page just added is laid out in the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final viewport = mounted ? _viewportKey.currentState : null;
      if (viewport?.layout.slotOf(place.pageId) == null) return;
      viewport!.showPage(place.pageId, y: place.y);
      _setPicked(place);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Runs a [change] that moves or removes pages, then puts the page being
  /// looked at back where it was on the screen.
  Future<void> _keepingPlace(Future<void> Function() change) async {
    // Nobody may be left editing something that goes away.
    _markdown?.stop();
    _selection?.clear();
    _pagesFocus.requestFocus();
    final picked = _pickedPlace;
    final pageId = picked?.pageId ?? _pageOnScreen();
    final before = _topOf(pageId);
    _changingPages = true;
    try {
      await change();
    } on Object {
      _changingPages = false;
      _onCameraMoved();
      rethrow;
    }
    if (!mounted) return;
    _viewportKey.currentState?.stopInertia();
    // Read before the next frame, which may move it to fit fewer pages.
    final origin = _camera.origin.dy;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _changingPages = false;
      if (!mounted) return;
      final after = _topOf(pageId);
      if (before != null && after != null && after != before) {
        _camera.jumpTo(origin + after - before);
      }
      if (picked != null && after != null) {
        _setPicked(picked);
      } else {
        _openedAt = null;
        _onCameraMoved();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  // ---- Sheets at the sides of the pages ----

  final _sheets = SheetsController();

  /// Opens or closes a sheet, and only that one.
  void _toggleSheet(String pageId) {
    // Nobody may be left writing on a sheet that is not there any more.
    _markdown?.stop();
    _selection?.clear();
    _lasso?.clear();
    final open = !_sheets.isOpen(pageId);
    _sheets.setOpen(pageId, open: open);
    if (open) _revealSheet(pageId);
  }

  /// Opens sheet [pageId] and the ones it hangs from, or lowers a post-it;
  /// nothing for a page.
  void _openSheetsTo(String pageId) {
    final outline = _handle?.notebook.outline;
    String? id = pageId;
    while (id != null) {
      final place = outline?.attachmentOf(id);
      if (place?.attachment.isPostIt ?? false) {
        _sheets.setLifted(id, lifted: false);
      } else if (place != null) {
        _sheets.setOpen(id, open: true);
      }
      id = place?.mother;
    }
  }

  /// Shows a page from its start, or a sheet, opening it.
  void _showPageOrSheet(String pageId) {
    final outline = _handle?.notebook.outline;
    if (outline?.attachmentOf(pageId) == null) {
      _viewportKey.currentState?.showPage(pageId);
      return;
    }
    _openSheetsTo(pageId);
    _revealSheet(pageId);
  }

  /// Brings an open sheet or a post-it into view, moving as little as possible.
  void _revealSheet(String pageId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final viewport = mounted ? _viewportKey.currentState : null;
      final slot = viewport?.layout.slotOf(pageId);
      if (viewport == null || slot == null || !slot.isAttached) return;
      final strip = viewport.layout.stripOf(pageId)?.rect ?? slot.rect;
      viewport.stopInertia();
      _camera.reveal(slot.rect.expandToInclude(strip));
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _attachSheet(String mother, SheetSide side) {
    final notebook = _handle?.notebook;
    if (notebook == null || notebook.readOnly) return;
    if (_sidebarOver) setState(() => _sidebarOver = false);
    final id = addBlankSheet(notebook, mother, side);
    if (id == null) {
      _showMessage('No room left on that side: make a sheet smaller.');
      return;
    }
    // A sheet can be asked from the menu of a closed one.
    if (notebook.outline.positionOfPage(mother) == null) {
      _sheets.setOpen(mother, open: true);
    }
    _sheets.setOpen(id, open: true);
    _revealSheet(id);
  }

  // ---- Lasso ----

  var _couldPaste = LassoController.canPaste;

  /// The paste button wakes up when something is copied.
  void _onLassoChanged() {
    if (_couldPaste == LassoController.canPaste) return;
    setState(() => _couldPaste = LassoController.canPaste);
  }

  /// Pastes in the middle of the screen.
  void _paste() {
    final lasso = _lasso, center = _camera.visibleWorld.center;
    final slot = _viewportKey.currentState?.layout.nearest(center);
    if (lasso == null || slot == null || !LassoController.canPaste) return;
    if (lasso.notebook.readOnly) return;
    _tools.select(PinTool.lasso);
    lasso.paste(slot.pageId, center - slot.rect.topLeft);
  }

  // ---- Post-its ----

  /// The post-it just placed, for as long as a double click lasts: its
  /// sticky side is under the pointer, and the second click must not lift it.
  String? _justPlaced;
  Timer? _placedTimer;

  void _toggleNote(String pageId) {
    if (pageId == _justPlaced) return;
    // Nobody may be left writing on a post-it that is not there any more.
    _markdown?.stop();
    _selection?.clear();
    _lasso?.clear();
    _sheets.setLifted(pageId, lifted: !_sheets.isLifted(pageId));
  }

  /// Puts a post-it where a page, a sheet or another post-it was clicked and starts writing on it.
  void _placePostIt(PageHit hit) {
    final notebook = _handle?.notebook;
    if (notebook == null || notebook.readOnly) return;
    // Beside the page, or between two.
    if (!(Offset.zero & hit.slot.rect.size).contains(hit.point)) return;
    final step = Object();
    final id = addPostItAt(
      notebook,
      hit.slot.pageId,
      hit.point,
      mergeKey: step,
    );
    _justPlaced = id;
    _placedTimer?.cancel();
    _placedTimer = Timer(kDoubleTapTimeout, () => _justPlaced = null);
    _tools.select(PinTool.write);
    _markdown?.create(id, mergeKey: step);
  }

  Future<void> _deleteSheet(String pageId) async {
    final notebook = _handle?.notebook;
    if (notebook == null) return;
    final isPostIt =
        notebook.outline.attachmentOf(pageId)?.attachment.isPostIt ?? false;
    try {
      await _keepingPlace(() => notebook.deletePages({pageId}));
    } on Object {
      _showMessage('Not deleted: a sheet cannot be read.');
      return;
    }
    _showMessage(
      '${isPostIt ? 'Post-it' : 'Sheet'} deleted. Ctrl+Z brings it back.',
    );
  }

  /// The menu of a page, or of a sheet and its strip.
  /// A right click on the text being written.
  Future<void> _openTextMenu(MarkdownEditing markdown, Offset global) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final selected = markdown.hasSelection;
    final action = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        overlay.globalToLocal(global) & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          enabled: selected,
          value: markdown.cut,
          child: const Text('Cut'),
        ),
        PopupMenuItem(
          enabled: selected,
          value: markdown.copy,
          child: const Text('Copy'),
        ),
        PopupMenuItem(
          value: () => unawaited(markdown.paste()),
          child: const Text('Paste'),
        ),
        PopupMenuItem(
          value: markdown.selectAll,
          child: const Text('Select all'),
        ),
      ],
    );
    if (!mounted || !markdown.isActive) return;
    markdown.focusNode.requestFocus();
    action?.call();
  }

  /// Pans just enough to see [caret] (on screen) while writing.
  void _keepInView(Rect caret) {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final view = (Offset.zero & box.size).deflate(
      min(24, box.size.shortestSide / 4),
    );
    final local = caret.shift(-box.localToGlobal(Offset.zero));
    double by(double start, double end, double from, double to) => start < from
        ? from - start
        : end > to
        ? max(to - end, from - start)
        : 0;
    final pan = Offset(
      by(local.left, local.right, view.left, view.right),
      by(local.top, local.bottom, view.top, view.bottom),
    );
    if (pan != Offset.zero) _camera.panByScreen(pan);
  }

  Future<void> _openPageMenu(String pageId, Offset global) async {
    final notebook = _handle?.notebook;
    if (notebook == null || notebook.readOnly || widget.preview) return;
    if (_markdown case final markdown?
        when markdown.isWritingAt(pageId, global)) {
      await _openTextMenu(markdown, global);
      return;
    }
    final sheet = notebook.outline.attachmentOf(pageId)?.attachment;
    if (sheet != null && sheet.isPostIt) {
      await showPostItMenu(
        context,
        global: global,
        notebook: notebook,
        pageId: pageId,
        onDelete: () => unawaited(_deleteSheet(pageId)),
        onMessage: _showMessage,
      );
      return;
    }
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;

    PopupMenuItem<VoidCallback> attach(SheetSide side, String label) {
      final room = sheetRoom(notebook, pageId, side) >= minSheetSize.height;
      return PopupMenuItem(
        enabled: room,
        value: () => _attachSheet(pageId, side),
        child: Text(room ? label : '$label (no room)'),
      );
    }

    final action = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        overlay.globalToLocal(global) & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          value: () => unawaited(
            choosePaper(context, notebook, [pageId], onMessage: _showMessage),
          ),
          child: const Text('Paper…'),
        ),
        if (sheet == null) ...[
          attach(SheetSide.right, 'Attach a sheet on the right'),
          attach(SheetSide.left, 'Attach a sheet on the left'),
        ] else ...[
          PopupMenuItem(
            value: () => _toggleSheet(pageId),
            child: Text(
              _sheets.isOpen(pageId) ? 'Close the sheet' : 'Open the sheet',
            ),
          ),
          attach(sheet.side, 'Attach another sheet at the side'),
          PopupMenuItem(
            value: () => unawaited(_deleteSheet(pageId)),
            child: const Text('Delete the sheet'),
          ),
        ],
      ],
    );
    if (mounted) action?.call();
  }

  /// The top of the view, as [PinViewportState.showPage] takes it.
  NotebookPlace? _placeOnScreen() {
    final layout = _viewportKey.currentState?.layout;
    final slot = layout?.slotOf(_pageOnScreen() ?? '');
    if (layout == null || slot == null) return null;
    final y = _camera.visibleWorld.top - slot.rect.top + layout.gap / 2;
    return (pageId: slot.pageId, y: y.clamp(0, slot.rect.height).toDouble());
  }

  void _rememberPosition() {
    final notebook = _handle?.notebook;
    final layout = _viewportKey.currentState?.layout;
    if (widget.preview || notebook == null || layout == null) return;
    if (_camera.viewSize.isEmpty) return;
    final origin = _camera.origin;
    final slot = layout.nearestPage(origin);
    if (slot == null) return;
    ViewPosition(
      pageId: slot.pageId,
      x: origin.dx - slot.rect.left,
      y: origin.dy - slot.rect.top,
      zoom: _camera.relativeZoom,
    ).save(notebook.outline.id);
  }

  void _restorePosition() {
    final notebook = _handle?.notebook;
    if (!mounted || notebook == null) return;
    final position = ViewPosition.read(notebook.outline.id);
    if (position == null) return;
    // The page may have been deleted since, here or on another device.
    final slot = _viewportKey.currentState?.layout.slotOf(position.pageId);
    if (slot == null || _camera.viewSize.isEmpty) return;
    _camera.restore(
      slot.rect.topLeft + Offset(position.x, position.y),
      position.zoom,
    );
  }

  @override
  void deactivate() {
    // Here and not in dispose: the pages are still laid out.
    _rememberPosition();
    super.deactivate();
  }

  /// The pages with the sidebar at their left, or over them.
  Widget _withSidebar(BuildContext context, Widget pages) {
    final handle = _handle;
    final wide = _isWide(context);
    final open =
        !widget.preview &&
        handle != null &&
        (wide ? _sidebarOpen : _sidebarOver);
    final sidebar = open
        ? NotebookSidebar(
            key: _sidebarKey,
            notebook: handle.notebook,
            index: _outlineIndex ??= OutlineIndex(
              notebook: handle.notebook,
              readPage: handle.session.peekPage,
              readPdfOutline: (asset) async =>
                  readPdfOutline(await _rasterizer!.open(asset)),
            ),
            place: _place,
            onOpen: _openPlace,
            onMessage: _showMessage,
            keepingPlace: _keepingPlace,
            onAttach: _attachSheet,
            tiles: _tiles!,
            assetPath: (asset) =>
                handle.session.directory.assetFile(asset).path,
          )
        : null;
    // The pages keep their place in the tree whether the sidebar is open or
    // not, so opening it does not rebuild them from scratch.
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sidebar != null && wide) ...[
          SizedBox(width: _sidebarWidth, child: sidebar),
          MouseRegion(
            cursor: SystemMouseCursors.resizeColumn,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (details) => setState(() {
                _sidebarWidth = (_sidebarWidth + details.delta.dx).clamp(
                  _minSidebar,
                  _maxSidebar,
                );
              }),
              onHorizontalDragEnd: (_) =>
                  stows.pinSidebarWidth.value = _sidebarWidth,
              child: const SizedBox(width: 8, child: VerticalDivider(width: 8)),
            ),
          ),
        ],
        Expanded(
          key: const ValueKey('pages'),
          child: Stack(
            children: [
              Positioned.fill(child: pages),
              if (sidebar != null && !wide) ...[
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _toggleSidebar,
                    child: const ColoredBox(color: Colors.black38),
                  ),
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: min(300, MediaQuery.sizeOf(context).width * 0.85),
                  child: sidebar,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// Keeps what is collapsed when the window becomes narrow or wide.
  final _sidebarKey = GlobalKey();

  /// The preview follows the result picked beside it.
  @override
  void didUpdateWidget(PinNotebookScreen old) {
    super.didUpdateWidget(old);
    if (old.initialPageId == widget.initialPageId &&
        old.initialQuery == widget.initialQuery &&
        old.initialMatch == widget.initialMatch) {
      return;
    }
    final query = widget.initialQuery;
    if (query != null && query.isNotEmpty && _search != null) {
      _shownHit = null;
      _searchOpen = true;
      _search!.search(
        query,
        savedSearchOptions(),
        startPageId: widget.initialPageId,
        startMatch: widget.initialMatch,
      );
    }
    final page = widget.initialPageId;
    if (page != null) _showPageOrSheet(page);
  }

  /// Opens this notebook full screen (from the preview), where it is shown.
  void _openFull() {
    var page = _pageOnScreen();
    int? match;
    // A result on a sheet that is in view: that sheet, opened there too.
    final hit = _searchOpen ? _search?.currentHit : null;
    final slot = _viewportKey.currentState?.layout.slotOf(hit?.pageId ?? '');
    if (hit != null &&
        slot != null &&
        slot.isAttached &&
        slot.rect.overlaps(_camera.visibleWorld)) {
      page = hit.pageId;
      match = _search!.hitsOn(hit.pageId).indexOf(hit);
    }
    unawaited(
      context.push(
        PinRoutes.notebookPath(
          widget.path,
          page: page,
          query: _searchOpen ? _search?.query : null,
          match: match,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _placedTimer?.cancel();
    _tools.removeListener(_onToolsChanged);
    _writingGuides.dispose();
    _lifecycle.dispose();
    _search?.dispose();
    _outlineIndex?.dispose();
    _markdown?.dispose();
    _lasso?.dispose();
    _searchFocus.dispose();
    _pagesFocus.dispose();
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
      handle.notebook.removeListener(_onTextSizeOfNotebook);
      // Save, then refresh the preview Saber's home screens show.
      handle
          .close()
          .then((_) {
            if (!widget.preview) {
              return PinLibrary.updateThumbnail(handle.session.directory);
            }
          })
          // Ready for the search from Home.
          .then((_) => warmPdfText(handle.session.directory.root))
          .ignore();
    }
    _camera.dispose();
    _place.dispose();
    _sheets.dispose();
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
    if (_lasso?.selection != null) {
      _lasso!.copy();
      return;
    }
    final text =
        _selection?.selection.value?.copyText ??
        _selection?.selectedMark.value?.mark.text;
    if (text == null || text.isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    _showMessage('Text copied');
  }

  void _escape() {
    _selection?.clear();
    _lasso?.clear();
  }

  void _openSearch() {
    if (_search == null) return;
    if (_searchOpen) {
      _searchFocus.requestFocus();
      return;
    }
    setState(() => _searchOpen = true);
  }

  void _closeSearch() {
    _search?.clear();
    _shownHit = null;
    setState(() => _searchOpen = false);
    _pagesFocus.requestFocus();
  }

  /// The page at a third of the screen's height: where a search starts.
  String? _pageOnScreen() {
    final layout = _viewportKey.currentState?.layout;
    final view = _camera.viewSize;
    return layout
        ?.nearestPage(_camera.toWorld(Offset(view.width / 2, view.height / 3)))
        ?.pageId;
  }

  /// Where what is inserted from the toolbar goes: the sheet in the middle of
  /// the screen, or else the page.
  String? _writingPage() {
    final slot = _viewportKey.currentState?.layout.nearest(
      _camera.toWorld(_camera.viewSize.center(Offset.zero)),
    );
    return slot != null && slot.isAttached ? slot.pageId : _pageOnScreen();
  }

  /// Brings the current search result into view when it changes.
  void _onSearchChanged() {
    final hit = _search?.currentHit;
    if (hit == null || identical(hit, _shownHit)) return;
    // Deleted since it was found.
    final outline = _handle?.notebook.outline;
    if (outline == null || !outline.containsPage(hit.pageId)) return;
    _openSheetsTo(hit.pageId);
    final slot = _viewportKey.currentState?.layout.slotOf(hit.pageId);
    if (slot == null || _camera.viewSize.isEmpty) {
      // Pages not laid out yet (just opened): try again after this frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onSearchChanged();
      });
      return;
    }
    _shownHit = hit;
    final visible = _camera.visibleWorld;
    final Rect target;
    if (hit.rects.isNotEmpty) {
      target = hit.rects
          .reduce((a, b) => a.expandToInclude(b))
          .shift(slot.rect.topLeft);
    } else {
      final y = slot.rect.top + (hit.y ?? 0);
      target = Rect.fromLTWH(slot.rect.left, y, slot.rect.width, 1);
    }
    // Already fully on screen: do not move.
    if (visible.contains(target.topLeft) &&
        visible.contains(target.bottomRight)) {
      return;
    }
    _camera.jumpTo(target.top - visible.height / 3);
    // A sheet may also be out of view at the side.
    if (slot.isAttached) _revealSheet(hit.pageId);
  }

  /// The color a new mark of [style] takes (the Text tool's two colors).
  int _markColor(TextMarkStyle style) => _tools.markColor(style).toARGB32();

  /// Picking a mark shows its kind's color in the color bar.
  void _onMarkPicked() {
    final picked = _selection?.selectedMark.value;
    if (picked == null) return;
    _tools.editsHighlightColor = picked.mark.style == TextMarkStyle.highlight;
  }

  /// A color picked with the Text tool also recolors the picked mark.
  void _onColorPicked(Color color) {
    if (_tools.tool == PinTool.lasso) {
      _lasso?.recolor(color);
      return;
    }
    final controller = _selection, notebook = _handle?.notebook;
    final picked = controller?.selectedMark.value;
    if (picked == null || notebook == null || notebook.readOnly) return;
    if (_tools.tool != PinTool.text) return;
    final changed = picked.mark.copyWith(color: _markColor(picked.mark.style));
    if (changed.color == picked.mark.color) return;
    notebook.updateElements(picked.slot.pageId, [changed]);
    controller!.selectMark(picked.slot, changed);
  }

  /// Marks the selected text with [style], or changes the picked mark.
  void _mark(TextMarkStyle style) {
    final controller = _selection, notebook = _handle?.notebook;
    if (controller == null || notebook == null || notebook.readOnly) return;
    final text = controller.selection.value;
    if (text != null) {
      final rects = text.rects;
      if (rects.isEmpty) return;
      notebook.addElements(text.slot.pageId, [
        TextMarkElement.fromText(
          id: PinId.element(),
          style: style,
          color: _markColor(style),
          text: text.text,
          start: text.start,
          end: text.end,
          pdf: text.source.asset,
          page: text.source.page,
        ),
      ]);
      controller.clear();
      return;
    }
    final picked = controller.selectedMark.value;
    if (picked == null || picked.mark.style == style) return;
    // Switching between highlight and line also switches pen color.
    final sameKind =
        (picked.mark.style == TextMarkStyle.highlight) ==
        (style == TextMarkStyle.highlight);
    final changed = picked.mark.copyWith(
      style: style,
      color: sameKind ? null : _markColor(style),
    );
    notebook.updateElements(picked.slot.pageId, [changed]);
    controller.selectMark(picked.slot, changed);
  }

  void _deleteMark() {
    if (_lasso?.selection != null) {
      _lasso!.delete();
      return;
    }
    final controller = _selection, notebook = _handle?.notebook;
    final picked = controller?.selectedMark.value;
    if (picked == null || notebook == null || notebook.readOnly) return;
    notebook.removeElements(picked.slot.pageId, {picked.mark.id});
    controller!.clear();
  }

  /// A tap with a finger (or with the hand tool) follows a PDF link.
  Future<void> _onTap(PageHit hit, Offset global) async {
    final notebook = _handle?.notebook, links = _links;
    if (notebook == null || links == null) return;
    // A finger scrolls, but its tap uses the tool.
    if (_tools.tool == PinTool.postIt && !widget.preview) {
      _placePostIt(hit);
      return;
    }
    // A code block's copy button works with every tool.
    if (_markdown?.tryCopy(hit.slot.pageId, global) ?? false) {
      return;
    }
    if (_tools.tool == PinTool.lasso && !widget.preview) {
      _lasso?.tap(hit.slot.pageId, hit.point, _camera.scale);
      return;
    }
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
    if (tool == PinTool.write) return SystemMouseCursors.text;
    if (tool == PinTool.postIt) return SystemMouseCursors.copy;
    if (tool == PinTool.lasso) {
      final over = _lasso?.at(hit.slot.rect.topLeft + hit.point, _camera.scale);
      return over?.corner ?? false
          ? SystemMouseCursors.resizeUpLeftDownRight
          : over?.inside ?? false
          ? SystemMouseCursors.move
          : SystemMouseCursors.precise;
    }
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
        _showMessage('Unsupported link: $url');
        return;
      }
      try {
        if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
          _showMessage('Cannot open $url');
        }
      } on Object {
        _showMessage('Cannot open $url');
      }
      return;
    }
    final pdfPage = target.pdfPage;
    final notebook = _handle?.notebook;
    if (pdfPage == null || notebook == null) return;
    final pageId = await _pageShowing(slot.pageId, source, pdfPage);
    if (!mounted) return;
    if (pageId == null) {
      _showMessage('Page ${pdfPage + 1} of the PDF is not in the notebook');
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
    // Ctrl+F works everywhere; the page shortcuts (Canc, Ctrl+C, Ctrl+Z…)
    // only when the pages have focus, so text fields (the search bar) keep
    // their own Canc, Ctrl+C and Ctrl+Z.
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _openSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _openSearch,
      },
      child: _scaffold(context, handle, tiles, ink),
    );
  }

  /// The shortcuts that act on the pages.
  late final _pageShortcuts = <ShortcutActivator, VoidCallback>{
    const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
    const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): _undo,
    const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true):
        _redo,
    const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redo,
    const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true):
        _redo,
    const SingleActivator(LogicalKeyboardKey.keyC, control: true):
        _copySelection,
    const SingleActivator(LogicalKeyboardKey.keyC, meta: true): _copySelection,
    for (final (control, meta) in [(true, false), (false, true)]) ...{
      SingleActivator(LogicalKeyboardKey.keyV, control: control, meta: meta):
          _paste,
      SingleActivator(
        LogicalKeyboardKey.keyX,
        control: control,
        meta: meta,
      ): () =>
          _lasso?.cut(),
    },
    const SingleActivator(LogicalKeyboardKey.escape): _escape,
    const SingleActivator(LogicalKeyboardKey.delete): _deleteMark,
    const SingleActivator(LogicalKeyboardKey.backspace): _deleteMark,
  };

  /// The page shortcuts act only when the pages themselves have the
  /// keyboard: in a text field (search, the Markdown editor) Canc, Ctrl+C
  /// and Ctrl+Z belong to the text. The preview has none (it only shows).
  KeyEventResult _onPageKey(FocusNode node, KeyEvent event) {
    if (widget.preview || FocusManager.instance.primaryFocus != _pagesFocus) {
      return KeyEventResult.ignored;
    }
    for (final MapEntry(key: activator, value: action)
        in _pageShortcuts.entries) {
      if (activator.accepts(event, HardwareKeyboard.instance)) {
        action();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// Focus of the pages: taken back by a click on them or by closing the
  /// search bar.
  final _pagesFocus = FocusNode(debugLabel: 'pages');

  Widget _scaffold(
    BuildContext context,
    NotebookHandle? handle,
    TileCache? tiles,
    InkController? ink,
  ) {
    return Scaffold(
      appBar: AppBar(
        // The preview sits beside the results, which have the back arrow.
        automaticallyImplyLeading: !widget.preview,
        title: Row(
          children: [
            if (!widget.preview)
              IconButton(
                tooltip: 'Sidebar',
                icon: const Icon(Icons.view_sidebar_outlined),
                onPressed: handle == null ? null : _toggleSidebar,
              ),
            Flexible(
              child: Text(
                handle?.notebook.outline.title ??
                    p.basenameWithoutExtension(widget.path),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        bottom: _searchOpen && _search != null
            ? PreferredSize(
                preferredSize: const Size.fromHeight(52),
                child: NotebookSearchBar(
                  // A new query from outside (the preview) refills the field.
                  search: _search!,
                  focusNode: _searchFocus,
                  onClose: _closeSearch,
                  startPageId: _pageOnScreen,
                ),
              )
            : null,
        actions: [
          if (widget.preview)
            IconButton(
              tooltip: 'Open full screen',
              icon: const Icon(Icons.open_in_full),
              onPressed: handle == null ? null : _openFull,
            ),
          IconButton(
            tooltip: 'Search (Ctrl+F)',
            icon: const Icon(Icons.search),
            onPressed: handle == null ? null : _openSearch,
          ),
          ListenableBuilder(
            listenable: _camera,
            builder: (context, _) =>
                Center(child: Text('${(_camera.scale * 100).round()}%')),
          ),
          IconButton(
            tooltip: 'Fit to width',
            icon: const Icon(Icons.fit_screen),
            onPressed: handle == null ? null : _camera.fitWidth,
          ),
        ],
      ),
      body: _withSidebar(
        context,
        Focus(
          focusNode: _pagesFocus,
          autofocus: true,
          onKeyEvent: _onPageKey,
          child: Listener(
            // A click on the pages gives them the keyboard, unless it
            // started writing text (the editor keeps it).
            onPointerDown: (_) {
              if (!(_markdown?.isActive ?? false)) _pagesFocus.requestFocus();
            },
            child: switch ((handle, tiles, _error)) {
              (_, _, final Object error) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('Cannot open the notebook:\n$error'),
                ),
              ),
              (final NotebookHandle handle, final TileCache tiles, _) => Stack(
                children: [
                  Positioned.fill(
                    child: PinViewport(
                      key: _viewportKey,
                      notebook: handle.notebook,
                      camera: _camera,
                      input: widget.preview ? null : _input,
                      sheets: _sheets,
                      onMenu: (hit, global) =>
                          unawaited(_openPageMenu(hit.slot.pageId, global)),
                      buildStrip: (context, strip, scale) => SheetStripView(
                        notebook: handle.notebook,
                        strip: strip,
                        scale: scale,
                        onTap: () => _toggleSheet(strip.pageId),
                        onMenu: (global) =>
                            unawaited(_openPageMenu(strip.pageId, global)),
                      ),
                      buildNoteStrip: (context, strip, scale) =>
                          PostItStripView(
                            notebook: handle.notebook,
                            sheets: _sheets,
                            strip: strip,
                            worldAt: (global) =>
                                _viewportKey.currentState!.worldAt(global),
                            targetAt: (world) => _viewportKey
                                .currentState!
                                .layout
                                .dropTarget(world),
                            canMove:
                                !widget.preview && !handle.notebook.readOnly,
                            onTap: () => _toggleNote(strip.pageId),
                            onMenu: (global) =>
                                unawaited(_openPageMenu(strip.pageId, global)),
                          ),
                      onTap: (hit, global) => unawaited(_onTap(hit, global)),
                      cursorAt: _cursorAt,
                      overlayBuilder: (context, camera) => Stack(
                        fit: StackFit.expand,
                        children: [
                          if (_search case final search?)
                            CustomPaint(
                              painter: SearchHighlightPainter(
                                search: search,
                                camera: camera,
                                visibleSlots: (world) =>
                                    _viewportKey.currentState?.layout.visible(
                                      world,
                                    ) ??
                                    const [],
                              ),
                            ),
                          if (_selection case final selection?)
                            CustomPaint(
                              painter: TextSelectionPainter(
                                selection: selection.selection,
                                selectedMark: selection.selectedMark,
                                camera: camera,
                                color: Theme.of(context).colorScheme.primary
                                    .withValues(alpha: 0.3),
                              ),
                            ),
                          if (_lasso case final lasso?)
                            LassoOverlay(
                              lasso: lasso,
                              camera: camera,
                              buildElements: (slot, ids) => PinPageView(
                                notebook: handle.notebook,
                                info: PageViewInfo(
                                  slot: slot,
                                  scale: camera.scale,
                                  visible: Rect.zero,
                                ),
                                tiles: tiles,
                                only: ids,
                                assetPath: (asset) => handle.session.directory
                                    .assetFile(asset)
                                    .path,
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
                        markdown: _markdown,
                        writingGuides: _writingGuides,
                        assetPath: (asset) =>
                            handle.session.directory.assetFile(asset).path,
                      ),
                    ),
                  ),
                  if (_lasso case final lasso?)
                    LassoMenu(lasso: lasso, camera: _camera),
                  if (_selection case final selection?)
                    TextSelectionMenu(
                      selection: selection.selection,
                      selectedMark: selection.selectedMark,
                      camera: _camera,
                      onCopy: _copySelection,
                      canEdit: !handle.notebook.readOnly,
                      onMark: _mark,
                      onDelete: _deleteMark,
                    ),
                ],
              ),
              _ => const Center(child: CircularProgressIndicator()),
            },
          ),
        ),
      ),
      bottomNavigationBar:
          widget.preview || handle == null || handle.notebook.readOnly
          ? null
          : PinToolbar(
              tools: _tools,
              history: handle.notebook.history,
              historyChanges: handle.notebook,
              onUndo: _undo,
              onRedo: _redo,
              onColorPicked: _onColorPicked,
              onPaste: () => LassoController.canPaste ? _paste : null,
              onFontSizePicked: _onFontSizePicked,
              onInsert: (snippet) =>
                  _markdown?.insertSnippet(snippet, pageId: _writingPage()),
            ),
    );
  }
}
