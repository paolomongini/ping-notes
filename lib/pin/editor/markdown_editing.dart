import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/markdown/md_parser.dart';
import 'package:saber/pin/elements/markdown/md_source_style.dart';
import 'package:saber/pin/elements/markdown/md_view.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/outline.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

/// Writing Markdown on the pages with the Write tool (docs/pin/markdown.md
/// §3–4): a click writes the page's text inside the margins, a double click
/// adds a free block there. One element at
/// a time, one block of it "active" (shown as colored source in an editor),
/// the rest formatted.
///
/// Every change is written to the notebook at once, as one undo step per
/// run of typing (closed by a pause, leaving the block, or a formatting
/// shortcut). An element left empty is removed when writing ends.
class MarkdownEditing extends ChangeNotifier {
  new({required this.notebook});

  final OpenNotebook notebook;

  /// Brings a page into view (the caret moved onto a new page).
  void Function(String pageId)? onFollowPage;

  /// Tells the user something (e.g. "code copied").
  void Function(String message)? onMessage;

  /// Body size, in points, of the texts created from now on.
  double newFontSize = MarkdownElement.defaultFontSize;

  /// The body size of the text being written (null when not writing).
  double? get fontSize => _element?.effectiveFontSize;

  /// Changes the body size of the text being written (one undo step).
  void setFontSize(double size) {
    final element = _element;
    final target = _target;
    if (element == null || target == null || notebook.readOnly) return;
    if (element.effectiveFontSize == size) return;
    _seal();
    notebook.updateElements(target.pageId, [element.copyWith(fontSize: size)]);
    notebook.history.seal();
    notifyListeners();
    _scheduleOverflowCheck();
  }

  final controller = MarkdownSourceController();
  final focusNode = FocusNode(debugLabel: 'markdown editor');
  final editorKey = GlobalKey<EditableTextState>(debugLabel: 'md editor');

  ({String pageId, String elementId})? _target;
  var _source = '';
  MdRange _active = (start: 0, end: 0);
  var _mergeKey = Object();
  Timer? _sealTimer;
  var _syncing = false;
  var _disposed = false;

  /// After this pause, typing again is a new undo step.
  static const sealAfter = Duration(seconds: 1);

  final _hitMaps = <String, MdHitMap>{};

  /// Forgets where texts are on screen (their page left the view).
  void forgetHitMaps(Iterable<String> elementIds) {
    for (final id in elementIds) {
      if (_target?.elementId != id) _hitMaps.remove(id);
    }
  }

  /// Where the formatted text of [elementId] is on screen.
  MdHitMap hitMapFor(String elementId) =>
      _hitMaps.putIfAbsent(elementId, MdHitMap.new);

  bool get isActive => _target != null;
  bool isEditing(String pageId, String elementId) =>
      _target?.pageId == pageId && _target?.elementId == elementId;

  /// The source range of the block being written.
  MdRange get activeRange => _active;

  MarkdownElement? get _element {
    final target = _target;
    if (target == null) return null;
    for (final e in notebook.loadedPage(target.pageId)?.elements ?? const []) {
      if (e.id == target.elementId && e is MarkdownElement) return e;
    }
    return null;
  }

  // ---- Start and stop ----

  /// Starts (or moves) writing in [elementId] with the caret at [caret].
  void start(String pageId, String elementId, int caret, {int? extent}) {
    if (!isEditing(pageId, elementId)) {
      stop();
      _target = (pageId: pageId, elementId: elementId);
      _mergeKey = Object();
      _lastFit = null;
      notebook.addListener(_onNotebookChanged);
      controller.addListener(_onTextChanged);
    }
    _source = _element?.source ?? '';
    _activate(caret, extent ?? caret);
    focusNode.requestFocus();
    notifyListeners();
    // E.g. a page made from lines that did not fit may not fit either.
    _scheduleOverflowCheck();
  }

  /// Ends writing. An element left empty is removed (in the same undo step
  /// as its creation and typing).
  void stop({bool keepPendingClick = false}) {
    // A click waiting to act (single vs double) is cancelled when writing is
    // ended from outside (tool change, eraser).
    if (!keepPendingClick) {
      _pendingClick?.cancel();
      _pendingClick = null;
    }
    final target = _target;
    if (target == null) return;
    _sealTimer?.cancel();
    var element = _element;
    // Empty lines added to write lower down, and nothing written there.
    final padFrom = _padFrom;
    _padFrom = null;
    if (element != null &&
        padFrom != null &&
        padFrom < element.source.length &&
        element.source.substring(padFrom).trim().isEmpty &&
        !notebook.readOnly) {
      element = element.copyWith(source: element.source.substring(0, padFrom));
      notebook.updateElements(target.pageId, [element], mergeKey: _mergeKey);
      _source = element.source;
    }
    if (element != null &&
        element.source.trim().isEmpty &&
        !notebook.readOnly) {
      notebook.removeElements(target.pageId, {element.id}, mergeKey: _mergeKey);
    }
    // Following the text onto a new page continues the same undo step.
    if (!_following) notebook.history.seal();
    notebook.removeListener(_onNotebookChanged);
    controller.removeListener(_onTextChanged);
    _target = null;
    if (focusNode.hasFocus) focusNode.unfocus();
    if (!_disposed) {
      notifyListeners();
      onStopped?.call();
    }
  }

