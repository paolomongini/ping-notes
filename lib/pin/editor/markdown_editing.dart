import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/editor/touch_keyboard.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_parser.dart';
import 'package:ping_notes/pin/elements/markdown/md_source_style.dart';
import 'package:ping_notes/pin/elements/markdown/md_view.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/outline.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/paper/paper.dart';
import 'package:ping_notes/pin/paper/text_grid.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

/// Writing Markdown on the pages with the Write tool: a click writes the page's text inside the margins, a double click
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

  /// The caret moved to [caret] (on screen) by the keyboard: keep it in view.
  void Function(Rect caret)? onCaretMoved;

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

  TextGrid get _grid => TextGrid.of(notebook.outline.settings);

  /// Where the text and the squares of [page] are.
  PageGrid _gridOf(PageData page) => PageGrid.of(
    page.size,
    page.background,
    _grid,
    stick: notebook.outline.stickOf(page.id),
  );

  final controller = MarkdownSourceController();

  /// Between the field and [controller], where the keyboard is on screen.
  late final TouchKeyboardController? _touchField =
      TouchKeyboardController.isNeeded
      ? TouchKeyboardController(controller, onDeleteBefore: _deleteBefore)
      : null;

  /// How many characters the field has before the block's text.
  int get _lead => _touchField == null ? 0 : 1;

  /// Whether [editor] is laid out with the text as it is now.
  bool _isCurrent(RenderEditable editor) =>
      editor.plainText ==
      (_touchField == null
          ? controller.text
          : '${TouchKeyboardController.shownLead}${controller.text}');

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

  /// Where the selection starts, if outside the block being written: the
  /// caret's end of the selection is always in that block, which shows its
  /// part; the other blocks show theirs with [MdHitMap.selection].
  int? _outerBase;

  /// What the editor held after the last change taken in.
  TextEditingValue _seen = TextEditingValue.empty;

  MdDocument get _document {
    final element = _element;
    return element != null && element.source == _source
        ? markdownDocumentOf(element)
        : MdDocument.parse(_source);
  }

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
    } else {
      _seal(); // typing somewhere else is a new undo step
    }
    _source = _element?.source ?? '';
    _activate(caret, extent ?? caret);
    focusNode.requestFocus();
    if (_touchField != null) _showKeyboard();
    notifyListeners();
    // E.g. a page made from lines that did not fit may not fit either.
    _scheduleOverflowCheck();
  }

  /// The keyboard on screen may have been put away while writing: having the
  /// focus already, the field would not ask for it again.
  void _showKeyboard() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_disposed || _target == null || !focusNode.hasFocus) return;
    editorKey.currentState?.requestKeyboard();
  });

  /// Ends writing. An element left empty is removed (in the same undo step
  /// as its creation and typing).
  void stop({bool keepPendingClick = false}) {
    // A click waiting to act (single vs double) is cancelled when writing is
    // ended from outside (tool change, eraser).
    if (!keepPendingClick) {
      _pendingClick?.cancel();
      _pendingClick = null;
    }
    _endDrag();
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
    _leave();
  }

  /// Nothing is being written anymore.
  void _leave() {
    final target = _target;
    if (target == null) return;
    notebook.removeListener(_onNotebookChanged);
    controller.removeListener(_onTextChanged);
    _hitMaps[target.elementId]?.selection.value = null;
    _outerBase = null;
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
    if (at != null) at = _gridOf(page).snap(at);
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
  /// block holding [extent] active.
  void _activate(int base, int extent) {
    _goalX = null;
    final length = _source.length;
    extent = extent.clamp(0, length);
    base = base.clamp(0, length);
    _active = activeRangeFor(_document, extent);
    final (:start, :end) = _active;
    _outerBase = base < start || base > end ? base : null;
    _setEditor(
      TextEditingValue(
        text: _source.substring(start, end),
        selection: TextSelection(
          baseOffset: base.clamp(start, end) - start,
          extentOffset: extent - start,
        ),
      ),
    );
    _showOuterSelection();
  }

  void _setEditor(TextEditingValue value) {
    _syncing = true;
    controller.value = value;
    _syncing = false;
    _seen = controller.value;
  }

  /// Shows the part of the selection outside the block being written.
  void _showOuterSelection() {
    final target = _target;
    if (target == null) return;
    hitMapFor(target.elementId).selection.value = _outerBase == null
        ? null
        : _selected;
  }

  /// The caret in source positions.
  int get _caret => _active.start + controller.selection.extentOffset;
  int get _anchor =>
      _outerBase ?? _active.start + controller.selection.baseOffset;

  /// The selected source range (empty: only a caret).
  MdRange get _selected {
    if (!controller.selection.isValid) {
      return (start: _active.end, end: _active.end);
    }
    return (start: min(_anchor, _caret), end: max(_anchor, _caret));
  }

  bool get hasSelection => isActive && _selected.start != _selected.end;

  void _onTextChanged() {
    if (_syncing || _target == null) return;
    final before = _seen;
    final value = _seen = controller.value;
    if (value.text == before.text) {
      if (value.selection == before.selection) return;
      if (_outerBase != null) {
        // The caret was moved away (e.g. PageDown): nothing is selected.
        if (value.selection.isCollapsed &&
            !HardwareKeyboard.instance.isShiftPressed) {
          _outerBase = null;
        }
        _showOuterSelection();
      }
      _followCaret();
      return;
    }
    if (_drag != null) _endDrag();
    if (notebook.readOnly) {
      _setEditor(before);
      return;
    }
    // Enter on a keyboard on screen: no key came before it (see [onKey]).
    if (_touchField != null &&
        _outerBase == null &&
        before.selection.isCollapsed &&
        !HardwareKeyboard.instance.isShiftPressed &&
        value.text ==
            before.text.replaceRange(
              before.selection.start,
              before.selection.start,
              '\n',
            )) {
      _setEditor(before);
      if (_continueList()) return;
      _setEditor(value);
    }
    if (_outerBase case final outer?) {
      // The editor replaced its part of the selection: the rest goes too.
      final old = before.selection;
      final caret = _active.start + old.extentOffset;
      final head = before.text.substring(0, old.start);
      final tail = before.text.substring(old.end);
      final inserted =
          value.text.length >= head.length + tail.length &&
              value.text.startsWith(head) &&
              value.text.endsWith(tail)
          ? value.text.substring(head.length, value.text.length - tail.length)
          : ''; // a Backspace
      final from = min(outer, caret);
      _replace((start: from, end: max(outer, caret)), inserted);
      if (inserted.isNotEmpty) _compose(value.composing, from - old.start);
      return;
    }
    final selection = value.selection;
    final base = _active.start + (selection.isValid ? selection.baseOffset : 0);
    final extent =
        _active.start + (selection.isValid ? selection.extentOffset : 0);
    _write(_source.replaceRange(_active.start, _active.end, value.text));
    final range = activeRangeFor(_document, extent);
    if (range.start != _active.start ||
        range.end != _active.start + value.text.length) {
      // The block split, merged or changed kind: follow the caret.
      final before = _active.start;
      _activate(base, extent);
      _compose(value.composing, before);
    } else {
      _active = range;
    }
    _edited();
  }

  /// Text still being composed (a dead key, an input method) stays so in
  /// another block, or its final form would be added to it. [composing] is
  /// relative to source position [from].
  void _compose(TextRange composing, int from) {
    if (!composing.isValid || composing.isCollapsed) return;
    final start = composing.start + from - _active.start;
    final end = composing.end + from - _active.start;
    if (start < 0 || end > controller.text.length) return;
    _setEditor(
      controller.value.copyWith(
        composing: TextRange(start: start, end: end),
      ),
    );
  }

  /// After every change of the text made here.
  void _edited() {
    _goalX = null;
    notifyListeners();
    _scheduleOverflowCheck();
    _followCaret();
  }

  /// Replaces [range] of the source with [text], the caret after it.
  void _replace(MdRange range, String text) {
    if (_target == null || notebook.readOnly) return;
    _seal();
    _write(_source.replaceRange(range.start, range.end, text));
    final caret = range.start + text.length;
    _activate(caret, caret);
    _edited();
  }

  var _followPending = false;

  /// Brings the caret into view, e.g. when the keyboard has covered it.
  void followCaret() {
    if (_target != null) _followCaret();
  }

  /// Once laid out, tells where the caret is.
  void _followCaret() {
    if (_followPending || onCaretMoved == null) return;
    _followPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followPending = false;
      if (_disposed || _target == null || _drag != null) return;
      final caret = _caretOnScreen();
      if (caret != null) onCaretMoved?.call(caret);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// The caret on screen, or null if the editor does not show it (yet).
  Rect? _caretOnScreen() {
    final editor = editorKey.currentState?.renderEditable;
    final selection = controller.selection;
    if (editor == null ||
        !editor.attached ||
        !editor.hasSize ||
        !selection.isValid ||
        !_isCurrent(editor)) {
      return null;
    }
    final caret = editor.getLocalRectForCaret(
      TextPosition(
        offset: selection.extentOffset + _lead,
        affinity: selection.affinity,
      ),
    );
    return Rect.fromPoints(
      editor.localToGlobal(caret.topLeft),
      editor.localToGlobal(caret.bottomRight),
    );
  }

  // ---- Clipboard ----

  void selectAll() {
    if (!isActive) return;
    focusNode.requestFocus();
    _seal();
    _activate(0, _source.length);
    notifyListeners();
  }

  /// Copies the selected source; false if nothing is selected.
  bool copy() {
    if (!hasSelection) return false;
    final (:start, :end) = _selected;
    Clipboard.setData(ClipboardData(text: _source.substring(start, end)));
    return true;
  }

  void cut() {
    if (notebook.readOnly || !copy()) return;
    focusNode.requestFocus();
    _replace(_selected, '');
  }

  /// Asked to paste when the clipboard has no text: it may have an image.
  VoidCallback? onPasteOther;

  /// Puts the text of the clipboard in place of the selection.
  Future<void> paste() async {
    final target = _target;
    if (target == null || notebook.readOnly) return;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    // Writing may have ended or gone elsewhere meanwhile.
    if (_disposed || _target != target) return;
    if (text == null || text.isEmpty) {
      onPasteOther?.call();
      return;
    }
    focusNode.requestFocus();
    _replace(_selected, text);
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
      _endDrag();
      _padFrom = null;
      _leave();
      return;
    }
    if (element.source == _source) return;
    // Undo, redo or another view: what fitted before no longer applies.
    _lastFit = null;
    _endDrag();
    final old = _source, now = element.source;
    // The caret goes where the text changed: after what came back.
    final most = min(old.length, now.length);
    var ahead = 0;
    while (ahead < most && old.codeUnitAt(ahead) == now.codeUnitAt(ahead)) {
      ahead++;
    }
    // Repeated text must not count twice ("foofoo" back to "foo").
    var same = 0;
    while (same < most - ahead &&
        old.codeUnitAt(old.length - 1 - same) ==
            now.codeUnitAt(now.length - 1 - same)) {
      same++;
    }
    _source = now;
    _activate(now.length - same, now.length - same);
    notifyListeners();
    _followCaret();
  }

  /// Moves the caret to source position [offset] (keeping the anchor when
  /// [extend]).
  void moveTo(int offset, {bool extend = false}) {
    if (_target == null) return;
    _seal();
    _activate(extend ? _anchor : offset, offset);
    notifyListeners();
    _followCaret();
  }

  // ---- Past the bottom of the page ----

  var _overflowCheckPending = false;
  var _following = false;

  /// After the next frame (when the text is laid out), moves the lines past
  /// the bottom margin to a new page.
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
    onMessage?.call('This note is full: drag its corner to make it bigger.');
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
    final scale = _grid.scaleOf(element);
    final limit = _gridOf(page).text.height / scale;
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
    // The lines are drawn a bit lower than their squares: under the last
    // one that fits, whatever it is.
    final past = limit + _grid.metricsOf(element).mostDrop + 1;
    final position = hitAt(page, root.localToGlobal(Offset(4, past)));
    var split = position == null || position.elementId != element.id
        ? source.length
        : position.offset;
    // A word that does not fit goes whole; a line break stays behind.
    final lineStart = split == 0 ? 0 : source.lastIndexOf('\n', split - 1) + 1;
    if (split > lineStart) {
      final space = source.lastIndexOf(' ', split - 1);
      if (space >= lineStart) split = space + 1;
    }
    for (final block in markdownDocumentOf(element).blocks) {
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
      onMessage?.call('The next page is taken: add a page to go on.');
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
        // The text goes on, and so does the paper.
        background: paperForNewPage(
          notebook.outline.settings,
          beside: page.background,
        ),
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

  /// The selection being made with the pointer.
  _TextDrag? _drag;

  /// Forgets it; the text looks as before.
  void _endDrag() {
    final drag = _drag;
    if (drag == null) return;
    _drag = null;
    _hitMaps[drag.elementId]?.selection.value = null;
  }

  /// The last press: its time and place, how many in a row, and the text
  /// position it was on.
  ({
    Duration time,
    Offset position,
    int clicks,
    ({String elementId, int offset})? on,
  })?
  _lastPress;

  /// The Markdown text under [global] on [page]: element and source offset.
  ({String elementId, int offset})? hitAt(PageData page, Offset global) {
    for (final element in page.elements.reversed) {
      if (element is! MarkdownElement) continue;
      if (_hitMaps[element.id]?.contains(global, slack: 6) ?? false) {
        final offset = _offsetAt(element.id, global);
        if (offset != null) return (elementId: element.id, offset: offset);
      }
    }
    return null;
  }

  /// Whether [global] is on the text being written.
  bool isWritingAt(String pageId, Offset global) {
    final target = _target;
    return target != null &&
        target.pageId == pageId &&
        (_hitMaps[target.elementId]?.contains(global, slack: 6) ?? false);
  }

  /// The source position of text [elementId] nearest to [global], in the
  /// block being written or in the others.
  int? _offsetAt(String elementId, Offset global) {
    final nearest = _hitMaps[elementId]?.nearest(global);
    if (_target?.elementId == elementId) {
      final editor = editorKey.currentState?.renderEditable;
      if (editor != null && editor.attached && editor.hasSize) {
        final distance = MdHitMap.distanceTo(
          editor.size,
          editor.globalToLocal(global),
        );
        if (nearest == null || distance <= nearest.distance) {
          return _active.start +
              (editor.getPositionForPoint(global).offset - _lead).clamp(
                0,
                controller.text.length,
              );
        }
      }
    }
    return nearest?.offset;
  }

  /// A press of the Write tool: on text it places the caret (a double
  /// click selects the word, a triple one the line) and dragging selects;
  /// elsewhere a click writes the page's text and a
  /// double click adds a free block. Then [pointerMove] and [pointerUp]
  /// follow.
  void pointerDown(PointerDownEvent event, PageHit hit) {
    final page = notebook.loadedPage(hit.slot.pageId);
    final last = _lastPress;
    final again =
        last != null &&
        event.timeStamp - last.time < const Duration(milliseconds: 500) &&
        (event.position - last.position).distance < 8;
    final doubleClick = again && last.clicks == 1;
    _lastPress = (
      time: event.timeStamp,
      position: event.position,
      clicks: again ? last.clicks % 3 + 1 : 1,
      on: null,
    );
    if (notebook.readOnly) return;
    if (page == null) {
      // Still loading: write its text once it is there.
      final down = event.timeStamp;
      notebook.page(hit.slot.pageId).then((page) {
        if (_lastPress?.time == down && !isActive) _writePage(page);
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
      _pressText(page, onText, event, again ? last : null);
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

  /// A tap or a double tap of a finger, whose drags scroll: as a click of the
  /// mouse, already known to be single or double.
  void tap(PageHit hit, Offset global, {bool twice = false}) {
    _lastPress = null;
    for (var i = 0; i < (twice ? 2 : 1); i++) {
      pointerDown(
        PointerDownEvent(
          kind: PointerDeviceKind.touch,
          position: global,
          timeStamp: Duration(milliseconds: i),
        ),
        hit,
      );
      pointerUp(
        PointerUpEvent(kind: PointerDeviceKind.touch, position: global),
      );
    }
    final pending = _pendingClick;
    if (pending == null) return;
    pending.cancel();
    _pendingClick = null;
    final page = notebook.loadedPage(hit.slot.pageId);
    if (page != null && !isActive) _writePageAt(page, hit.point);
  }

  /// A press on a text: starts selecting. The block under it shows its
  /// source only at the release: the text must not move under the pointer
  /// while selecting, or between the clicks of a double click.
  void _pressText(
    PageData page,
    ({String elementId, int offset}) on,
    PointerDownEvent event,
    ({
      Duration time,
      Offset position,
      int clicks,
      ({String elementId, int offset})? on,
    })?
    last,
  ) {
    _pendingClick?.cancel();
    _pendingClick = null;
    final id = on.elementId;
    if (!isEditing(page.id, id)) stop();
    final element = notebook
        .loadedPage(page.id)
        ?.elements
        .whereType<MarkdownElement>()
        .where((e) => e.id == id)
        .firstOrNull;
    if (element == null) return;
    final source = element.source;

    // A second click is where the first one was, even if showing the source
    // moved the text.
    final first = last?.on;
    final repeated =
        first != null && first.elementId == id && first.offset <= source.length;
    final clicks = repeated ? last!.clicks % 3 + 1 : 1;
    final offset = (repeated ? first.offset : on.offset).clamp(
      0,
      source.length,
    );
    _lastPress = (
      time: event.timeStamp,
      position: event.position,
      clicks: clicks,
      on: (elementId: id, offset: offset),
    );

    final editing = isEditing(page.id, id);
    final extend = HardwareKeyboard.instance.isShiftPressed && editing;
    final drag = _drag = _TextDrag(
      pageId: page.id,
      elementId: id,
      source: source,
      clicks: extend ? 1 : clicks,
      from: event.position,
      before: editing ? (base: _anchor, extent: _caret) : null,
    );
    drag.anchor = extend
        ? (start: _anchor, end: _anchor)
        : _unitAt(source, offset, clicks);
    _dragTo(drag, offset);
  }

  /// What a click selects around [offset]: nothing, the word or the line.
  static MdRange _unitAt(String source, int offset, int clicks) {
    final (start, end) = switch (clicks) {
      2 => _wordAt(source, offset),
      3 => _lineAt(source, offset),
      _ => (offset, offset),
    };
    return (start: start, end: end);
  }

  /// Selects from where [drag] started to [offset]. Only painted: nothing
  /// is laid out again until the release.
  void _dragTo(_TextDrag drag, int offset) {
    final anchor = drag.anchor;
    final unit = _unitAt(drag.source, offset, drag.clicks);
    if (unit.start < anchor.start) {
      drag
        ..base = anchor.end
        ..extent = unit.start;
    } else {
      drag
        ..base = anchor.start
        ..extent = max(unit.end, anchor.end);
    }
    final range = (
      start: min(drag.base, drag.extent),
      end: max(drag.base, drag.extent),
    );
    var outside = true;
    if (isEditing(drag.pageId, drag.elementId)) {
      final (:start, :end) = _active;
      outside = range.start < start || range.end > end;
      _setEditor(
        controller.value.copyWith(
          selection: TextSelection(
            baseOffset: drag.base.clamp(start, end) - start,
            extentOffset: drag.extent.clamp(start, end) - start,
          ),
          composing: TextRange.empty,
        ),
      );
    }
    hitMapFor(drag.elementId).selection.value = outside ? range : null;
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
    final area = _gridOf(page).text;
    final margin = area.top;
    MarkdownElement? flow;
    for (final element in page.elements) {
      if (element is MarkdownElement && element.layout == MarkdownLayout.flow) {
        flow = element;
        break;
      }
    }
    final fontSize = flow?.effectiveFontSize ?? newFontSize;
    final scale = _grid.scaleFor(fontSize);
    final line = _grid.metricsFor(fontSize).line * scale;
    final room = area.height;
    // N line breaks make N + 1 lines: stay inside the page.
    final maxBreaks = max(0, (room / line + 0.01).floor() - 1);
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
    final roomLeft = ((room - height * scale) / line + 0.01).floor();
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
        onMessage?.call('Code copied');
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
  static (int, int) _wordAt(String source, int offset) {
    var start = offset, end = offset;
    while (start > 0 && _wordChar.hasMatch(source[start - 1])) {
      start--;
    }
    while (end < source.length && _wordChar.hasMatch(source[end])) {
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
    final drag = _drag;
    if (drag == null) return;
    // A click with a small movement is still a click.
    if (!drag.moved && (event.position - drag.from).distance < 4) return;
    drag.moved = true;
    // Also past the ends of the text, or beside it: the nearest position.
    final offset = _offsetAt(drag.elementId, event.position);
    if (offset != null) _dragTo(drag, offset);
  }

  void pointerUp(PointerEvent event) {
    if (_drag case final drag?) {
      _endDrag();
      if (event is! PointerCancelEvent) {
        start(drag.pageId, drag.elementId, drag.base, extent: drag.extent);
      } else if (drag.before case final before?) {
        _activate(before.base, before.extent);
      }
    }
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
        _grid.scaleOf(element);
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
      : _renderedHeight(element) * _grid.scaleOf(element);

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
    final to = _gridOf(page)
        .snap(Offset(start.x + delta.dx, start.y + delta.dy));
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
            to.dx.clamp(0, max(0, page.size.width - start.width)),
            to.dy.clamp(frameBar, max(frameBar, page.size.height - 20)),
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
    // On Apple systems Cmd gives the commands and Alt moves by words; there
    // Ctrl+A or Cmd+arrow have other meanings, known to the editor.
    final apple =
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.iOS;
    // Not with Alt: AltGr (Ctrl+Alt on Windows) types characters.
    final control =
        (apple ? keys.isMetaPressed : keys.isControlPressed) &&
        !keys.isAltPressed;
    final byWord = apple ? keys.isAltPressed : control;
    final toLineEnd = apple && control;
    final shift = keys.isShiftPressed;
    final key = event.logicalKey;
    final isVertical =
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown;
    if (!isVertical && !_modifiers.contains(key)) _goalX = null;

    if (key == LogicalKeyboardKey.escape) {
      stop();
      return KeyEventResult.handled;
    }
    if (_drag != null) return KeyEventResult.handled; // the pointer has it
    if (control) {
      final action = switch (key) {
        LogicalKeyboardKey.keyZ when shift => notebook.redo,
        LogicalKeyboardKey.keyZ => notebook.undo,
        LogicalKeyboardKey.keyY => notebook.redo,
        _ => null,
      };
      if (action != null) {
        _seal();
        action();
        return KeyEventResult.handled;
      }
      switch (key) {
        case LogicalKeyboardKey.keyB:
          _wrap('**');
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyI:
          _wrap('*');
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyA:
          selectAll();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyC || LogicalKeyboardKey.insert:
          copy();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyX:
          cut();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyV when !shift:
          unawaited(paste());
          return KeyEventResult.handled;
        case LogicalKeyboardKey.home:
          moveTo(0, extend: shift);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.end:
          moveTo(_source.length, extend: shift);
          return KeyEventResult.handled;
      }
    }
    if (shift && key == LogicalKeyboardKey.insert) {
      unawaited(paste());
      return KeyEventResult.handled;
    }
    if (shift && key == LogicalKeyboardKey.delete) {
      cut();
      return KeyEventResult.handled;
    }
    if (!controller.selection.isValid) return KeyEventResult.ignored;

    // A selection over more than one block: the editor knows only its part.
    if (_outerBase != null) {
      final selected = _selected;
      switch (key) {
        case LogicalKeyboardKey.backspace || LogicalKeyboardKey.delete:
          _replace(selected, '');
          return KeyEventResult.handled;
        case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
          _replace(selected, '\n');
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowUp
            when !shift:
          moveTo(selected.start);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowDown
            when !shift:
          moveTo(selected.end);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.home || LogicalKeyboardKey.end when !shift:
          moveTo(_caret); // then the editor goes on from there
      }
    }

    final selection = controller.selection;
    final text = controller.text;
    final caret = selection.extentOffset;
    if (isVertical) {
      final up = key == LogicalKeyboardKey.arrowUp;
      if (_onEdgeLine(up: up) &&
          (up ? _active.start > 0 : _active.end < _source.length)) {
        final to = _beyond(up: up);
        final column = _goalX;
        moveTo(to, extend: shift);
        _goalX = column;
        return KeyEventResult.handled;
      }
      _goalX ??= _caretX();
    }
    if (key == LogicalKeyboardKey.arrowLeft &&
        !toLineEnd &&
        caret == 0 &&
        (selection.isCollapsed || shift) &&
        _active.start > 0) {
      final to = _active.start - 1;
      moveTo(byWord ? _wordBefore(to) : to, extend: shift);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight &&
        !toLineEnd &&
        caret == text.length &&
        (selection.isCollapsed || shift) &&
        _active.end < _source.length) {
      final to = _active.end + 1;
      moveTo(byWord ? _wordAfter(to) : to, extend: shift);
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
      _deleteBefore();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter && !shift && selection.isCollapsed) {
      if (_continueList()) return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      // Never to another button: what is typed next would be lost.
      if (!control) _tab(outdent: shift);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  static final _modifiers = {
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
  };

  /// The column kept by the up and down arrows from block to block, in the
  /// text's own units.
  double? _goalX;

  RenderBox? get _root {
    final root =
        _hitMaps[_target?.elementId]?.rootKey.currentContext?.findRenderObject()
            as RenderBox?;
    return root != null && root.attached && root.hasSize ? root : null;
  }

  double? _caretX() {
    final caret = _caretOnScreen();
    return caret == null ? null : _root?.globalToLocal(caret.center).dx;
  }

  /// Whether the caret is on the first ([up]) or last line of its block, as
  /// shown (a long line takes more than one).
  bool _onEdgeLine({required bool up}) {
    final text = controller.text;
    final caret = controller.selection.extentOffset;
    final editor = editorKey.currentState?.renderEditable;
    if (text.isEmpty) return true; // the editor would say line -1
    // Keys may come faster than frames: then only the line breaks are known.
    if (editor == null || !editor.attached || !_isCurrent(editor)) {
      return !(up ? text.substring(0, caret) : text.substring(caret)).contains(
        '\n',
      );
    }
    final line = editor.getLineAtOffset(TextPosition(offset: caret + _lead));
    return up ? line.start == 0 : line.end >= text.length + _lead;
  }

  /// The position in the block above or below, in the caret's column.
  int _beyond({required bool up}) {
    final fallback = up ? _active.start - 1 : _active.end + 1;
    final root = _root;
    final x = _goalX ??= _caretX();
    final editor = editorKey.currentState?.renderEditable;
    if (root == null || x == null || _caretOnScreen() == null) return fallback;
    final box = editor!;
    final edge = root.globalToLocal(
      box.localToGlobal(Offset(0, up ? -2 : box.size.height + 2)),
    );
    final offset = _hitMaps[_target!.elementId]
        ?.nearest(root.localToGlobal(Offset(x, edge.dy)))
        ?.offset;
    if (offset == null || (up ? offset > fallback : offset < fallback)) {
      return fallback;
    }
    return offset;
  }

  int _wordBefore(int offset) {
    while (offset > 0 && !_wordChar.hasMatch(_source[offset - 1])) {
      offset--;
    }
    return _wordAt(_source, offset).$1;
  }

  int _wordAfter(int offset) {
    while (offset < _source.length && !_wordChar.hasMatch(_source[offset])) {
      offset++;
    }
    return _wordAt(_source, offset).$2;
  }

  /// Backspace at the start of the block: what is selected goes, or the line
  /// joins the one above.
  void _deleteBefore() {
    if (_target == null || _drag != null) return;
    if (_outerBase != null) {
      _replace(_selected, '');
    } else if (_active.start > 0) {
      _removeAt(_active.start - 1, caretAfter: _active.start - 1);
    }
  }

  /// Removes the source character at [index] (outside the active block)
  /// and puts the caret at [caretAfter].
  void _removeAt(int index, {required int caretAfter}) {
    if (index < 0 || index >= _source.length) return;
    if (notebook.readOnly) return;
    _write(_source.replaceRange(index, index + 1, ''));
    _activate(caretAfter, caretAfter);
    _edited();
  }

  /// The line of [text] holding [offset]: `[start, end)`.
  static (int, int) _lineAt(String text, int offset) {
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
    final kind = _document.blocks
        .where((block) => block.range == _active)
        .firstOrNull
        ?.kind;
    if (kind == MdBlockKind.code || kind == MdBlockKind.math) return false;
    // Quote and callout lines continue with their "> ".
    final quote = RegExp(r'^([ \t]*>[ \t]?)').firstMatch(line);
    if (quote != null) {
      if (caret < start + quote.end) return false;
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
    // Before the item's text, Enter only moves it down.
    if (match == null || caret < start + match.end) return false;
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
        max(start, caret - spaces),
      );
    } else {
      _replaceText(text.replaceRange(start, start, '  '), caret + 2);
    }
    return true;
  }

  /// Tab: indents the list item, or all the selected lines; elsewhere it
  /// is four spaces. With [outdent] (Shift+Tab) the reverse.
  void _tab({required bool outdent}) {
    if (notebook.readOnly) return;
    if (!hasSelection) {
      if (_indentListItem(outdent: outdent) || outdent) return;
      _replace(_selected, '    ');
      return;
    }
    final base = _anchor, extent = _caret;
    final first = _lineAt(_source, _selected.start).$1;
    final last = _lineAt(_source, _selected.end).$2;
    var newBase = base, newExtent = extent;
    var at = first;
    final lines = <String>[];
    for (final line in _source.substring(first, last).split('\n')) {
      final by = line.trim().isEmpty
          ? 0
          : !outdent
          ? 2
          : -(line.startsWith('  ')
                ? 2
                : line.startsWith(' ') || line.startsWith('\t')
                ? 1
                : 0);
      lines.add(by >= 0 ? ' ' * by + line : line.substring(-by));
      // The selection stays on the same text.
      int moved(int offset) =>
          offset <= at ? 0 : (by < 0 ? -min(-by, offset - at) : by);
      newBase += moved(base);
      newExtent += moved(extent);
      at += line.length + 1;
    }
    _seal();
    _write(_source.replaceRange(first, last, lines.join('\n')));
    _activate(newBase, newExtent);
    _edited();
  }

  /// Where [marker] is syntax (not in code, a formula…) between [start] and
  /// [end] of the editor's text.
  List<int> _markersIn(String marker, int start, int end) {
    final document = _document;
    final result = <int>[];
    var line = _active.start;
    for (final text in controller.text.split('\n')) {
      final range = (start: line, end: line + text.length);
      for (final run in document.inline(range)) {
        final at = run.range.start - _active.start;
        if (run.marker &&
            document.text(run.range) == marker &&
            at >= start &&
            at + marker.length <= end) {
          result.add(at);
        }
      }
      line = range.end + 1;
    }
    return result;
  }

  /// Ctrl+B / Ctrl+I: wraps the selection in [marker] (or adds an empty
  /// pair at the caret); if it is there already, removes it.
  void _wrap(String marker) {
    var selection = controller.selection;
    if (!selection.isValid || _outerBase != null || notebook.readOnly) return;
    _seal();
    final text = controller.text;
    var start = selection.start, end = selection.end;
    // `** a**` is not bold: spaces stay outside.
    while (start < end && text[start].trim().isEmpty) {
      start++;
    }
    while (end > start && text[end - 1].trim().isEmpty) {
      end--;
    }
    final size = marker.length;
    // Pieces inside the selection that have it already: if it is all one
    // piece the markers go, otherwise they become one.
    final markers = _markersIn(marker, start, end);
    if (markers.length >= 2 && markers.length.isEven) {
      var inside = text.substring(start, end);
      for (final at in markers.reversed) {
        inside = inside.replaceRange(at - start, at - start + size, '');
      }
      final whole =
          markers.length == 2 &&
          markers.first == start &&
          markers.last == end - size;
      final from = whole ? start : start + size;
      controller.value = TextEditingValue(
        text: text.replaceRange(
          start,
          end,
          whole ? inside : '$marker$inside$marker',
        ),
        selection: TextSelection(
          baseOffset: from,
          extentOffset: from + inside.length,
        ),
      );
      _seal();
      return;
    }
    var before = 0, after = 0;
    while (start - before > 0 && text[start - before - 1] == '*') {
      before++;
    }
    while (end + after < text.length && text[end + after] == '*') {
      after++;
    }
    final around = min(before, after);
    // One asterisk is italic, two bold, three both.
    final there = size == 2 ? around >= 2 : around.isOdd;
    final inside = text.substring(start, end);
    final from = there ? start - size : start + size;
    selection = TextSelection(
      baseOffset: from,
      extentOffset: from + inside.length,
    );
    controller.value = TextEditingValue(
      text: there
          ? text.replaceRange(start - size, end + size, inside)
          : text.replaceRange(start, end, '$marker$inside$marker'),
      selection: selection,
    );
    _seal();
  }

  // ---- The editor ----

  /// The editor of the active block, placed by [MarkdownView] in place of
  /// the formatted block. A formula block shows its formula under it.
  Widget buildEditor() {
    final element = _element;
    final metrics = controller.metrics = element == null
        ? MdMetrics.free
        : _grid.metricsOf(element);
    final editor = Focus(
      onKeyEvent: onKey,
      child: metrics.dropped(
        controller.lineStyle,
        EditableText(
          key: editorKey,
          controller: _touchField ?? controller,
          focusNode: focusNode,
          style: metrics.base,
          strutStyle: metrics.strut(controller.lineStyle),
          cursorColor: MdTypography.accent,
          backgroundCursorColor: const Color(0xffbdbdbd),
          selectionColor: MdTypography.selection,
          maxLines: null,
          keyboardType: TextInputType.multiline,
          textScaler: TextScaler.noScaling,
          cursorWidth: 1.2,
          // By default a click outside takes the keyboard away: a button of
          // the toolbar, or another block, would stop the writing.
          onTapOutside: (_) {},
        ),
      ),
    );
    final document = _document;
    final math = document.blocks
        .where((b) => b.kind == MdBlockKind.math && b.range == _active)
        .firstOrNull;
    if (math == null) return editor;
    final tex = math.lines
        .map((l) => document.text(l.content))
        .join('\n')
        .trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        editor,
        if (metrics.isFree) const SizedBox(height: 4),
        MdSnap(
          metrics: metrics,
          child: metrics.dropped(
            metrics.base,
            Center(
              child: MarkdownBlockView.mathView(
                tex,
                display: true,
                fontSize: metrics.body,
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _pendingClick?.cancel();
    stop();
    _disposed = true;
    _sealTimer?.cancel();
    _touchField?.dispose();
    controller.dispose();
    focusNode.dispose();
    super.dispose();
  }
}

/// A selection being made with the pointer (see
/// [MarkdownEditing.pointerDown]).
class _TextDrag {
  new({
    required this.pageId,
    required this.elementId,
    required this.source,
    required this.clicks,
    required this.from,
    required this.before,
  });

  final String pageId;
  final String elementId;
  final String source;

  /// 2: whole words, 3: whole lines.
  final int clicks;
  final Offset from;

  /// The selection there was, if the text was being written.
  final ({int base, int extent})? before;

  /// What the first press selected: it stays selected.
  late MdRange anchor;
  var base = 0;
  var extent = 0;

  /// The pointer went far enough from [from] to be a drag.
  var moved = false;
}
