import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/editor/markdown_editing.dart';
import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/elements/ink_element.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_view.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/placed_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_render.dart';
import 'package:ping_notes/pin/merge/conflict_bar.dart';
import 'package:ping_notes/pin/merge/page_marks.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/paper/paper.dart';
import 'package:ping_notes/pin/paper/text_grid.dart';
import 'package:ping_notes/pin/sheets/post_it.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/pdf/pdf_page_layer.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_cache.dart';
import 'package:ping_notes/pin/viewport/pin_viewport.dart';

/// Draws one page of a notebook: paper, PDF background, images, text, ink
/// and the conflict tint. Loads the page if needed and redraws when it
/// changes.
class PinPageView extends StatefulWidget {
  const new({
    super.key,
    required this.notebook,
    required this.info,
    required this.tiles,
    required this.assetPath,
    this.hidden,
    this.markdown,
    this.writingGuides,
    this.only,
    this.marks,
  });

  /// What two devices changed, to color it.
  final MarkSource? marks;

  /// Draws only these elements, without paper: they are being moved.
  final Set<String>? only;

  /// True while the Write tool is on: the page shows its text margins.
  final ValueListenable<bool>? writingGuides;

  /// Writing Markdown: the element being written shows its editor.
  final MarkdownEditing? markdown;

  /// Elements not to draw (e.g. touched by the eraser during a pass).
  final ValueListenable<Set<String>>? hidden;

  final OpenNotebook notebook;
  final PageViewInfo info;
  final TileCache tiles;

  /// Maps an asset name to its file on disk.
  final String Function(String asset) assetPath;

  @override
  State<PinPageView> createState() => _PinPageViewState();
}

class _PinPageViewState extends State<PinPageView> {
  Object? _error;
  final _pencilShader = InkPainter.tryCreatePencilShader();

  @override
  void dispose() {
    // This page left the view: its texts' hit maps are not needed.
    final page = widget.notebook.loadedPage(widget.info.pageId);
    widget.markdown?.forgetHitMaps([
      for (final e in page?.elements ?? const <PinElement>[])
        if (e is MarkdownElement) e.id,
    ]);
    widget.markdown?.removeListener(_onMarkdownChanged);
    widget.writingGuides?.removeListener(_onGuidesChanged);
    widget.marks?.removeListener(_onMarksChanged);
    _pencilShader?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    widget.markdown?.addListener(_onMarkdownChanged);
    widget.writingGuides?.addListener(_onGuidesChanged);
    widget.marks?.addListener(_onMarksChanged);
    _load();
  }

  void _onGuidesChanged() => setState(() {});
  void _onMarksChanged() => setState(() {});

  /// Rebuild only when this page's text is (or was) being written.
  String? _editedHere;
  void _onMarkdownChanged() {
    final markdown = widget.markdown;
    final page = widget.notebook.loadedPage(widget.info.pageId);
    String? editing;
    for (final element in page?.elements ?? const <PinElement>[]) {
      if (markdown != null &&
          markdown.isEditing(widget.info.pageId, element.id)) {
        editing = element.id;
      }
    }
    if (editing != null || _editedHere != null) setState(() {});
    _editedHere = editing;
  }