  /// Writing ended: e.g. the pages take the keyboard back.
  void Function()? onStopped;

  /// Starts writing a new text on [pageId]: the page's `flow` text, or a
  /// `free` block at [at] (page points). With [mergeKey] it is one undo step
  /// with the edit that had the same key.
  void create(
    String pageId, {
    Offset? at,
    String source = '',
    Object? mergeKey,
  }) {
    final page = notebook.loadedPage(pageId);
    if (page == null || notebook.readOnly) return;
    stop();
    final element = MarkdownElement(
      id: PinId.element(),
      layout: at == null ? MarkdownLayout.flow : MarkdownLayout.free,
      source: source,
      fontSize: newFontSize == MarkdownElement.defaultFontSize
          ? null
          : newFontSize,
      rect: at == null
          ? null
          : PinRect(
              at.dx.clamp(0, max(0, page.size.width - MdTypography.freeWidth)),
              // Its move bar sits above it: keep that on the page.
              at.dy.clamp(frameBar, max(frameBar, page.size.height - 20)),
              min(MdTypography.freeWidth, page.size.width),
            ),
    );
    final key = mergeKey ?? Object();
    notebook.addElements(pageId, [element], mergeKey: key);
    start(pageId, element.id, source.length);
    _mergeKey = key; // creating and typing: one undo step
  }

  // ---- Active block ----

  /// The block holding [caret] (its end included), or the line it is on.
  static MdRange activeRangeFor(MdDocument document, int caret) {
    for (final block in document.blocks) {
      if (caret >= block.range.start && caret <= block.range.end) {
        return block.range;
      }
    }
    final source = document.source;
    final start = caret == 0 ? 0 : source.lastIndexOf('\n', caret - 1) + 1;
    var end = source.indexOf('\n', caret);
    if (end == -1) end = source.length;
    return (start: start, end: end);
  }

  /// Puts the selection at source positions [base]–[extent] and makes the
  /// block holding [extent] active (the selection stays in that block).
  void _activate(int base, int extent) {
    final length = _source.length;
    extent = extent.clamp(0, length);
    base = base.clamp(0, length);
    _active = activeRangeFor(MdDocument.parse(_source), extent);
    base = base.clamp(_active.start, _active.end);
    _syncing = true;
    controller.value = TextEditingValue(
      text: _source.substring(_active.start, _active.end),
      selection: TextSelection(
        baseOffset: base - _active.start,
        extentOffset: extent - _active.start,
      ),
    );
    _syncing = false;
  }

  /// The caret in source positions.
  int get _caret => _active.start + controller.selection.extentOffset;
  int get _anchor => _active.start + controller.selection.baseOffset;

  void _onTextChanged() {
    if (_syncing || _target == null) return;
    final edited = controller.text;
    if (edited == _source.substring(_active.start, _active.end)) return;
    final selection = controller.selection;
    final next =
        _source.substring(0, _active.start) +
        edited +
        _source.substring(_active.end);
    final base = _active.start + (selection.isValid ? selection.baseOffset : 0);
    final extent =
        _active.start + (selection.isValid ? selection.extentOffset : 0);
    _write(next);
    final oldRange = _active;
    final range = activeRangeFor(MdDocument.parse(_source), extent);
    if (range.start != oldRange.start ||
        range.end != oldRange.start + edited.length) {
      // The block split, merged or changed kind: follow the caret.
      _activate(base, extent);
    } else {
      _active = range;
    }
    notifyListeners();
    _scheduleOverflowCheck();
  }

  void _write(String source) {
    final element = _element;
    final target = _target;
    if (element == null || target == null || notebook.readOnly) return;
    _source = source;
    notebook.updateElements(target.pageId, [
      element.copyWith(source: source),
    ], mergeKey: _mergeKey);
    _sealTimer?.cancel();
    _sealTimer = Timer(sealAfter, _seal);
  }

  void _seal() {
    notebook.history.seal();
    _mergeKey = Object();
  }

