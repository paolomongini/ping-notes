import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/text/page_text.dart';
import 'package:ping_notes/pin/text/pdf_links.dart';
import 'package:ping_notes/pin/text/pdf_text_cache.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

/// Selected PDF text on one page. Not saved and not undoable: it belongs to
/// the view.
final class PinTextSelection {
  new({
    required this.slot,
    required this.source,
    required this.text,
    required this.start,
    required this.end,
  });

  final PageSlot slot;
  final PdfBackground source;
  final PageText text;

  /// Characters `[start, end)` of [text].
  final int start;
  final int end;

  /// What Ctrl+C copies.
  String get copyText => text.copyText(start, end);

  /// One box per line, in page points.
  late final List<Rect> rects = text.rectsFor(start, end);
}

/// A text mark picked with a click of the Text tool.
typedef SelectedMark = ({PageSlot slot, TextMarkElement mark});

enum _Granularity { character, word, line }

/// The Text tool: click and drag selects PDF text, a double click a word, a
/// triple click a line. A click on a link follows it.
class TextSelectionController extends ChangeNotifier implements ViewportInput {
  new({
    required this.notebook,
    required this.texts,
    required this.links,
    required this.onMessage,
    required this.onLink,
  }) {
    notebook.addListener(_onNotebookChanged);
  }

  final OpenNotebook notebook;
  final PdfTextCache texts;
  final PdfLinkCache links;

  /// Tells the user something (e.g. "this page has no text").
  final void Function(String message) onMessage;

  /// Follows a link of the PDF shown on [slot].
  final void Function(PageSlot slot, PdfBackground source, PdfLinkTarget link)
  onLink;

  final selection = ValueNotifier<PinTextSelection?>(null);

  /// The mark picked with a click; never set together with [selection].
  final selectedMark = ValueNotifier<SelectedMark?>(null);

  void clear() {
    selection.value = null;
    selectedMark.value = null;
  }

  /// Picks [mark] (e.g. again after changing its style).
  void selectMark(PageSlot slot, TextMarkElement mark) {
    selection.value = null;
    selectedMark.value = (slot: slot, mark: mark);
  }

  /// A selection is drawn where its page was: drop it when pages move.
  int? _layoutVersion;
  void _onNotebookChanged() {
    if (notebook.layoutVersion != _layoutVersion) {
      clear();
      return;
    }
    // A picked mark that was erased, undone or replaced is no longer picked.
    final picked = selectedMark.value;
    if (picked != null &&
        !(notebook
                .loadedPage(picked.slot.pageId)
                ?.elements
                .any((e) => identical(e, picked.mark)) ??
            false)) {
      selectedMark.value = null;
    }
  }

  /// Pixels the pointer may move and still count as a click.
  static const clickSlop = 4.0;
  static const multiClickTime = Duration(milliseconds: 500);

  // Click counting.
  var _clicks = 0;
  Duration? _lastDownTime;
  Offset? _lastDownPosition;

  // Current gesture. [_gesture] counts gestures, so text that arrives late
  // is applied only to the gesture that asked for it.
  var _gesture = 0;
  var _ended = false;
  var _active = false;
  PageSlot? _slot;
  PdfBackground? _source;
  PageText? _text;
  Offset _downPoint = Offset.zero;
  Offset _lastPoint = Offset.zero;
  Offset _downPosition = Offset.zero;
  var _moved = false;
  var _granularity = _Granularity.character;
  var _anchor = (0, 0);