  @override
  void didUpdateWidget(PinPageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.writingGuides != widget.writingGuides) {
      oldWidget.writingGuides?.removeListener(_onGuidesChanged);
      widget.writingGuides?.addListener(_onGuidesChanged);
    }
    if (oldWidget.marks != widget.marks) {
      oldWidget.marks?.removeListener(_onMarksChanged);
      widget.marks?.addListener(_onMarksChanged);
    }
    if (oldWidget.markdown != widget.markdown) {
      oldWidget.markdown?.removeListener(_onMarkdownChanged);
      widget.markdown?.addListener(_onMarkdownChanged);
    }
    if (oldWidget.info.pageId != widget.info.pageId ||
        oldWidget.notebook != widget.notebook) {
      _error = null;
      _load();
    }
  }

  void _load() {
    final pageId = widget.info.pageId;
    if (widget.notebook.loadedPage(pageId) != null) return;
    widget.notebook
        .page(pageId)
        .then<void>(
          (_) {},
          onError: (Object e) {
            if (mounted && widget.info.pageId == pageId) {
              setState(() => _error = e);
            }
          },
        );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PageData?>(
      valueListenable: widget.notebook.watchPage(widget.info.pageId),
      builder: (context, page, _) {
        if (widget.only != null) {
          return Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: page == null ? const [] : _elements(page, const {}),
          );
        }
        final postIt = widget.info.slot.postIt;
        return DecoratedBox(
          decoration: BoxDecoration(
            color: _paperColor(page).withValues(alpha: postIt?.opacity),
            boxShadow: [
              // It would show through transparent paper.
              if (postIt == null || postIt.opacity == 1)
                const BoxShadow(
                  color: Color(0x33000000),
                  blurRadius: 6,
                  offset: Offset(0, 2),
                ),
            ],
          ),
          child: ClipRect(
            // Ink that goes past the edge of a sheet or a post-it must not
            // cover the page beside or below it.
            clipBehavior: widget.info.slot.isAttached
                ? Clip.hardEdge
                : Clip.none,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (page?.background case final PdfBackground pdf)
                  PdfPageLayer(
                    asset: pdf.asset,
                    page: pdf.page,
                    pageSize: page!.size,
                    scale: widget.info.scale,
                    visible: widget.info.visible,
                    cache: widget.tiles,
                  ),
                if (PaperPainter.of(
                      page?.background,
                      page: page?.size ?? const PageSize(1, 1),
                      settings: widget.notebook.outline.settings,
                      opacity: postIt?.opacity ?? 1,
                      stick: widget.notebook.stickOf(widget.info.pageId),
                    )
                    case final paper?)
                  // Apart from the ink: writing does not draw it again.
                  RepaintBoundary(child: CustomPaint(painter: paper)),
                if (postIt != null) _stickySide(postIt, page),
                if (page != null)
                  if (widget.hidden case final hidden?)
                    ValueListenableBuilder(
                      valueListenable: hidden,
                      builder: (context, hiddenIds, _) => Stack(
                        fit: StackFit.expand,
                        children: _elements(page, hiddenIds),
                      ),
                    )
                  else
                    ..._elements(page, const {}),
                if (_error != null)
                  Center(
                    child: Icon(
                      Icons.broken_image_outlined,
                      color: Colors.black26,
                      size: 48 * widget.info.scale.clamp(0.3, 3),
                    ),
                  ),
                if (_marks?.page ?? false)
                  ColoredBox(color: doubtColor.withValues(alpha: 0.2)),
              ],
            ),
          ),
        );
      },
    );
  }

  // The stroke list handed to InkPainter, rebuilt only when the page or the
  // hidden set changes, so scrolling does not repaint the ink.
  PageData? _strokesPage;
  Set<String>? _strokesHidden;
  List<StrokeElement> _strokes = const [];

  bool _shows(PinElement element, Set<String> hiddenIds) =>
      !hiddenIds.contains(element.id) &&
      (widget.only?.contains(element.id) ?? true);

  List<StrokeElement> _strokesOf(PageData page, Set<String> hiddenIds) {
    if (!identical(page, _strokesPage) ||
        !identical(hiddenIds, _strokesHidden)) {
      _strokesPage = page;
      _strokesHidden = hiddenIds;
      _strokes = [
        for (final element in page.elements)
          if (element is InkElement && _shows(element, hiddenIds))
            ...element.inkStrokes,
      ];
    }
    return _strokes;
  }

  /// [image] decoded about as big as it is drawn, in steps of two: a page of
  /// photos, or their thumbnails, must not fill the memory.
  ImageProvider _sized(FileImage image, double width) {
    final pixels = width * MediaQuery.devicePixelRatioOf(context);
    for (var step = 128; step <= 2048; step *= 2) {
      if (pixels <= step) {
        return ResizeImage(image, width: step, policy: ResizeImagePolicy.fit);
      }
    }
    return image;
  }

  List<Widget> _elements(PageData page, Set<String> hiddenIds) {
    final toScreen = widget.info.scale;
    Rect onScreen(PinRect r) => Rect.fromLTWH(
      r.x * toScreen,
      r.y * toScreen,
      r.width * toScreen,
      (r.height ?? 0) * toScreen,
    );
    var hasInk = false;
    final widgets = <Widget>[];
    for (final element in page.elements) {
      if (!_shows(element, hiddenIds)) continue;
      switch (element) {
        case InkElement():
          hasInk = true;
        case ImageElement(:final asset, :final rect):
          final file = File(widget.assetPath(asset));
          widgets.add(
            Positioned.fromRect(
              rect: onScreen(rect),
              child: asset.toLowerCase().endsWith('.svg')
                  ? SvgPicture.file(file, fit: BoxFit.fill)
                  : Image(
                      image: _sized(FileImage(file), rect.width * toScreen),
                      // Zooming asks for another size: no blink meanwhile.
                      gaplessPlayback: true,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.medium,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
            ),
          );
        case final MarkdownElement markdown:
          widgets.add(_markdown(markdown, page, toScreen));
          if (markdown.rect case final rect?
              when widget.markdown?.isEditing(page.id, markdown.id) ?? false) {
            // The bar to move it (its right edge widens it).
            widgets.add(
              Positioned(
                left: rect.x * toScreen,
                top: (rect.y - MarkdownEditing.frameBar) * toScreen,
                width: rect.width * toScreen,
                height: (MarkdownEditing.frameBar - 1) * toScreen,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: MdTypography.accent.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(3 * toScreen),
                      ),
                    ),
                    child: Center(
                      child: Icon(
                        Icons.drag_handle,
                        size: 8 * toScreen,
                        color: MdTypography.accent,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }
        default:
          break; // Unknown or not yet drawn element types.
      }
    }
    return [
      if (widget.writingGuides?.value ?? false)
        IgnorePointer(
          child: CustomPaint(
            size: Size.infinite,
            painter: _MarginGuidesPainter(page.size, _gridOf(page)),
          ),
        ),
      ...widgets,
      if (hasInk)
        CustomPaint(
          painter: InkPainter(
            strokes: _strokesOf(page, hiddenIds),
            pageWidth: page.size.width,
            scale: widget.info.scale,
            pencilShader: _pencilShader,
          ),
        ),
      ..._elementMarks(page, toScreen),
    ];
  }

  PageMarks? get _marks => widget.marks?.of(widget.info.pageId);

  static BoxDecoration _markBox(MarkKind kind) => BoxDecoration(
    color: markColor(kind).withValues(alpha: kind == .doubt ? 0.28 : 0.12),
    border: Border.all(color: markColor(kind)),
    borderRadius: BorderRadius.circular(2),
  );

  /// Around the strokes, images… marked. A text has its own.
  Iterable<Widget> _elementMarks(PageData page, double toScreen) sync* {
    final marks = _marks?.elements;
    if (marks == null || marks.isEmpty || widget.only != null) return;
    for (final element in page.elements) {
      final kind = marks[element.id];
      if (kind == null) continue;
      if (element case final PlacedElement placed
          when element is! MarkdownElement) {
        final box = placed.boundsWith(0).inflate(4);
        yield Positioned.fromRect(
          rect: Rect.fromLTRB(
            box.left * toScreen,
            box.top * toScreen,
            box.right * toScreen,
            box.bottom * toScreen,
          ),
          child: IgnorePointer(child: DecoratedBox(decoration: _markBox(kind))),
        );
      }
    }
  }

  TextGrid get _grid => TextGrid.of(widget.notebook.outline.settings);
  PageGrid _gridOf(PageData page) => PageGrid.of(
    page.size,
    page.background,
    _grid,
    stick: widget.notebook.stickOf(page.id),
  );

  /// A Markdown element, formatted. `flow` text fills the page inside the
  /// margins (what does not fit is cut until pagination arrives); a `free`
  /// block sits at its rect, as tall as its content. Laid out in points and
  /// scaled as a whole: zooming does not lay the text out again.
  Widget _markdown(MarkdownElement element, PageData page, double toScreen) {
    final document = markdownDocumentOf(element);
    final markdown = widget.markdown;
    final editing = markdown != null && markdown.isEditing(page.id, element.id);
    // Remember that this page shows the editor (even if it started before
    // this view existed): when writing moves elsewhere it must rebuild, or
    // the editor would be in two places at once.
    if (editing) _editedHere = element.id;
    final scaleOfText = _grid.scaleOf(element);
    final Rect area;
    // The letters stand low in their squares: the tail of a "g" on the last
    // line of a block is past its height. Flow text ends with the page.
    var below = 0.0;
    double? height;
    if (element.layout == MarkdownLayout.free && element.rect != null) {
      final rect = element.rect!;
      area = Rect.fromLTWH(rect.x, rect.y, rect.width, 0);
      height = rect.height;
      below = _grid.metricsOf(element).mostDrop * scaleOfText * toScreen;
    } else {
      final text = _gridOf(page).text;
      area = Rect.fromLTWH(text.left, text.top, text.width, 0);
      // What is past the bottom margin (e.g. after the text of the notebook
      // was made bigger) is still seen, down to the edge.
      height = page.size.height - text.top;
    }
    return Positioned(
      left: area.left * toScreen,
      top: area.top * toScreen,
      width: area.width * toScreen,
      height: height == null ? null : height * toScreen,
      child: IgnorePointer(
        // Writing and selecting repaint the text alone, not the ink and
        // the PDF of its page.
        child: RepaintBoundary(
          child: ClipRect(
            clipper: _RoomBelow(below),
            child: FittedBox(
              fit: BoxFit.fitWidth,
              alignment: Alignment.topLeft,
              child: Container(
                // Laid out at the default size and scaled: a bigger font makes
                // the same text proportionally bigger (headings, formulas…).
                width: area.width / scaleOfText,
                // A free block being written shows its frame.
                foregroundDecoration:
                    editing && element.layout == MarkdownLayout.free
                    ? BoxDecoration(
                        border: Border.all(
                          color: MdTypography.accent.withValues(alpha: 0.5),
                          width: 0.75,
                        ),
                      )
                    : switch (_marks?.elements[element.id]) {
                        final kind? when !editing => _markBox(kind),
                        _ => null,
                      },
                constraints: editing && element.layout == MarkdownLayout.free
                    ? const BoxConstraints(minHeight: 18)
                    : null,
                child: MarkdownView(
                  document: document,
                  metrics: _grid.metricsOf(element),
                  hitMap: markdown?.hitMapFor(element.id),
                  marks: [
                    for (final (:range, :kind)
                        in _marks?.lines[element.id] ?? const <LineMark>[])
                      (
                        range: range,
                        color: markColor(kind)
                            .withValues(alpha: kind == .doubt ? 0.42 : 0.16),
                      ),
                  ],
                  active: editing
                      ? (
                          range: markdown.activeRange,
                          editor: markdown.buildEditor(),
                        )
                      : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _stickySide(Attachment postIt, PageData? page) => Positioned.fromRect(
    rect: PostItStrip.stickyPart(
      widget.info.slot.rect.size * widget.info.scale,
      postIt.stick,
      width: PostItStrip.width * widget.info.scale,
    ),
    child: ColoredBox(color: stickyColorOf(postItColorOf(page))),
  );

  static Color _paperColor(PageData? page) => switch (page?.background) {
    PatternBackground(color: final int color) => Color(color),
    _ => Colors.white,
  };
}

/// Clips to the box and [room] more under it.
class _RoomBelow extends CustomClipper<Rect> {
  const new(this.room);

  final double room;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, 0, size.width, size.height + room);

  @override
  bool shouldReclip(_RoomBelow old) => old.room != room;
}

/// The text margins of a page (Write tool), as thin blue lines.
class _MarginGuidesPainter extends CustomPainter {
  new(this.page, this.grid);

  final PageSize page;
  final PageGrid grid;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / page.width;
    final area = grid.text;
    final paint = Paint()
      ..color = MdTypography.accent.withValues(alpha: 0.45)
      ..strokeWidth = 1;
    final left = area.left * scale, right = area.right * scale;
    final top = area.top * scale, bottom = area.bottom * scale;
    canvas
      ..drawLine(Offset(left, 0), Offset(left, size.height), paint)
      ..drawLine(Offset(right, 0), Offset(right, size.height), paint)
      ..drawLine(
        Offset(0, top),
        Offset(size.width, top),
        paint..color = paint.color.withValues(alpha: 0.25),
      )
      ..drawLine(Offset(0, bottom), Offset(size.width, bottom), paint);
    // The writing area, lightly tinted.
    canvas.drawRect(
      Rect.fromLTRB(left, top, right, bottom),
      Paint()..color = MdTypography.accent.withValues(alpha: 0.03),
    );
  }

  @override
  bool shouldRepaint(_MarginGuidesPainter old) =>
      old.page != page || old.grid != grid;
}