  /// Undo, redo or another view changed the text: follow it.
  void _onNotebookChanged() {
    final element = _element;
    if (element == null) {
      // Removed (e.g. its creation undone): nothing to write in anymore.
      notebook.removeListener(_onNotebookChanged);
      controller.removeListener(_onTextChanged);
      _target = null;
      if (focusNode.hasFocus) focusNode.unfocus();
      notifyListeners();
      return;
    }
    if (element.source == _source) return;
    // Undo, redo or another view: what fitted before no longer applies.
    _lastFit = null;
    final caret = _caret;
    _source = element.source;
    _activate(caret, caret);
    notifyListeners();
  }

  /// Moves the caret to source position [offset] (keeping the anchor when
  /// [extend]).
  void moveTo(int offset, {bool extend = false}) {
    if (_target == null) return;
    _seal();
    _activate(extend ? _anchor : offset, offset);
    notifyListeners();
  }

  // ---- Past the bottom of the page ----

  var _overflowCheckPending = false;
  var _following = false;

  /// After the next frame (when the text is laid out), moves the lines past
  /// the bottom margin to a new page (docs/pin/markdown.md §5).
  void _scheduleOverflowCheck() {
    if (_overflowCheckPending) return;
    _overflowCheckPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _overflowCheckPending = false;
      if (!_disposed) unawaited(_checkOverflow());
    });
  }

  /// Blocks moved whole, never split between pages.
  static const _keepTogether = {
    MdBlockKind.code,
    MdBlockKind.math,
    MdBlockKind.table,
    MdBlockKind.callout,
  };

  /// The page's text as it was when it last fitted (to refuse a change that
  /// cannot go anywhere).
  String? _lastFit;

  /// The page size [_lastFit] was accepted at: a sheet may be resized while
  /// it is being written.
  PageSize? _lastFitSize;

  /// The text of a sheet is past its bottom, and there is no page after it:
  /// more text is refused. Less is always taken, even if it is still too
  /// long (the sheet was made smaller).
  void _keepOnSheet(PageData page, MarkdownElement element) {
    final accepted = _lastFitSize == page.size ? _lastFit : null;
    if (accepted == null || element.source.length <= accepted.length) {
      _lastFit = element.source;
      _lastFitSize = page.size;
      return;
    }
    final caret = _caret.clamp(0, accepted.length);
    _source = accepted;
    notebook.updateElements(page.id, [
      element.copyWith(source: accepted),
    ], mergeKey: _mergeKey);
    _activate(caret, caret);
    notifyListeners();
    onMessage?.call(
      'Il foglietto è pieno: per continuare ingrandiscilo dall\'angolo.',
    );
  }

  /// When the text passes the bottom margin, what is past it (an Enter on
  /// the last line, the word that does not fit) goes to the first line of
  /// the next page, if that page is blank (or created, at the end of the
  /// notebook). If the next page is taken, the change is refused.
  Future<void> _checkOverflow() async {
    final element = _element;
    final target = _target;
    if (element == null ||
        target == null ||
        notebook.readOnly ||
        element.layout != MarkdownLayout.flow) {
      return;
    }
    final page = notebook.loadedPage(target.pageId);
    final map = _hitMaps[element.id];
    final height = map?.height;
    final root = map?.rootKey.currentContext?.findRenderObject() as RenderBox?;
    if (page == null || map == null || height == null || root == null) return;
    final scale = element.effectiveFontSize / MarkdownElement.defaultFontSize;
    final margin = MdTypography.topMarginOf(page.size);
    final limit = (page.size.height - 2 * margin) / scale;
    final source = element.source;
    if (height <= limit + 0.5) {
      _lastFit = source;
      _lastFitSize = page.size;
      return;
    }
    if (notebook.outline.attachmentOf(page.id) != null) {
      _keepOnSheet(page, element);
      return;
    }

    // Where the text crosses the bottom: the source position at the start
    // of the first line drawn past the limit.
    // A little inside the left edge: exactly on it, rounding can fall
    // outside the editor.
    final position = hitAt(page, root.localToGlobal(Offset(4, limit + 1)));
    var split = position == null || position.elementId != element.id
        ? source.length
        : position.offset;
    // A word that does not fit goes whole; a line break stays behind.
    final lineStart = split == 0 ? 0 : source.lastIndexOf('\n', split - 1) + 1;
    if (split > lineStart) {
      final space = source.lastIndexOf(' ', split - 1);
      if (space >= lineStart) split = space + 1;
    }
    for (final block in MdDocument.parse(source).blocks) {
      if (_keepTogether.contains(block.kind) &&
          split > block.range.start &&
          split <= block.range.end) {
        split = block.range.start;
      }
    }
    if (split <= 0) return; // a single line or block taller than a page

    var kept = source.substring(0, split);
    if (kept.endsWith('\n')) kept = kept.substring(0, kept.length - 1);
    var moved = source.substring(split);
    var dropped = 0;
    while (moved.startsWith(' ')) {
      moved = moved.substring(1);
      dropped++;
    }

    // The next page: blank (or missing) takes the rest; taken refuses it.
    final ids = notebook.outline.pageIds.toList();
    final index = ids.indexOf(page.id);
    final nextId = index + 1 < ids.length ? ids[index + 1] : null;
    PageData? next;
    if (nextId != null) {
      next = notebook.loadedPage(nextId);
      if (next == null) {
        try {
          next = await notebook.page(nextId);
        } on Object {
          next = null;
        }
        if (_disposed || !isEditing(page.id, element.id)) return;
        // Typed while the next page loaded: start over with the new text.
        if (_element?.source != source) {
          _scheduleOverflowCheck();
          return;
        }
      }
    }
    // Where a new page would go, known before anything is changed.
    final at = notebook.outline.positionOfPage(page.id);
    if (next == null && at == null) return;
    final caret = _caret;
    if (next != null && !_isBlank(next)) {
      final fit = _lastFit;
      if (fit != null && fit != source && _element?.source == source) {
        _source = fit;
        notebook.updateElements(page.id, [
          element.copyWith(source: fit),
        ], mergeKey: _mergeKey);
        _activate(caret.clamp(0, fit.length), caret.clamp(0, fit.length));
        notifyListeners();
      }
      onMessage?.call(
        'La pagina dopo è occupata: per continuare aggiungi una pagina.',
      );
      return;
    }

    _source = kept;
    notebook.updateElements(page.id, [
      element.copyWith(source: kept),
    ], mergeKey: _mergeKey);
    _lastFit = kept;

    // One undo step with the typing that caused it.
    late final String nextPageId;
    late final String nextElementId;
    if (next == null) {
      final created = PageData(
        id: PinId.generate('pg'),
        size: page.size,
        elements: [
          MarkdownElement(
            id: PinId.element(),
            layout: MarkdownLayout.flow,
            source: moved,
            fontSize: element.fontSize,
          ),
        ],
      );
      notebook.insertPages(
        [created],
        Position(at!.chapterId, (at.index ?? 0) + 1),
        mergeKey: _mergeKey,
      );
      nextPageId = created.id;
      nextElementId = created.elements.single.id;
    } else {
      nextPageId = next.id;
      final existing = next.elements.whereType<MarkdownElement>().where(
        (e) => e.layout == MarkdownLayout.flow,
      );
      if (existing.isEmpty) {
        final text = MarkdownElement(
          id: PinId.element(),
          layout: MarkdownLayout.flow,
          source: moved,
          fontSize: element.fontSize,
        );
        notebook.addElements(next.id, [text], mergeKey: _mergeKey);
        nextElementId = text.id;
      } else {
        final text = existing.first;
        notebook.updateElements(next.id, [
          text.copyWith(source: moved + text.source),
        ], mergeKey: _mergeKey);
        nextElementId = text.id;
      }
    }

    if (caret >= split) {
      final onNext = (caret - split - dropped).clamp(0, moved.length);
      final key = _mergeKey;
      _following = true;
      try {
        start(nextPageId, nextElementId, onNext);
      } finally {
        _following = false;
      }
      _mergeKey = key;
      onFollowPage?.call(nextPageId);
    } else {
      _activate(caret.clamp(0, kept.length), caret.clamp(0, kept.length));
      notifyListeners();
    }
  }

  /// A page the text can continue on: no PDF, nothing on it but empty text.
  static bool _isBlank(PageData page) =>
      page.background is! PdfBackground &&
      page.elements.every(
        (e) =>
            e is MarkdownElement &&
            e.layout == MarkdownLayout.flow &&
            e.source.trim().isEmpty,
      );

  // ---- Pointer (Text tool) ----

  var _dragging = false;
  Duration? _lastDown;
  Offset? _lastDownPosition;

  /// The Markdown text under [global] on [page]: element and source offset.
  ({String elementId, int offset})? hitAt(PageData page, Offset global) {
    for (final element in page.elements.reversed) {
      if (element is! MarkdownElement) continue;
      if (isEditing(page.id, element.id)) {
        final editor = editorKey.currentState?.renderEditable;
        if (editor != null && editor.attached && _contains(editor, global)) {
          return (
            elementId: element.id,
            offset: _active.start + editor.getPositionForPoint(global).offset,
          );
        }
      }
      final map = _hitMaps[element.id];
      if (map != null && map.contains(global, slack: 6)) {
        final offset = map.sourceOffsetAt(global);
        if (offset != null) return (elementId: element.id, offset: offset);
      }
    }
    return null;
  }

  static bool _contains(RenderBox box, Offset global) {
    if (!box.hasSize) return false;
    return (Offset.zero & box.size).contains(box.globalToLocal(global));
  }

  /// A press of the Write tool: on text it places the caret (a double
  /// click selects the word); elsewhere a click writes the page's text and a
  /// double click adds a free block. Then [pointerMove] and [pointerUp]
  /// follow.
  void pointerDown(PointerDownEvent event, PageHit hit) {
    final page = notebook.loadedPage(hit.slot.pageId);
    final last = _lastDown, lastPosition = _lastDownPosition;
    final doubleClick =
        last != null &&
        lastPosition != null &&
        event.timeStamp - last < const Duration(milliseconds: 500) &&
        (event.position - lastPosition).distance < 8;
    _lastDown = event.timeStamp;
    _lastDownPosition = event.position;
    if (notebook.readOnly) return;
    if (page == null) {
      // Still loading: write its text once it is there.
      final down = event.timeStamp;
      notebook.page(hit.slot.pageId).then((page) {
        if (_lastDown == down && !isActive) _writePage(page);
      }).ignore();
      return;
    }

    // The frame of a free block being written: move or widen it.
    final frame = _frameAt(page, hit.point);
    if (frame != null) {
      _frameDrag = frame;
      return;
    }

    final onText = hitAt(page, event.position);
    if (onText != null) {
      final editingIt = isEditing(page.id, onText.elementId);
      if (HardwareKeyboard.instance.isShiftPressed && editingIt) {
        moveTo(onText.offset, extend: true);
      } else if (doubleClick && editingIt) {
        final (start, end) = _wordAt(onText.offset);
        moveTo(start);
        moveTo(end, extend: true);
      } else {
        start(page.id, onText.elementId, onText.offset);
      }
      _dragging = true;
      return;
    }

    stop(keepPendingClick: true);
    // A double click always adds a free block; a single click writes the
    // page's text at that height, but only once it is clear that no second
    // click follows, so the two never mix.
    if (doubleClick && _pendingClick != null) {
      _pendingClick!.cancel();
      _pendingClick = null;
      create(page.id, at: hit.point);
      return;
    }
    _pendingClick?.cancel();
    final pageId = page.id, point = hit.point;
    _pendingClick = Timer(doubleClickWait, () {
      _pendingClick = null;
      final page = notebook.loadedPage(pageId);
      if (page != null && !isActive) _writePageAt(page, point);
    });
  }

  /// How long a click waits for a second one before it acts.
  static const doubleClickWait = Duration(milliseconds: 300);
  Timer? _pendingClick;

  /// Where the empty lines added by a click start (removed if nothing is
  /// written after them).
  int? _padFrom;

  /// Writes the page's text at [point]'s height: empty lines are added
  /// down to there.
  void _writePageAt(PageData page, Offset point) {
    final margin = MdTypography.topMarginOf(page.size);
    MarkdownElement? flow;
    for (final element in page.elements) {
      if (element is MarkdownElement && element.layout == MarkdownLayout.flow) {
        flow = element;
        break;
      }
    }
    final scale =
        (flow?.effectiveFontSize ?? newFontSize) /
        MarkdownElement.defaultFontSize;
    final line = MarkdownView.lineHeight * scale;
    final room = page.size.height - 2 * margin;
    // N line breaks make N + 1 lines: stay inside the page.
    final maxBreaks = max(0, (room / line).floor() - 1);
    if (flow == null) {
      final lines = ((point.dy - margin) / line).floor().clamp(0, maxBreaks);
      create(page.id, source: '\n' * lines);
      _padFrom = 0;
      return;
    }
    final height = _hitMaps[flow.id]?.height;
    final source = flow.source;
    if (height == null || point.dy <= margin + height * scale) {
      start(page.id, flow.id, source.length);
      return;
    }
    // One line per Enter: down to the line that was clicked.
    // One line per Enter, down to the clicked line, never past the bottom.
    final roomLeft = ((room - height * scale) / line).floor();
    final add = min(
      ((point.dy - margin - height * scale) / line).floor() + 1,
      roomLeft,
    );
    if (add < 1) {
      start(page.id, flow.id, source.length);
      return;
    }
    start(page.id, flow.id, source.length);
    _padFrom = source.length;
    _write(source + '\n' * add);
    _activate(_source.length, _source.length);
    notifyListeners();
  }

  /// A press on a code block's copy button (with any tool): copies the code.
  bool tryCopy(String pageId, Offset global) {
    final page = notebook.loadedPage(pageId);
    if (page == null) return false;
    for (final element in page.elements) {
      if (element is! MarkdownElement) continue;
      final text = _hitMaps[element.id]?.copyTextAt(global);
      if (text != null) {
        Clipboard.setData(ClipboardData(text: text));
        onMessage?.call('Codice copiato');
        return true;
      }
    }
    return false;
  }

  /// Inserts [snippet] (with `‸` where the caret goes) as its own block at
  /// the caret; when not writing, at the end of [pageId]'s text.
  void insertSnippet(String snippet, {String? pageId}) {
    if (!isActive) {
      final page = pageId == null ? null : notebook.loadedPage(pageId);
      if (page == null || notebook.readOnly) return;
      _writePage(page);
      if (!isActive) return;
    }
    final caret = _caret;
    final before = _source.substring(0, caret);
    final after = _source.substring(caret);
    final prefix = before.isEmpty || before.endsWith('\n\n')
        ? ''
        : (before.endsWith('\n') ? '\n' : '\n\n');
    final suffix = after.isEmpty || after.startsWith('\n\n')
        ? ''
        : (after.startsWith('\n') ? '\n' : '\n\n');
    final at = snippet.indexOf('‸');
    final text = snippet.replaceFirst('‸', '');
    _seal();
    _write(before + prefix + text + suffix + after);
    final position = caret + prefix.length + (at < 0 ? text.length : at);
    _activate(position, position);
    _seal();
    focusNode.requestFocus();
    notifyListeners();
  }

  static final _wordChar = RegExp(r'[\p{L}\p{N}_]', unicode: true);

  /// The word around source position [offset].
  (int, int) _wordAt(int offset) {
    var start = offset, end = offset;
    while (start > 0 && _wordChar.hasMatch(_source[start - 1])) {
      start--;
    }
    while (end < _source.length && _wordChar.hasMatch(_source[end])) {
      end++;
    }
    return (start, end);
  }

  /// Writes the page's `flow` text, continuing at its end (or starts it).
  void _writePage(PageData page) {
    for (final element in page.elements) {
      if (element is MarkdownElement && element.layout == MarkdownLayout.flow) {
        start(page.id, element.id, element.source.length);
        return;
      }
    }
    create(page.id);
  }

  void pointerMove(PointerMoveEvent event, PageHit hit) {
    if (_frameDrag case final drag?) {
      _dragFrame(drag, hit.point);
      return;
    }
    if (!_dragging) return;
    final target = _target;
    final page = notebook.loadedPage(hit.slot.pageId);
    if (target == null || page == null) return;
    final onText = hitAt(page, event.position);
    if (onText == null || onText.elementId != target.elementId) return;
    _activate(_anchor, onText.offset);
    notifyListeners();
  }

  void pointerUp(PointerEvent event) {
    _dragging = false;
    if (_frameDrag != null) {
      _frameDrag = null;
      notebook.history.seal(); // one drag, one undo step
    }
  }

  /// Height of the bar above a free block being written (points).
  static const frameBar = 9.0;

  ({bool resize, Offset from, PinRect rect, Object key})? _frameDrag;

  /// The free block being written, if [point] is on its bar (move) or on
  /// its right edge (widen).
  ({bool resize, Offset from, PinRect rect, Object key})? _frameAt(
    PageData page,
    Offset point,
  ) {
    final element = _element;
    final rect = element?.rect;
    if (element == null ||
        rect == null ||
        _target?.pageId != page.id ||
        element.layout != MarkdownLayout.free) {
      return null;
    }
    final right = rect.x + rect.width;
    final onBar =
        point.dy >= rect.y - frameBar - 2 &&
        point.dy <= rect.y &&
        point.dx >= rect.x &&
        point.dx <= right;
    // Drawn at fontSize/11 of its layout size.
    final height =
        (_hitMaps[element.id] == null ? 20.0 : _renderedHeight(element)) *
        element.effectiveFontSize /
        MarkdownElement.defaultFontSize;
    final onEdge =
        (point.dx - right).abs() <= 4 &&
        point.dy >= rect.y &&
        point.dy <= rect.y + height;
    if (!onBar && !onEdge) return null;
    return (resize: !onBar, from: point, rect: rect, key: Object());
  }

  /// The block's height in points, as last drawn.
  /// How tall [element] is drawn, in page points; null if it is not.
  double? heightOf(MarkdownElement element) =>
      _hitMaps[element.id]?.rootKey.currentContext == null
      ? null
      : _renderedHeight(element) *
            element.effectiveFontSize /
            MarkdownElement.defaultFontSize;

  double _renderedHeight(MarkdownElement element) {
    final box =
        _hitMaps[element.id]?.rootKey.currentContext?.findRenderObject()
            as RenderBox?;
    return box != null && box.hasSize ? box.size.height : 20;
  }

  void _dragFrame(
    ({bool resize, Offset from, PinRect rect, Object key}) drag,
    Offset point,
  ) {
    final element = _element;
    final target = _target;
    final page = target == null ? null : notebook.loadedPage(target.pageId);
    if (element == null || target == null || page == null) return;
    final delta = point - drag.from;
    final start = drag.rect;
    final rect = drag.resize
        ? PinRect(
            start.x,
            start.y,
            (start.width + delta.dx).clamp(
              min(60, page.size.width - start.x),
              max(
                min(60, page.size.width - start.x),
                page.size.width - start.x,
              ),
            ),
            start.height,
          )
        : PinRect(
            (start.x + delta.dx).clamp(
              0,
              max(0, page.size.width - start.width),
            ),
            (start.y + delta.dy).clamp(
              frameBar,
              max(frameBar, page.size.height - 20),
            ),
            start.width,
            start.height,
          );
    notebook.updateElements(target.pageId, [
      element.copyWith(rect: rect),
    ], mergeKey: drag.key);
  }

  // ---- Keyboard ----

  /// Keys the editor handles before the text field: moving between blocks,
  /// lists, formatting, undo, Esc.
  KeyEventResult onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final control = keys.isControlPressed || keys.isMetaPressed;
    final shift = keys.isShiftPressed;
    final key = event.logicalKey;
    final selection = controller.selection;
    final text = controller.text;

    if (key == LogicalKeyboardKey.escape) {
      stop();
      return KeyEventResult.handled;
    }
    if (control && key == LogicalKeyboardKey.keyZ) {
      _seal();
      shift ? notebook.redo() : notebook.undo();
      return KeyEventResult.handled;
    }
    if (control && key == LogicalKeyboardKey.keyY) {
      _seal();
      notebook.redo();
      return KeyEventResult.handled;
    }
    if (control && key == LogicalKeyboardKey.keyB) {
      _wrap('**');
      return KeyEventResult.handled;
    }
    if (control && key == LogicalKeyboardKey.keyI) {
      _wrap('*');
      return KeyEventResult.handled;
    }
    if (!selection.isValid) return KeyEventResult.ignored;

    final editor = editorKey.currentState?.renderEditable;
    final caret = selection.extentOffset;
    if (key == LogicalKeyboardKey.arrowUp && editor != null) {
      final line = editor.getLineAtOffset(TextPosition(offset: caret));
      if (line.start == 0 && _active.start > 0) {
        moveTo(_active.start - 1, extend: shift);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.arrowDown && editor != null) {
      final line = editor.getLineAtOffset(TextPosition(offset: caret));
      if (line.end >= text.length && _active.end < _source.length) {
        moveTo(_active.end + 1, extend: shift);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.arrowLeft &&
        !control &&
        caret == 0 &&
        (selection.isCollapsed || shift) &&
        _active.start > 0) {
      moveTo(_active.start - 1, extend: shift);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight &&
        !control &&
        caret == text.length &&
        (selection.isCollapsed || shift) &&
        _active.end < _source.length) {
      moveTo(_active.end + 1, extend: shift);
      return KeyEventResult.handled;
    }
    // Canc at the end of the block / Backspace at its start reach the line
    // break outside it: the lines below move up (or join the one above).
    if (key == LogicalKeyboardKey.delete &&
        selection.isCollapsed &&
        caret == text.length &&
        _active.end < _source.length) {
      _removeAt(_active.end, caretAfter: _active.end);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace &&
        selection.isCollapsed &&
        caret == 0 &&
        _active.start > 0) {
      _removeAt(_active.start - 1, caretAfter: _active.start - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter && !shift && selection.isCollapsed) {
      if (_continueList()) return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab && selection.isCollapsed) {
      if (_indentListItem(outdent: shift)) return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Removes the source character at [index] (outside the active block)
  /// and puts the caret at [caretAfter].
  void _removeAt(int index, {required int caretAfter}) {
    if (index < 0 || index >= _source.length) return;
    _write(_source.replaceRange(index, index + 1, ''));
    _activate(caretAfter, caretAfter);
    notifyListeners();
  }

  /// The line of the editor text holding [offset]: `[start, end)`.
  (int, int) _lineAt(String text, int offset) {
    final start = offset == 0 ? 0 : text.lastIndexOf('\n', offset - 1) + 1;
    var end = text.indexOf('\n', offset);
    if (end == -1) end = text.length;
    return (start, end);
  }

  static final _item = RegExp(
    r'^([ \t]*)([-*+]|(\d{1,9})([.)]))([ \t]+)(\[[ xX]\][ \t]+)?',
  );

  void _replaceText(String text, int caret) {
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: caret),
    );
  }

  /// Enter in a list item: a new item with the same marker (an empty item
  /// ends the list instead).
  bool _continueList() {
    final text = controller.text;
    final caret = controller.selection.extentOffset;
    final (start, end) = _lineAt(text, caret);
    final line = text.substring(start, end);
    // Quote and callout lines continue with their "> ".
    final quote = RegExp(r'^([ \t]*>[ \t]?)').firstMatch(line);
    if (quote != null) {
      _seal();
      if (line.substring(quote.end).trim().isEmpty) {
        // An empty "> " line ends the block.
        _replaceText(text.replaceRange(start, end, ''), start);
        return true;
      }
      final insert = '\n${quote.group(1)}';
      _replaceText(
        text.replaceRange(caret, caret, insert),
        caret + insert.length,
      );
      return true;
    }
    final match = _item.firstMatch(line);
    if (match == null) return false;
    _seal();
    if (line.substring(match.end).trim().isEmpty) {
      // Empty item: remove its marker, leaving an empty line.
      _replaceText(text.replaceRange(start, end, ''), start);
      return true;
    }
    final number = match.group(3);
    final marker = number == null
        ? match.group(2)!
        : '${int.parse(number) + 1}${match.group(4)}';
    final task = match.group(6) == null ? '' : '[ ] ';
    final insert = '\n${match.group(1)}$marker${match.group(5)}$task';
    _replaceText(
      text.replaceRange(caret, caret, insert),
      caret + insert.length,
    );
    return true;
  }

  /// Tab / Shift+Tab in a list item: indent or outdent it by two spaces.
  bool _indentListItem({required bool outdent}) {
    final text = controller.text;
    final caret = controller.selection.extentOffset;
    final (start, end) = _lineAt(text, caret);
    if (!_item.hasMatch(text.substring(start, end))) return false;
    _seal();
    if (outdent) {
      final spaces = text.startsWith('  ', start)
          ? 2
          : (text.startsWith(' ', start) || text.startsWith('\t', start)
                ? 1
                : 0);
      if (spaces == 0) return true;
      _replaceText(
        text.replaceRange(start, start + spaces, ''),
        caret - spaces,
      );
    } else {
      _replaceText(text.replaceRange(start, start, '  '), caret + 2);
    }
    return true;
  }

  /// Ctrl+B / Ctrl+I: wraps the selection in [marker] (or adds an empty
  /// pair at the caret).
  void _wrap(String marker) {
    final selection = controller.selection;
    if (!selection.isValid) return;
    _seal();
    final text = controller.text;
    final selected = selection.textInside(text);
    controller.value = TextEditingValue(
      text: text.replaceRange(
        selection.start,
        selection.end,
        '$marker$selected$marker',
      ),
      selection: selected.isEmpty
          ? TextSelection.collapsed(offset: selection.start + marker.length)
          : TextSelection(
              baseOffset: selection.start + marker.length,
              extentOffset: selection.end + marker.length,
            ),
    );
    _seal();
  }

  // ---- The editor ----

  /// The editor of the active block, placed by [MarkdownView] in place of
  /// the formatted block. A formula block shows its formula under it.
  Widget buildEditor() {
    final editor = Focus(
      onKeyEvent: onKey,
      child: EditableText(
        key: editorKey,
        controller: controller,
        focusNode: focusNode,
        style: MdTypography.base,
        cursorColor: MdTypography.accent,
        backgroundCursorColor: const Color(0xffbdbdbd),
        selectionColor: MdTypography.accent.withValues(alpha: 0.25),
        maxLines: null,
        keyboardType: TextInputType.multiline,
        textScaler: TextScaler.noScaling,
        cursorWidth: 1.2,
      ),
    );
    final document = MdDocument.parse(controller.text);
    final math =
        document.blocks.length == 1 &&
        document.blocks.single.kind == MdBlockKind.math;
    if (!math) return editor;
    final tex = document.blocks.single.lines
        .map((l) => document.text(l.content))
        .join('\n')
        .trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        editor,
        const SizedBox(height: 4),
        Center(child: MarkdownBlockView.mathView(tex, display: true)),
      ],
    );
  }

  @override
  void dispose() {
    _pendingClick?.cancel();
    stop();
    _disposed = true;
    _sealTimer?.cancel();
    controller.dispose();
    focusNode.dispose();
    super.dispose();
  }
}
