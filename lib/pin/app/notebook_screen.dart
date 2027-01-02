import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_files.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/pin_notebook_files.dart';
import 'package:ping_notes/pin/app/pin_sync.dart';
import 'package:ping_notes/pin/app/share_notebook.dart';
import 'package:ping_notes/pin/app/sync_badge.dart';
import 'package:ping_notes/pin/editor/ink_controller.dart';
import 'package:ping_notes/pin/editor/laser.dart';
import 'package:ping_notes/pin/editor/lasso_controller.dart';
import 'package:ping_notes/pin/editor/lasso_overlay.dart';
import 'package:ping_notes/pin/editor/markdown_editing.dart';
import 'package:ping_notes/pin/editor/number_panel.dart';
import 'package:ping_notes/pin/editor/pin_toolbar.dart';
import 'package:ping_notes/pin/editor/pin_tools.dart';
import 'package:ping_notes/pin/editor/tap_gestures.dart';
import 'package:ping_notes/pin/editor/text_selection_controller.dart';
import 'package:ping_notes/pin/editor/text_selection_overlay.dart';
import 'package:ping_notes/pin/editor/tool_input.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:ping_notes/pin/history/history_screen.dart';
import 'package:ping_notes/pin/history/notebook_history.dart';
import 'package:ping_notes/pin/history/past_bar.dart';
import 'package:ping_notes/pin/history/restore.dart';
import 'package:ping_notes/pin/images/image_clipboard.dart';
import 'package:ping_notes/pin/images/image_sources.dart';
import 'package:ping_notes/pin/images/insert_images.dart';
import 'package:ping_notes/pin/merge/conflict_bar.dart';
import 'package:ping_notes/pin/merge/solve_conflict.dart';
import 'package:ping_notes/pin/merge/version_labels.dart';
import 'package:ping_notes/pin/merge/versions_beside.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/paper/paper.dart';
import 'package:ping_notes/pin/paper/paper_dialog.dart';
import 'package:ping_notes/pin/paper/text_grid.dart';
import 'package:ping_notes/pin/ruler/guide.dart';
import 'package:ping_notes/pin/ruler/ruler_controller.dart';
import 'package:ping_notes/pin/ruler/ruler_view.dart';
import 'package:ping_notes/pin/search/notebook_search.dart';
import 'package:ping_notes/pin/search/search_ui.dart';
import 'package:ping_notes/pin/sheets/post_it.dart';
import 'package:ping_notes/pin/sheets/sheet_strip_view.dart';
import 'package:ping_notes/pin/sheets/sheets_controller.dart';
import 'package:ping_notes/pin/sidebar/notebook_sidebar.dart';
import 'package:ping_notes/pin/sidebar/outline_index.dart';
import 'package:ping_notes/pin/sidebar/page_commands.dart';
import 'package:ping_notes/pin/sidebar/pdf_outline.dart';
import 'package:ping_notes/pin/sidebar/view_position.dart';
import 'package:ping_notes/pin/storage/notebook_store.dart';
import 'package:ping_notes/pin/storage/outside_files.dart';
import 'package:ping_notes/pin/text/pdf_links.dart';
import 'package:ping_notes/pin/text/pdf_text_cache.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pdf/pdf_rasterizer.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_cache.dart';
import 'package:ping_notes/pin/viewport/pen_presence.dart';
import 'package:ping_notes/pin/viewport/pin_page_view.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';
import 'package:ping_notes/pin/zoom_window/zoom_window.dart';
import 'package:ping_notes/pin/zoom_window/zoom_window_view.dart';
import 'package:url_launcher/url_launcher.dart';

/// A point of a page, in its own points.
typedef PagePoint = ({String pageId, Offset point});

/// A Pin notebook, full screen.
class PinNotebookScreen extends StatefulWidget {
  const new({
    super.key,
    required this.path,
    this.initialPageId,
    this.initialQuery,
    this.initialMatch = 0,
    this.preview = false,
    this.past,
  });

  /// Notebook folder, relative to the documents folder.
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

  /// Shows the notebook as it was then, read-only. Pops with a
  /// [HistoryResult] when something of it was brought back.
  final HistoryPoint? past;

  @override
  State<PinNotebookScreen> createState() => _PinNotebookScreenState();
}

