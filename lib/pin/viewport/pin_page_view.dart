import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/viewport/pdf/pdf_page_layer.dart';
import 'package:saber/pin/viewport/pdf/tile_cache.dart';
import 'package:saber/pin/viewport/pin_viewport.dart';

/// Draws one page of a notebook: paper, PDF background, conflict tint.
/// Loads the page if needed and redraws when it changes.
///
/// Strokes, images and text are added in the next viewport phases.
class PinPageView extends StatefulWidget {
  const new({
    super.key,
    required this.notebook,
    required this.info,
    required this.tiles,
  });

  final OpenNotebook notebook;
  final PageViewInfo info;
  final TileCache tiles;

  /// Yellow veil on pages created by a sync conflict (not in exports).
  static const conflictTint = Color(0x40FFD600);

  @override
  State<PinPageView> createState() => _PinPageViewState();
}

class _PinPageViewState extends State<PinPageView> {
  Object? _error;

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

  static Color _paperColor(PageData? page) => switch (page?.background) {
    PatternBackground(color: final int color) => Color(color),
    _ => Colors.white,
  };
}
