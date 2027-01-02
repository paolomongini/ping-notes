import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/sheets/post_it.dart';
import 'package:ping_notes/pin/sheets/sheets_controller.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';

/// The strip a sheet hangs from: a tap opens or closes it. Closed, it says
/// how the sheet begins.
class SheetStripView extends StatefulWidget {
  const new({
    super.key,
    required this.notebook,
    required this.strip,
    required this.scale,
    required this.onTap,
    this.onMenu,
  });

  final OpenNotebook notebook;
  final SheetStrip strip;
  final double scale;
  final VoidCallback onTap;

  /// A right click or a long press.
  final void Function(Offset global)? onMenu;

  static const paper = Color(0xfffff3c4);
  static const edge = Color(0xffd9bd5e);

  @override
  State<SheetStripView> createState() => _SheetStripViewState();
}

class _SheetStripViewState extends State<SheetStripView> {
  static const _tape = Color(0xccf0d98a);
  static const _ink = Color(0xff5c4a12);

  @override
  void initState() {
    super.initState();
    // For its first line; one that cannot be read shows its error open.
    widget.notebook.page(widget.strip.pageId).ignore();
  }

  @override
  Widget build(BuildContext context) {
    final open = widget.strip.sheet != null;
    final onRight = widget.strip.side == SheetSide.right;
    final onMenu = widget.onMenu;
    return Tooltip(
      message: open ? 'Close the sheet' : 'Open the sheet',
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onSecondaryTapUp: onMenu == null
              ? null
              : (details) => onMenu(details.globalPosition),
          onLongPressStart: onMenu == null
              ? null
              : (details) => onMenu(details.globalPosition),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: open ? _tape : SheetStripView.paper,
              border: Border.all(color: SheetStripView.edge),
              borderRadius: open
                  ? null
                  : BorderRadius.horizontal(
                      left: Radius.circular(onRight ? 0 : 5),
                      right: Radius.circular(onRight ? 5 : 0),
                    ),
            ),
            child: ClipRect(
              child: Column(
                children: [
                  Flexible(
                    child: FittedBox(
                      child: Icon(
                        open == onRight
                            ? Icons.chevron_left
                            : Icons.chevron_right,
                        color: _ink,
                      ),
                    ),
                  ),
                  if (!open) Expanded(flex: 4, child: _title(onRight)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _title(bool onRight) => ValueListenableBuilder<PageData?>(
    valueListenable: widget.notebook.watchPage(widget.strip.pageId),
    builder: (context, page, _) {
      final title = page == null ? '' : firstLineOf(page);
      final size = 9 * widget.scale;
      if (title.isEmpty || size < 4) return const SizedBox.expand();
      return RotatedBox(
        quarterTurns: onRight ? 1 : 3,
        child: Center(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textScaler: TextScaler.noScaling,
            style: TextStyle(fontSize: size, height: 1.2, color: _ink),
          ),
        ),
      );
    },
  );
}

/// The first line of text on [page], without its Markdown marks.
String firstLineOf(PageData page) {
  for (final element in page.elements) {
    if (element is! MarkdownElement) continue;
    for (final line in element.source.split('\n')) {
      final text = line
          .replaceFirst(_blockMark, '')
          .replaceAll(_inlineMarks, '')
          .trim();
      if (text.isNotEmpty) return text;
    }
  }
  return '';
}

final _blockMark = RegExp(r'^\s*(#{1,6}\s|>\s?|[-*+]\s(\[.\]\s)?)');
final _inlineMarks = RegExp(r'\*\*|__|==|~~|`');

/// The corner that resizes an open sheet or a post-it by dragging. It follows
/// the pointer; letting go is one undo step.
class SheetCorner extends StatefulWidget {
  const new({
    super.key,
    required this.pageId,
    required this.onRight,
    required this.notebook,
    required this.sheets,
    required this.scaleOf,
  });

  final String pageId;

  /// Whether it is the bottom right corner, or the left one.
  final bool onRight;
  final OpenNotebook notebook;
  final SheetsController sheets;
  final double Function() scaleOf;

  @override
  State<SheetCorner> createState() => _SheetCornerState();
}

class _SheetCornerState extends State<SheetCorner> {
  PageSize? _start;
  Offset _moved = Offset.zero;

  String get _id => widget.pageId;

  @override
  void dispose() {
    // Gone in the middle of a drag (scrolled away, or undone): the sheet
    // must not stay at a size that was never saved.
    if (_start != null) scheduleMicrotask(widget.sheets.endResize);
    super.dispose();
  }

  void _update(DragUpdateDetails details) {
    final start = _start;
    if (start == null) return;
    _moved += details.delta / widget.scaleOf();
    final wider = widget.onRight ? _moved.dx : -_moved.dx;
    widget.sheets.resize(
      _id,
      allowedSheetSize(
        widget.notebook,
        _id,
        PageSize(start.width + wider, start.height + _moved.dy),
      ),
    );
  }

  void _end() {
    final size = widget.sheets.resizing[_id];
    _start = null;
    if (size != null &&
        size != widget.notebook.pageSize(_id) &&
        widget.notebook.loadedPage(_id) != null) {
      widget.notebook.updatePage(
        _id,
        (page) => page.copyWith(size: size),
        label: 'Resize sheet',
      );
      if (widget.notebook.outline.attachmentOf(_id)?.attachment.isPostIt ??
          false) {
        rememberPostItSize(size);
      }
    }
    widget.sheets.endResize();
  }

  @override
  Widget build(BuildContext context) {
    final onRight = widget.onRight;
    return MouseRegion(
      cursor: onRight
          ? SystemMouseCursors.resizeUpLeftDownRight
          : SystemMouseCursors.resizeUpRightDownLeft,
      child: Listener(
        // A cancelled drag ends like any other for the detector below.
        onPointerCancel: (_) {
          _start = null;
          widget.sheets.endResize();
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) {
            _start = widget.notebook.pageSize(_id);
            _moved = Offset.zero;
          },
          onPanUpdate: _update,
          onPanEnd: (_) => _end(),
          onPanCancel: () {
            _start = null;
            widget.sheets.endResize();
          },
          child: CustomPaint(painter: _CornerPainter(onRight: onRight)),
        ),
      ),
    );
  }
}

class _CornerPainter extends CustomPainter {
  const new({required this.onRight});

  final bool onRight;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0x88808080)
      ..strokeWidth = 1.5;
    for (final part in const [0.35, 0.65]) {
      final d = size.width * part;
      canvas.drawLine(
        Offset(onRight ? size.width - d : d, size.height - 2),
        Offset(onRight ? size.width - 2 : 2, size.height - d),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_CornerPainter old) => old.onRight != onRight;
}
