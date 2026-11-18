import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/elements/image/image_element.dart';
import 'package:saber/pin/elements/ink_element.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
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
  });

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
    _pencilShader?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PinPageView oldWidget) {
    super.didUpdateWidget(oldWidget);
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
        case MarkdownElement(:final source, :final layout, :final rect):
          // Provisional: plain text until the Markdown renderer arrives.
          const margin = 48.0;
          final area = layout == MarkdownLayout.free && rect != null
              ? onScreen(rect)
              : Rect.fromLTWH(
                  margin * toScreen,
                  margin * toScreen,
                  (page.size.width - 2 * margin) * toScreen,
                  (page.size.height - 2 * margin) * toScreen,
                );
          widgets.add(
            Positioned(
              left: area.left,
              top: area.top,
              width: area.width,
              child: IgnorePointer(
                child: Text(
                  source,
                  style: TextStyle(
                    color: Colors.black87,
                    fontSize: 12 * toScreen,
                    height: 1.4,
                  ),
                ),
              ),
            ),
          );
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

  static Color _paperColor(PageData? page) => switch (page?.background) {
    PatternBackground(color: final int color) => Color(color),
    _ => Colors.white,
  };
}
