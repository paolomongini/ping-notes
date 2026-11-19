import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/editor/markdown_editing.dart';
import 'package:saber/pin/elements/image/image_element.dart';
import 'package:saber/pin/elements/ink_element.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/markdown/md_view.dart';
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/elements/stroke/stroke_element.dart';
import 'package:saber/pin/elements/stroke/stroke_render.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/viewport/pdf/pdf_page_layer.dart';
import 'package:saber/pin/viewport/pdf/tile_cache.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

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
  });

  /// Writing Markdown: the element being written shows its editor.
  final MarkdownEditing? markdown;

  /// Elements not to draw (e.g. touched by the eraser during a pass).
  final ValueListenable<Set<String>>? hidden;

  final OpenNotebook notebook;
  final PageViewInfo info;
  final TileCache tiles;

  /// Maps an asset name to its file on disk.
  final String Function(String asset) assetPath;

  /// Yellow veil on pages created by a sync conflict (not in exports).
  static const conflictTint = Color(0x40FFD600);

  @override
  State<PinPageView> createState() => _PinPageViewState();
}

class _PinPageViewState extends State<PinPageView> {
  Object? _error;
  final _pencilShader = InkPainter.tryCreatePencilShader();

  @override
  void dispose() {
    widget.markdown?.removeListener(_onMarkdownChanged);
    _pencilShader?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    widget.markdown?.addListener(_onMarkdownChanged);
    _load();
  }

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
        final conflict = widget.notebook.outline.conflicts.contains(
          widget.info.pageId,
        );
        return DecoratedBox(
          decoration: BoxDecoration(
            color: _paperColor(page),
            boxShadow: const [
              BoxShadow(
                color: Color(0x33000000),
                blurRadius: 6,
                offset: Offset(0, 2),
              ),
            ],
          ),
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
              if (conflict) const ColoredBox(color: PinPageView.conflictTint),
            ],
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

  List<StrokeElement> _strokesOf(PageData page, Set<String> hiddenIds) {
    if (!identical(page, _strokesPage) ||
        !identical(hiddenIds, _strokesHidden)) {
      _strokesPage = page;
      _strokesHidden = hiddenIds;
      _strokes = [
        for (final element in page.elements)
          if (element is InkElement && !hiddenIds.contains(element.id))
            ...element.inkStrokes,
      ];
    }
    return _strokes;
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
      if (hiddenIds.contains(element.id)) continue;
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
                  : Image.file(
                      file,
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
    ];
  }

  /// A Markdown element, formatted. `flow` text fills the page inside the
  /// margins (what does not fit is cut until pagination arrives); a `free`
  /// block sits at its rect, as tall as its content. Laid out in points and
  /// scaled as a whole: zooming does not lay the text out again.
  Widget _markdown(MarkdownElement element, PageData page, double toScreen) {
    final document = markdownDocumentOf(element);
    final markdown = widget.markdown;
    final editing = markdown != null && markdown.isEditing(page.id, element.id);
    const margin = MdTypography.pageMargin;
    final Rect area;
    double? height;
    if (element.layout == MarkdownLayout.free && element.rect != null) {
      final rect = element.rect!;
      area = Rect.fromLTWH(rect.x, rect.y, rect.width, 0);
      height = rect.height;
    } else {
      area = Rect.fromLTWH(margin, margin, page.size.width - 2 * margin, 0);
      height = page.size.height - 2 * margin;
    }
    return Positioned(
      left: area.left * toScreen,
      top: area.top * toScreen,
      width: area.width * toScreen,
      height: height == null ? null : height * toScreen,
      child: IgnorePointer(
        child: ClipRect(
          child: FittedBox(
            fit: BoxFit.fitWidth,
            alignment: Alignment.topLeft,
            child: Container(
              width: area.width,
              // A free block being written shows its frame.
              decoration: editing && element.layout == MarkdownLayout.free
                  ? BoxDecoration(
                      border: Border.all(
                        color: MdTypography.accent.withValues(alpha: 0.5),
                        width: 0.75,
                      ),
                    )
                  : null,
              constraints: editing && element.layout == MarkdownLayout.free
                  ? const BoxConstraints(minHeight: 18)
                  : null,
              child: MarkdownView(
                document: document,
                hitMap: markdown?.hitMapFor(element.id),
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
    );
  }

  static Color _paperColor(PageData? page) => switch (page?.background) {
    PatternBackground(color: final int color) => Color(color),
    _ => Colors.white,
  };
}