  @override
  Set<PointerDeviceKind>? get scrollDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.trackpad,
  };

  @override
  bool accepts(PointerDownEvent event) => switch (event.kind) {
    PointerDeviceKind.stylus => true,
    PointerDeviceKind.mouse => event.buttons == kPrimaryMouseButton,
    _ => false,
  };

  @override
  void pointerDown(PointerDownEvent event, PageHit hit, double scale) {
    final last = _lastDownTime, lastPosition = _lastDownPosition;
    final repeated =
        last != null &&
        lastPosition != null &&
        event.timeStamp - last < multiClickTime &&
        (event.position - lastPosition).distance < clickSlop * 2;
    _clicks = repeated ? _clicks % 3 + 1 : 1;
    _lastDownTime = event.timeStamp;
    _lastDownPosition = event.position;

    _active = true;
    _ended = false;
    _pageLoading = false;
    _gesture++;
    _moved = false;
    _slot = hit.slot;
    _text = null;
    _downPoint = _lastPoint = hit.point;
    _downPosition = event.position;
    _granularity = switch (_clicks) {
      2 => _Granularity.word,
      3 => _Granularity.line,
      _ => _Granularity.character,
    };
    // A new click always drops a picked mark (a double click on a mark
    // selects its word instead); only a first click drops selected text.
    if (_clicks == 1) {
      clear();
    } else {
      selectedMark.value = null;
    }

    _source = null;
    final page = notebook.loadedPage(hit.slot.pageId);
    if (page != null) {
      _startOn(page, hit.slot);
    } else {
      // Just opened or scrolled to: the page is still loading.
      _pageLoading = true;
      final gesture = _gesture;
      notebook.page(hit.slot.pageId).then((page) {
        if (gesture != _gesture) return;
        _pageLoading = false;
        _startOn(page, hit.slot);
        if (!_ended) return;
        if (!_moved && _clicks == 1) {
          _click(hit.slot); // released before the page was there
        } else if (_text == null) {
          _reportNoText();
        }
      }).ignore();
    }
  }

  var _pageLoading = false;

  void _startOn(PageData page, PageSlot slot) {
    final background = page.background;
    _source = background is PdfBackground ? background : null;
    final source = _source;
    if (source == null) return;
    final size = notebook.pageSize(slot.pageId);
    links.of(source.asset, source.page, size).ignore(); // for the click
    final text = texts.peek(source.asset, source.page, size);
    if (text != null) {
      _begin(text);
    } else {
      final gesture = _gesture;
      unawaited(
        texts.of(source.asset, source.page, size).then((text) {
          if (gesture != _gesture) return;
          _begin(text);
          if (_ended) _reportNoText();
        }),
      );
    }
  }

  void _begin(PageText text) {
    _text = text;
    if (text.isEmpty) return;
    _anchor = _range(text, text.caretAt(_downPoint));
    if (_granularity != _Granularity.character || _moved) _update();
  }

  (int, int) _range(PageText text, int caret) => switch (_granularity) {
    _Granularity.character => (caret, caret),
    _Granularity.word => text.wordAt(caret),
    _Granularity.line => text.lineRangeAt(caret),
  };

  void _update() {
    final text = _text, slot = _slot, source = _source;
    if (text == null || text.isEmpty || slot == null || source == null) return;
    final (start, end) = _range(text, text.caretAt(_lastPoint));
    final from = start < _anchor.$1 ? start : _anchor.$1;
    final to = end > _anchor.$2 ? end : _anchor.$2;
    _layoutVersion = notebook.layoutVersion;
    selection.value = from >= to
        ? null
        : PinTextSelection(
            slot: slot,
            source: source,
            text: text,
            start: from,
            end: to,
          );
  }

  @override
  void pointerMove(PointerMoveEvent event, Offset pagePoint, double scale) {
    if (!_active) return;
    _lastPoint = pagePoint;
    if ((event.position - _downPosition).distance > clickSlop) _moved = true;
    if (_moved || _granularity != _Granularity.character) _update();
  }

  @override
  void pointerUp(PointerEvent event) {
    if (!_active) return;
    _active = false;
    _ended = true;
    if (event is PointerCancelEvent) {
      _gesture++; // ignore text that arrives later
      clear();
      return;
    }
    final slot = _slot, source = _source;
    if (!_moved && _clicks == 1 && slot != null) {
      if (!_pageLoading) _click(slot);
      return;
    }
    if (!_pageLoading && (_text != null || source == null)) _reportNoText();
  }

  Future<void> _followLinkAt(
    PageSlot slot,
    PdfBackground source,
    Offset point,
  ) async {
    final size = notebook.pageSize(slot.pageId);
    final gesture = _gesture;
    final pageLinks =
        links.peek(source.asset, source.page, size) ??
        await links.of(source.asset, source.page, size);
    // A newer gesture (e.g. a double click) replaces this click.
    if (gesture != _gesture) return;
    final link = pageLinks.at(point);
    if (link != null) onLink(slot, source, link.target);
  }

  /// A single click: picks the mark under it, or follows a link.
  void _click(PageSlot slot) {
    final mark = _markAt(slot, _downPoint);
    final source = _source;
    if (mark != null) {
      _layoutVersion = notebook.layoutVersion;
      selectMark(slot, mark);
    } else if (source != null) {
      unawaited(_followLinkAt(slot, source, _downPoint));
    }
  }

  /// The topmost text mark under [point].
  TextMarkElement? _markAt(PageSlot slot, Offset point) {
    final elements = notebook.loadedPage(slot.pageId)?.elements ?? const [];
    for (final element in elements.reversed) {
      if (element is TextMarkElement && element.hits(point, slack: 1)) {
        return element;
      }
    }
    return null;
  }

  /// After a drag that selected nothing, says why.
  void _reportNoText() {
    if (!_moved || selection.value != null) return;
    final text = _text;
    if (_source == null) {
      onMessage('There is no text to select on this page.');
    } else if (identical(text, PageText.unreadable)) {
      onMessage(
        'The text of this page cannot be read. '
        'Reopen the notebook to try again.',
      );
    } else if (text != null && text.isEmpty) {
      onMessage('This page has no text (it is an image).');
    }
  }

  /// The mouse cursor over [point] of [slot]: a hand over links, an I-beam
  /// over text.
  MouseCursor cursorAt(PageSlot slot, Offset point) {
    final source = notebook.loadedPage(slot.pageId)?.background;
    if (source is! PdfBackground) return MouseCursor.defer;
    final size = notebook.pageSize(slot.pageId);
    final pageLinks = links.peek(source.asset, source.page, size);
    if (pageLinks == null) {
      links.of(source.asset, source.page, size).ignore();
    } else if (pageLinks.at(point) != null) {
      return SystemMouseCursors.click;
    }
    return SystemMouseCursors.text;
  }

  @override
  void dispose() {
    notebook.removeListener(_onNotebookChanged);
    selection.dispose();
    selectedMark.dispose();
    super.dispose();
  }
}