class _PinNotebookScreenState extends State<PinNotebookScreen>
    with TickerProviderStateMixin {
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
  final _laser = LaserController();

  final _pen = PenPresence();

  late final _ruler = RulerController(camera: _camera, linesAt: _linesAt);

  /// The lines of the paper at a point of the world.
  PaperLines? _linesAt(Offset world) {
    final notebook = _handle?.notebook;
    final slot = _viewportKey.currentState?.layout.nearest(world);
    if (notebook == null || slot == null) return null;
    final lines = PaperPainter.of(
      notebook.loadedPage(slot.pageId)?.background,
      page: notebook.pageSize(slot.pageId),
      settings: notebook.outline.settings,
      stick: notebook.stickOf(slot.pageId),
    )?.lines;
    return lines == null
        ? null
        : (
            corner: slot.rect.topLeft + lines.corner,
            step: lines.step,
            columns: lines.columns,
          );
  }

  /// The part of the page to write on shown large, if it is.
  ZoomWindow? _zoomWindow;

  void _toggleZoomWindow() {
    final ink = _ink;
    if (_zoomWindow case final open?) {
      open.save();
      setState(() => _zoomWindow = null);
      // The views still listen to it.
      WidgetsBinding.instance.addPostFrameCallback((_) => open.dispose());
      return;
    }
    final layout = _viewportKey.currentState?.layout;
    if (ink == null || layout == null) return;
    final view = _camera.visibleWorld;
    final at = Offset(view.center.dx, view.top + view.height * 0.3);
    final slot = layout.nearest(at, canChange: true);
    if (slot == null) return;
    _markdown?.stop();
    if (!_tools.tool.draws) _tools.select(_tools.lastPen);
    setState(() {
      _zoomWindow = ZoomWindow(
        left: Offset(_textOf(slot).left - 8, at.dy),
        layout: () => _viewportKey.currentState?.layout ?? layout,
        textOf: _textOf,
        linesAt: _linesAt,
        ink: ink,
        tools: _tools,
        vsync: this,
        onFollow: _showBox,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_zoomWindow case final window? when mounted) _showBox(window.box);
    });
  }

  /// Where the text goes on a page, in the world.
  Rect _textOf(PageSlot slot) {
    final notebook = _handle!.notebook;
    return PageGrid.of(
      notebook.pageSize(slot.pageId),
      notebook.loadedPage(slot.pageId)?.background,
      TextGrid.of(notebook.outline.settings),
      stick: notebook.stickOf(slot.pageId),
    ).text.shift(slot.rect.topLeft);
  }

  /// The pages follow what is written in the zoom window.
  void _showBox(Rect box) {
    final view = _camera.visibleWorld;
    double by(double low, double high, double from, double to) =>
        low >= from && high <= to ? 0 : (low + high - from - to) / 2;
    final away = Offset(
      by(box.left, box.right, view.left, view.right),
      by(box.top, box.bottom, view.top, view.bottom),
    );
    if (away != Offset.zero) _camera.panByScreen(-away * _camera.scale);
  }

  /// The pages once more, large, to write on: see [ZoomWindow].
  Widget _zoomPanel(
    ZoomWindow window,
    NotebookHandle handle,
    TileCache tiles,
    InkController ink,
  ) => ZoomWindowPanel(
    key: ObjectKey(window),
    window: window,
    onClose: _toggleZoomWindow,
    onLastLine: () => _showMessage('This is the end of the last page'),
    child: PinViewport(
      notebook: handle.notebook,
      camera: window.camera,
      input: window,
      sheets: _sheets,
      pen: _pen,
      onFingerTaps: (fingers, times, _) => _onFingerTaps(fingers, times, null),
      overlayBuilder: (context, camera) => CustomPaint(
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
        hidden: ink.hidden,
        assetPath: (asset) => handle.session.directory.assetFile(asset).path,
      ),
    ),
  );

  /// Whether the pages show their text margins (the Write tool is on).
  final _writingGuides = ValueNotifier(false);

  void _onToolsChanged() {
    if (_tools.tool != PinTool.eraser) _beforeEraser = null;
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
    _lifecycle = AppLifecycleListener(onPause: _leave, onHide: _leave);
    _open();
  }

  Future<void> _open() async {
    try {
      final root = Directory(
        p.join(PinLibrary.notebooksDirectory, _relative(widget.path)),
      );
      final handle = switch (widget.past) {
        final past? => await pinNotebookStore.openPast(root, past),
        _ => await pinNotebookStore.open(root),
      };
      if (!mounted) {
        await handle.close();
        return;
      }
      handle.session.busyChecks.add(_isBusy);
      if (widget.past != null) _tools.select(PinTool.hand);
      if (!widget.preview && widget.past == null && !_isOutside) {
        PinLibrary.markRecentlyOpened(widget.path);
      }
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
        ruler: _ruler,
      )..onErased = () => _leaveEraser(_beforeEraser);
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
          ..onPasteOther = _paste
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
          assetPath: (asset) => handle.session.directory.assetFile(asset).path,
          putAsset: handle.session.directory.putAsset,
          onMessage: _showMessage,
        );
        _input = PinToolInput(
          tools: _tools,
          ink: ink,
          text: selection,
          markdown: _markdown,
          onPlacePostIt: _placePostIt,
          onGuest: _onGuest,
          lasso: _lasso,
          laser: _laser,
          camera: _camera,
          ruler: _ruler,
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
          if (mounted && handle.notebook.outline.containsPage(page)) {
            _showPageOrSheet(page);
          }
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

  /// The app goes out of sight.
  void _leave() {
    _rememberPosition();
    // What other devices wrote waits for the text being written.
    _markdown?.stop();
    _handle?.flush().ignore();
  }

  /// Fingers, pens and mouse buttons on the screen now.
  final _pointers = <int>{};

  /// Whether what other devices changed must wait.
  bool _isBusy() => _pointers.isNotEmpty || (_markdown?.isActive ?? false);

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

  Size _viewSize = Size.zero;

  void _onCameraMoved() {
    // The keyboard on screen takes half of it: not where one is writing.
    final size = _camera.viewSize;
    if (size.height < _viewSize.height) _markdown?.followCaret();
    _viewSize = size;
    _updateShownVersion();
    if (_changingPages || _pickedPlace != null) return;
    _openedAt = null;
    _place.value = _placeOnScreen();
    _updateShownVersion();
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

  // ---- History ----

  /// Shows the past states of this notebook, and what was brought back.
  Future<void> _openHistory() async {
    final handle = _handle;
    if (handle == null) return;
    _leaveEditing();
    final result = await Navigator.of(context).push<HistoryResult>(
      MaterialPageRoute(
        builder: (_) => HistoryScreen(
          path: widget.path,
          root: handle.session.directory.root,
          pageId: _pageOnScreen(),
        ),
      ),
    );
    if (result != null && mounted) _showResult(result);
  }

  /// Nobody may be left editing something that is replaced.
  void _leaveEditing() {
    if (_zoomWindow != null) _toggleZoomWindow();
    _markdown?.stop();
    _selection?.clear();
    _lasso?.clear();
  }

  void _showResult(HistoryResult result) {
    _showMessage(result.message);
    if (result.pageId case final id?) _openPlace((pageId: id, y: 0));
  }

  /// Something of the past is being brought back.
  var _restoring = false;

  /// Runs [restore] on the notebook of today, then goes back to it.
  /// [restore] returns the page to show, if any.
  Future<void> _bringBack(
    String message,
    Future<String?> Function(NotebookSession present) restore,
  ) async {
    final handle = _handle;
    if (handle == null || _restoring) return;
    setState(() => _restoring = true);
    final navigator = Navigator.of(context);
    try {
      final present = await pinNotebookStore.open(
        handle.session.directory.root,
      );
      final String? pageId;
      try {
        pageId = await restore(present.session);
      } finally {
        await present.close();
      }
      if (mounted) navigator.pop((message: message, pageId: pageId));
    } on Object catch (e) {
      _showMessage('Not restored: $e');
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  void _restoreNotebook(HistoryPoint point) => unawaited(
    _bringBack(
      'Notebook of ${historyTime(point.time)} restored. Ctrl+Z goes back.',
      (present) async {
        final page = _pageOnScreen();
        await present.restoreNotebook(point);
        return page;
      },
    ),
  );

  void _restorePage(HistoryPoint point, {required bool asNew}) {
    final page = _pageOnScreen();
    if (page == null) return;
    unawaited(
      _bringBack(
        asNew
            ? 'Page of ${historyTime(point.time)} added.'
            : 'Page of ${historyTime(point.time)} restored. Ctrl+Z goes back.',
        (present) async {
          if (asNew) return present.addPageFrom(point, page);
          await present.restorePage(point, page);
          return page;
        },
      ),
    );
  }

  // ---- Pages in doubt ----

  /// The page in doubt last gone to: a page and its post-its may all be.
  String? _pickedDoubt;

  /// The page in doubt on screen: the numbered page being looked at, or what
  /// is fastened to it.
  String? _doubtOnScreen() {
    final outline = _handle?.notebook.outline;
    final place = _place.value?.pageId;
    if (outline == null || place == null) return null;
    final here = [
      for (final id in outline.withAttached([place]))
        if (outline.conflicts.containsKey(id)) id,
    ];
    return here.contains(_pickedDoubt) ? _pickedDoubt : here.firstOrNull;
  }

  void _nextDoubt() {
    final outline = _handle?.notebook.outline;
    if (outline == null) return;
    final ids = [
      for (final (:pageId, number: _) in outline.readingOrder)
        if (outline.conflicts.containsKey(pageId)) pageId,
    ];
    if (ids.isEmpty) return;
    final id = ids[(ids.indexOf(_doubtOnScreen() ?? '') + 1) % ids.length];
    setState(() => _pickedDoubt = id);
    if (outline.attachmentOf(id) == null) {
      _openPlace((pageId: id, y: 0));
    } else {
      _showPageOrSheet(id);
    }
  }

  /// The versions beside the pages; none when only looking at a past state or
  /// at a search result.
  VersionsBeside? get _versions =>
      widget.preview || widget.past != null ? null : _handle?.session.versions;

  /// Where the page in doubt is, and each of its versions.
  List<PageSlot> _slotsOfVersions(String pageId) {
    final versions = _versions, layout = _viewportKey.currentState?.layout;
    final conflict = versions?.notebook.outline.conflicts[pageId];
    if (versions == null || layout == null || conflict == null) return const [];
    final ids = [
      for (final index in conflict.versions.indexed)
        versions.idOf(pageId, index.$1)!,
    ];
    final first = layout.slotOf(ids.firstOrNull ?? '');
    if (first == null) return const [];
    return [
      // It may be on a closed sheet.
      layout.slotOf(pageId) ?? layout.slots[first.index],
      for (final id in ids) ?layout.slotOf(id),
    ];
  }

  /// The version nearest to the middle of the screen.
  final _shownVersion = ValueNotifier(ConflictBar.merged);

  void _updateShownVersion() {
    final slots = _slotsOfVersions(_doubtOnScreen() ?? '');
    final middle = _camera.visibleWorld.center.dx;
    double away(PageSlot slot) => (slot.rect.center.dx - middle).abs();
    var best = 0;
    for (var i = 1; i < slots.length; i++) {
      if (away(slots[i]) < away(slots[best])) best = i;
    }
    _shownVersion.value = best - 1;
  }

  /// Goes sideways to the same point of a version, at the same zoom.
  void _showVersion(String pageId, int index) {
    final slots = _slotsOfVersions(pageId);
    final from = _shownVersion.value + 1, to = index + 1;
    if (from >= slots.length || to >= slots.length) return;
    _viewportKey.currentState?.glide(
      slots[to].rect.topLeft - slots[from].rect.topLeft,
    );
  }

  Future<void> _useVersion(ShownVersion shown) async {
    final version = shown.conflict.versions[shown.index];
    _leaveEditing();
    try {
      await _handle?.session.useVersion(shown.pageId, version);
      _showMessage(
        'What was in doubt is as in ${versionName(version)}. Ctrl+Z goes back.',
      );
    } on Object catch (e) {
      _showMessage('Not changed: $e');
    }
  }

  Future<void> _addVersion(ShownVersion shown) async {
    if (_restoring) return;
    _restoring = true;
    final version = shown.conflict.versions[shown.index];
    _leaveEditing();
    try {
      final id = await _handle?.session.addVersion(shown.pageId, version);
      if (id == null || !mounted) return;
      _showMessage('The page of ${versionName(version)} was added.');
      _openPlace((pageId: id, y: 0));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final slot = mounted
            ? _viewportKey.currentState?.layout.slotOf(id)
            : null;
        if (slot != null) _camera.reveal(slot.rect);
      });
    } on Object catch (e) {
      _showMessage('Not added: $e');
    } finally {
      _restoring = false;
    }
  }

  void _copyVersion(ShownVersion shown) =>
      _copyTextOf(_versions?.idOf(shown.pageId, shown.index) ?? '');

  void _onGuest() => _showMessage(
    'This is a version of the page, only to read and copy. To change it, add '
    'it as a new page.',
  );

  Future<void> _keepMerged(String pageId) async {
    _leaveEditing();
    try {
      await _handle?.session.keepMerged(pageId);
      _showMessage('Nothing more in doubt here. Ctrl+Z goes back.');
    } on Object catch (e) {
      _showMessage('Not saved: $e');
    }
  }

  /// Over the pages while some are in doubt.
  Widget _conflictBar(NotebookHandle handle) => ListenableBuilder(
    listenable: Listenable.merge([handle.notebook, _place, _shownVersion]),
    builder: (context, _) {
      final conflicts = handle.notebook.outline.conflicts;
      if (conflicts.isEmpty) return const SizedBox.shrink();
      final id = _doubtOnScreen();
      return ConflictBar(
        count: conflicts.length,
        conflict: conflicts[id],
        shown: _shownVersion.value,
        onShow: (index) => _showVersion(id!, index),
        onNext: _nextDoubt,
        onDone: id == null || handle.notebook.readOnly
            ? null
            : () => unawaited(_keepMerged(id)),
      );
    },
  );

  Widget _underConflictBar(NotebookHandle? handle, Widget pages) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (handle != null && _versions != null) _conflictBar(handle),
      Expanded(child: pages),
    ],
  );

  /// Copies what is written on the page, sheet or post-it in the middle of
  /// the screen, as Markdown.
  void _copyPageText() => _copyTextOf(_writingPage() ?? '');

  void _copyTextOf(String pageId) {
    final page = _handle?.notebook.loadedPage(pageId);
    final text = [
      for (final element in page?.elements ?? const <PinElement>[])
        if (element is MarkdownElement && element.source.trim().isNotEmpty)
          element.source.trim(),
    ].join('\n\n');
    if (text.isEmpty) {
      _showMessage('There is no written text on this page.');
      return;
    }
    Clipboard.setData(ClipboardData(text: text));
    _showMessage('Text copied');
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

  // ---- Objects: lasso, hand, images ----

  /// The page in the middle of the screen, and that point on it.
  PagePoint? _middleOfView() {
    final center = _camera.visibleWorld.center;
    final layout = _viewportKey.currentState?.layout;
    final over = layout?.nearest(center);
    if (over == null) return null;
    if (!over.isVersion) {
      return (pageId: over.pageId, point: center - over.rect.topLeft);
    }
    // What is added goes on the page beside it, at the same point.
    final page = layout!.nearestPage(center)!;
    final at = center - over.rect.topLeft;
    return (
      pageId: page.pageId,
      point: Offset(
        at.dx.clamp(0, page.rect.width),
        at.dy.clamp(0, page.rect.height),
      ),
    );
  }

  /// What was just added is picked: the tool must be one that moves it.
  void _selectObjectTool() {
    if (_tools.tool != PinTool.lasso) _tools.select(PinTool.hand);
  }

  void _paste() => unawaited(_pasteAt(_middleOfView()));

  /// Pastes what was copied last: an image from another app, or objects of a
  /// notebook.
  Future<void> _pasteAt(PagePoint? at) async {
    final lasso = _lasso;
    if (lasso == null || at == null || lasso.notebook.readOnly) return;
    final image = await ImageClipboard.instance.readImage();
    if (!mounted) return;
    if (image != null) {
      await _insertImages([image], at);
    } else if (LassoController.canPaste) {
      _selectObjectTool();
      await lasso.paste(at.pageId, at.point);
    } else {
      _showMessage('Nothing to paste: copy an image or an object first.');
    }
  }

  /// Lets the user pick images and puts them [at] a point, or in the middle
  /// of the screen.
  Future<void> _pickImages(PinImageSource source, [PagePoint? at]) async {
    final List<Uint8List> files;
    try {
      files = await source.pick();
    } on Object {
      _showMessage('The images cannot be opened.');
      return;
    }
    if (!mounted || files.isEmpty) return;
    await _insertImages(files, at ?? _middleOfView());
  }

  Future<void> _insertImages(List<Uint8List> files, PagePoint? at) async {
    final handle = _handle, lasso = _lasso;
    if (handle == null || lasso == null || at == null) return;
    final notebook = handle.notebook;
    if (notebook.readOnly) return;
    try {
      await notebook.page(at.pageId);
      final size = notebook.pageSize(at.pageId);
      final elements = await imageElements(
        files,
        page: Size(size.width, size.height),
        center: at.point,
        putAsset: handle.session.directory.putAsset,
      );
      // Closed, or the page deleted, meanwhile.
      if (!mounted || notebook.loadedPage(at.pageId) == null) return;
      if (elements.isNotEmpty) {
        _selectObjectTool();
        lasso.insert(at.pageId, elements);
      }
      if (elements.length < files.length) {
        _showMessage(
          files.length == 1
              ? 'This image cannot be read.'
              : 'Some images cannot be read.',
        );
      }
    } on Object {
      _showMessage('The image was not added: it cannot be saved here.');
    }
  }

  /// The menu entries for a point of a page: what can be done with the object
  /// there (with the tools that pick objects), and what can be put there.
  List<PopupMenuEntry<VoidCallback>> _objectMenu(PagePoint at) {
    final lasso = _lasso;
    if (lasso == null) return const [];
    final picks = _tools.tool == PinTool.hand || _tools.tool == PinTool.lasso;
    if (picks) lasso.pickAt(at.pageId, at.point, _tapScale);
    PopupMenuItem<VoidCallback> item(
      String label,
      IconData icon,
      VoidCallback action,
    ) => PopupMenuItem(
      value: action,
      child: Row(
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 12),
          Flexible(child: Text(label)),
        ],
      ),
    );
    return [
      if (picks && lasso.selection != null) ...[
        item('Copy', Icons.copy, lasso.copy),
        item('Cut', Icons.cut, lasso.cut),
        item('Duplicate', Icons.control_point_duplicate, lasso.duplicate),
        item('Delete', Icons.delete_outline, lasso.delete),
        const PopupMenuDivider(),
      ],
      item('Paste', Icons.paste, () => unawaited(_pasteAt(at))),
      for (final source in PinImageSource.available)
        item(
          PinImageSource.available.length == 1
              ? 'Insert an image…'
              : 'Image from ${source.label}…',
          source.icon,
          () => unawaited(_pickImages(source, at)),
        ),
      const PopupMenuDivider(),
    ];
  }

  /// A finger is less precise: on tablets a tap reaches farther.
  double get _tapScale =>
      _camera.scale / (Platform.isIOS || Platform.isAndroid ? 2 : 1);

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

  /// The menu of a page, or of a sheet and its strip. With [point], it is
  /// asked on the page itself, there.
  Future<void> _openPageMenu(
    String pageId,
    Offset global, [
    Offset? point,
  ]) async {
    final notebook = _handle?.notebook;
    if (notebook == null || notebook.readOnly || widget.preview) return;
    if (notebook.isGuest(pageId)) {
      // The menu above what is picked has Copy.
      final picks = _tools.tool == PinTool.hand || _tools.tool == PinTool.lasso;
      if (picks && point != null) _lasso?.pickAt(pageId, point, _tapScale);
      return;
    }
    if (_markdown case final markdown?
        when markdown.isWritingAt(pageId, global)) {
      await _openTextMenu(markdown, global);
      return;
    }
    final objects = point == null
        ? const <PopupMenuEntry<VoidCallback>>[]
        : _objectMenu((pageId: pageId, point: point));
    final sheet = notebook.outline.attachmentOf(pageId)?.attachment;
    if (sheet != null && sheet.isPostIt) {
      await showPostItMenu(
        context,
        global: global,
        notebook: notebook,
        pageId: pageId,
        onDelete: () => unawaited(_deleteSheet(pageId)),
        onMessage: _showMessage,
        before: objects,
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
        ...objects,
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
    if (widget.preview || widget.past != null) return;
    if (notebook == null || layout == null) return;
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

  /// Not one of the library: saved in its file, wherever that is.
  bool get _isOutside => OutsideFiles.isOutside(widget.path);

  Future<void> _addToLibrary() async {
    if (!mounted) return;
    await PinNotebookFiles.guarded(context, () async {
      final path = await pinFiles.addToLibrary(widget.path);
      if (!mounted) return;
      _showMessage(
        'A copy is in your library: ${PinLibrary.displayName(path)}',
      );
    });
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
    _laser.dispose();
    _selection?.dispose();
    _texts?.dispose();
    _links?.dispose();
    _ink?.dispose();
    _tools.dispose();
    _tiles?.dispose();
    _rasterizer?.dispose().ignore();
    final handle = _handle;
    if (handle != null) {
      handle.session.busyChecks.remove(_isBusy);
      handle.notebook.removeListener(_onTextSizeOfNotebook);
      // Save, then refresh the preview the home screens show.
      handle
          .close()
          .then((_) {
            if (!widget.preview && widget.past == null) {
              return PinLibrary.updateThumbnail(handle.session.directory);
            }
          })
          // The copy to read on the server is written now.
          .whenComplete(pinSync.soon)
          // Ready for the search from Home.
          .then((_) => warmPdfText(handle.session.directory.root))
          .ignore();
    }
    _zoomWindow
      ?..save()
      ..dispose();
    _ruler.dispose();
    _pen.dispose();
    _camera.dispose();
    _place.dispose();
    _shownVersion.dispose();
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
    if (picked == null ||
        notebook == null ||
        !notebook.canChange(picked.slot.pageId)) {
      return;
    }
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
      if (!notebook.canChange(text.slot.pageId)) return;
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
    if (!notebook.canChange(picked.slot.pageId)) return;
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
    if (picked == null ||
        notebook == null ||
        !notebook.canChange(picked.slot.pageId)) {
      return;
    }
    notebook.removeElements(picked.slot.pageId, {picked.mark.id});
    controller!.clear();
  }

  /// A tap with a finger (or with the hand tool) follows a PDF link.
  Future<void> _onTap(PageHit hit, Offset global) async {
    final notebook = _handle?.notebook, links = _links;
    if (notebook == null || links == null) return;
    if (notebook.isGuest(hit.slot.pageId)) {
      if (_markdown?.tryCopy(hit.slot.pageId, global) ?? false) return;
      if (_tools.tool == PinTool.lasso || _tools.tool == PinTool.hand) {
        _lasso?.tap(hit.slot.pageId, hit.point, _tapScale);
      } else if (_tools.tool == PinTool.write ||
          _tools.tool == PinTool.postIt) {
        _onGuest();
      }
      return;
    }
    // A finger scrolls, but its tap uses the tool.
    if (_tools.tool == PinTool.postIt && !widget.preview) {
      _placePostIt(hit);
      return;
    }
    // With the pens a tap of a finger says where to write.
    if (_zoomWindow case final window?
        when _tools.tool.draws || _tools.tool == PinTool.eraser) {
      window.focusOn(hit.slot.rect.topLeft + hit.point);
      return;
    }
    // A code block's copy button works with every tool.
    if (_markdown?.tryCopy(hit.slot.pageId, global) ?? false) {
      return;
    }
    if (_tools.tool == PinTool.write && !widget.preview && !notebook.readOnly) {
      _markdown?.tap(hit, global);
      return;
    }
    final lasso = _lasso;
    if (lasso != null &&
        !widget.preview &&
        (!notebook.readOnly || widget.past != null)) {
      if (_tools.tool == PinTool.lasso || _tools.tool == PinTool.hand) {
        lasso.tap(hit.slot.pageId, hit.point, _tapScale);
      }
      if (_tools.tool == PinTool.lasso || lasso.selection != null) return;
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

  /// Two taps of a finger with the Write tool do what a double click does.
  bool _onDoubleTap(PageHit hit, Offset global) {
    if (_tools.tool != PinTool.write || widget.preview) return false;
    if (!(_handle?.notebook.canChange(hit.slot.pageId) ?? false)) return false;
    _markdown?.tap(hit, global, twice: true);
    return true;
  }

  /// Does what the settings say.
  void _onFingerTaps(int fingers, int times, Offset? at) {
    final action = switch ((fingers, times)) {
      (1, 2) => stows.pinDoubleTap.value,
      (2, 2) => stows.pinTwoFingerDoubleTap.value,
      (2, 3) => stows.pinTwoFingerTripleTap.value,
      _ => TapAction.nothing,
    };
    final history = _handle?.notebook.history;
    switch (action) {
      case TapAction.nothing:
        break;
      case TapAction.undo:
        if (!(history?.canUndo ?? false)) return;
        _undo();
        _showGesture(action);
      case TapAction.redo:
        if (!(history?.canRedo ?? false)) return;
        _redo();
        _showGesture(action);
      case TapAction.fitWidth:
        _camera.fitWidth(focal: at);
      case TapAction.eraser:
        _tools.select(
          _tools.tool == PinTool.eraser ? _tools.lastPen : PinTool.eraser,
        );
      case TapAction.eraserOnce:
        if (_tools.tool == PinTool.eraser) {
          _leaveEraser(_beforeEraser ?? _tools.lastPen);
        } else {
          final before = _tools.tool;
          _tools.select(PinTool.eraser);
          _beforeEraser = before;
        }
    }
  }

  /// The tool to go back to once something is erased.
  PinTool? _beforeEraser;

  void _leaveEraser(PinTool? tool) {
    _beforeEraser = null;
    if (tool != null) _tools.select(tool);
  }

  /// So that nothing changes without being noticed.
  void _showGesture(TapAction action) => ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        width: 140,
        duration: const Duration(milliseconds: 900),
        content: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              action.icon,
              size: 18,
              color: ColorScheme.of(context).onInverseSurface,
            ),
            const SizedBox(width: 8),
            Text(action.label),
          ],
        ),
      ),
    );

  /// Types the angle of the ruler or the radius of the protractor; [box] is
  /// where it is written, on the pages.
  Future<void> _typeMeasure(Rect box) async {
    final pages = _viewportKey.currentContext!.findRenderObject()! as RenderBox;
    final isRuler = _ruler.shown == RulerKind.ruler;
    final value = await showNumberPanel(
      context,
      anchor: MatrixUtils.transformRect(pages.getTransformTo(null), box),
      label: isRuler ? 'Angle' : 'Radius',
      value: _ruler.measure,
      unit: isRuler ? '°' : 'cm',
      usual: isRuler
          ? const [0, 30, 45, 60, 90, 120, 135, 150]
          : const [1, 2, 3, 4, 5, 6, 8, 10],
      other: switch (_ruler.squareCentimetres) {
        final square? when !isRuler => (
          unit: 's',
          size: square,
          usual: const [1, 2, 3, 4, 5, 6, 8, 10],
        ),
        _ => null,
      },
      startsWithOther: _ruler.snaps,
    );
    if (value != null && mounted) _ruler.setMeasure(value);
  }

  MouseCursor _cursorAt(PageHit hit) {
    final selection = _selection;
    final tool = _tools.tool;
    if (_ruler.measureAt(_camera.toScreen(hit.slot.rect.topLeft + hit.point))) {
      return SystemMouseCursors.click;
    }
    if (_ruler.grabsAt(
      hit.slot.rect.topLeft + hit.point,
      drawing: tool.draws,
    )) {
      return SystemMouseCursors.grab;
    }
    if (tool == PinTool.write) return SystemMouseCursors.text;
    if (tool == PinTool.postIt) return SystemMouseCursors.copy;
    if (tool == PinTool.lasso || tool == PinTool.hand) {
      final over = _lasso?.at(hit.slot.rect.topLeft + hit.point, _camera.scale);
      if (over?.corner case final corner?) {
        return corner.x == corner.y
            ? SystemMouseCursors.resizeUpLeftDownRight
            : SystemMouseCursors.resizeUpRightDownLeft;
      }
      if (over?.inside ?? false) return SystemMouseCursors.move;
      if (tool == PinTool.lasso) return SystemMouseCursors.precise;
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
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) => _pointers.add(event.pointer),
        onPointerUp: (event) => _pointers.remove(event.pointer),
        onPointerCancel: (event) => _pointers.remove(event.pointer),
        child: _scaffold(context, handle, tiles, ink),
      ),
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
              child: Text(switch (widget.past) {
                final past? => 'As it was: ${historyTime(past.time)}',
                _ =>
                  handle?.notebook.outline.title ??
                      p.basenameWithoutExtension(widget.path),
              }, overflow: TextOverflow.ellipsis),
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
          if (!widget.preview && widget.past == null) ...[
            if (_isOutside)
              IconButton(
                tooltip:
                    'Add to the library (this file is '
                    '${pinFiles.outsideFileOf(widget.path)?.path})',
                icon: const Icon(Icons.library_add_outlined),
                onPressed: handle == null
                    ? null
                    : () => unawaited(_addToLibrary()),
              )
            else if (handle != null)
              SyncBadge(notebook: handle.notebook, path: widget.path),
            Builder(
              builder: (context) => IconButton(
                tooltip: 'Share',
                icon: const Icon(Icons.share),
                onPressed: handle == null
                    ? null
                    : () => unawaited(
                        ShareNotebook.share(context, [widget.path]),
                      ),
              ),
            ),
            IconButton(
              tooltip: 'History',
              icon: const Icon(Icons.history),
              onPressed: handle == null
                  ? null
                  : () => unawaited(_openHistory()),
            ),
          ],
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
        _underConflictBar(
          handle,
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
                (final NotebookHandle handle, final TileCache tiles, _) =>
                  Stack(
                    children: [
                      Positioned.fill(
                        child: RulerGestures(
                          ruler: _ruler,
                          takes: (event) => _input?.movesRuler(event) ?? false,
                          onMeasureTap: (box) => unawaited(_typeMeasure(box)),
                          child: PinViewport(
                            onWheel: (event) => _ruler.wheel(
                              event.localPosition,
                              event.scrollDelta.dy,
                              time: event.timeStamp,
                            ),
                            key: _viewportKey,
                            notebook: handle.notebook,
                            camera: _camera,
                            input: widget.preview ? null : _input,
                            sheets: _sheets,
                            versions: _versions,
                            onMenu: (hit, global) => unawaited(
                              _openPageMenu(hit.slot.pageId, global, hit.point),
                            ),
                            // Not with the pens: there it may be the palm.
                            menuOnLongPress: () =>
                                !_tools.tool.draws &&
                                _tools.tool != PinTool.eraser &&
                                _tools.tool != PinTool.laser,
                            buildStrip: (context, strip, scale) =>
                                SheetStripView(
                                  notebook: handle.notebook,
                                  strip: strip,
                                  scale: scale,
                                  onTap: () => _toggleSheet(strip.pageId),
                                  onMenu: (global) => unawaited(
                                    _openPageMenu(strip.pageId, global),
                                  ),
                                ),
                            buildNoteStrip: (context, strip, scale) =>
                                PostItStripView(
                                  notebook: handle.notebook,
                                  sheets: _sheets,
                                  strip: strip,
                                  worldAt: (global) => _viewportKey
                                      .currentState!
                                      .worldAt(global),
                                  targetAt: (world) => _viewportKey
                                      .currentState!
                                      .layout
                                      .dropTarget(world),
                                  canMove:
                                      !widget.preview &&
                                      !handle.notebook.readOnly,
                                  onTap: () => _toggleNote(strip.pageId),
                                  onMenu: (global) => unawaited(
                                    _openPageMenu(strip.pageId, global),
                                  ),
                                ),
                            onTap: (hit, global) =>
                                unawaited(_onTap(hit, global)),
                            onDoubleTap: _onDoubleTap,
                            onFingerTaps: widget.preview ? null : _onFingerTaps,
                            pen: _pen,
                            takesTouch: (event) =>
                                _input?.movesRuler(event) ?? false,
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
                                          _viewportKey.currentState?.layout
                                              .visible(world) ??
                                          const [],
                                    ),
                                  ),
                                if (_selection case final selection?)
                                  CustomPaint(
                                    painter: TextSelectionPainter(
                                      selection: selection.selection,
                                      selectedMark: selection.selectedMark,
                                      camera: camera,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary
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
                                      assetPath: (asset) => handle
                                          .session
                                          .directory
                                          .assetFile(asset)
                                          .path,
                                    ),
                                  ),
                                CustomPaint(
                                  painter: RulerPainter(
                                    ruler: _ruler,
                                    camera: camera,
                                    colors: Theme.of(context).colorScheme,
                                    font: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.fontFamily,
                                  ),
                                ),
                                CustomPaint(
                                  painter: LaserPainter(
                                    laser: _laser,
                                    origin: camera.origin,
                                    scale: camera.scale,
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
                              marks: _versions,
                              writingGuides: info.slot.isVersion
                                  ? null
                                  : _writingGuides,
                              assetPath: (asset) => handle.session.directory
                                  .assetFile(asset)
                                  .path,
                            ),
                          ),
                        ),
                      ),
                      if (_zoomWindow case final window?)
                        Positioned.fill(
                          child: ZoomWindowBox(
                            window: window,
                            camera: _camera,
                            pen: _pen,
                          ),
                        ),
                      if (_versions case final versions?)
                        VersionLabels(
                          camera: _camera,
                          versions: versions,
                          layout: () => _viewportKey.currentState?.layout,
                          actions: [
                            (
                              'Use this version',
                              Icons.check,
                              (shown) => unawaited(_useVersion(shown)),
                            ),
                            (
                              'Add as a new page',
                              Icons.note_add_outlined,
                              (shown) => unawaited(_addVersion(shown)),
                            ),
                            ('Copy the text', Icons.copy, _copyVersion),
                          ],
                        ),
                      if (_lasso case final lasso?)
                        LassoMenu(lasso: lasso, camera: _camera),
                      if (_selection case final selection?)
                        TextSelectionMenu(
                          selection: selection.selection,
                          selectedMark: selection.selectedMark,
                          camera: _camera,
                          onCopy: _copySelection,
                          canEdit: handle.notebook.canChange,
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
      ),
      bottomNavigationBar: widget.past != null && handle != null
          ? PastBar(
              tools: _tools,
              onCopyText: _copyPageText,
              actions: [
                for (final (label, action) in [
                  if (widget.past case final past?) ...[
                    (
                      'Add as a new page',
                      () => _restorePage(past, asNew: true),
                    ),
                    (
                      'Restore this page',
                      () => _restorePage(past, asNew: false),
                    ),
                    ('Restore notebook', () => _restoreNotebook(past)),
                  ],
                ])
                  OutlinedButton(
                    onPressed: _restoring ? null : action,
                    child: Text(label),
                  ),
              ],
            )
          : widget.preview || handle == null || handle.notebook.readOnly
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                MediaQuery.removePadding(
                  context: context,
                  removeBottom: _zoomWindow != null,
                  child: PinToolbar(
                    tools: _tools,
                    history: handle.notebook.history,
                    historyChanges: handle.notebook,
                    onUndo: _undo,
                    onRedo: _redo,
                    onColorPicked: _onColorPicked,
                    onPaste: _paste,
                    ruler: _ruler,
                    isZoomWindowOpen: _zoomWindow != null,
                    onZoomWindow: _toggleZoomWindow,
                    onInsertImage: (source) => unawaited(_pickImages(source)),
                    onFontSizePicked: _onFontSizePicked,
                    onInsert: (snippet) => _markdown?.insertSnippet(
                      snippet,
                      pageId: _writingPage(),
                    ),
                  ),
                ),
                // Under the tools: there the hand rests on nothing else.
                if (_zoomWindow case final window?
                    when tiles != null && ink != null)
                  _zoomPanel(window, handle, tiles, ink),
              ],
            ),
    );
  }
}
