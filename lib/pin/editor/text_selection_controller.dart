import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/text/page_text.dart';
import 'package:saber/pin/text/pdf_links.dart';
import 'package:saber/pin/text/pdf_text_cache.dart';
import 'package:saber/pin/viewport/page_layout.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

/// Selected PDF text on one page. Not saved and not undoable: it belongs to
/// the view.
final class PdfTextSelection {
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

  final selection = ValueNotifier<PdfTextSelection?>(null);

  void clear() => selection.value = null;

  /// A selection is drawn where its page was: drop it when pages move.
  int? _layoutVersion;
  void _onNotebookChanged() {
    if (notebook.layoutVersion != _layoutVersion) clear();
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
    if (_clicks == 1) clear();

    final background = notebook.loadedPage(hit.slot.pageId)?.background;
    _source = background is PdfBackground ? background : null;
    final source = _source;
    if (source == null) return;
    final size = notebook.pageSize(hit.slot.pageId);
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
        : PdfTextSelection(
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
    if (!_moved && _clicks == 1) {
      if (slot != null && source != null) {
        unawaited(_followLinkAt(slot, source, _downPoint));
      }
      return;
    }
    if (_text != null || source == null) _reportNoText();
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

  /// After a drag that selected nothing, says why.
  void _reportNoText() {
    if (!_moved || selection.value != null) return;
    final text = _text;
    if (_source == null) {
      onMessage('Su questa pagina non c\'è testo da selezionare.');
    } else if (identical(text, PageText.unreadable)) {
      onMessage(
        'Non riesco a leggere il testo di questa pagina. '
        'Riapri il quaderno per riprovare.',
      );
    } else if (text != null && text.isEmpty) {
      onMessage('Questa pagina non contiene testo (è un\'immagine).');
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
    super.dispose();
  }
}
