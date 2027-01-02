import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/sidebar/outline_index.dart';
import 'package:ping_notes/pin/sidebar/outline_panel.dart';
import 'package:ping_notes/pin/sidebar/page_commands.dart';
import 'package:ping_notes/pin/sidebar/pages_panel.dart';
import 'package:ping_notes/pin/viewport/pdf/tile_cache.dart';

/// Beside the pages: the outline or the page thumbnails. A view on
/// [notebook], like the pages.
class NotebookSidebar extends StatefulWidget {
  const new({
    super.key,
    required this.notebook,
    required this.index,
    required this.tiles,
    required this.assetPath,
    required this.place,
    required this.onOpen,
    required this.onMessage,
    required this.keepingPlace,
    required this.onAttach,
  });

  final OpenNotebook notebook;
  final OutlineIndex index;
  final TileCache tiles;
  final String Function(String asset) assetPath;

  /// What is being looked at: the page and the height at the top of the
  /// view.
  final ValueListenable<NotebookPlace?> place;

  final void Function(NotebookPlace place) onOpen;
  final void Function(String message) onMessage;

  /// Runs a change that moves or removes pages, without the page being
  /// looked at jumping away.
  final Future<void> Function(Future<void> Function() change) keepingPlace;

  /// Fastens a new sheet beside a page and shows it.
  final void Function(String pageId, SheetSide side) onAttach;

  @override
  State<NotebookSidebar> createState() => _NotebookSidebarState();
}

class _NotebookSidebarState extends State<NotebookSidebar> {
  var _pages = stows.pinSidebarPages.value;

  void _show({required bool pages}) {
    setState(() => _pages = pages);
    stows.pinSidebarPages.value = pages;
  }

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _tab(context, 'Outline', selected: !_pages, pages: false),
            _tab(context, 'Pages', selected: _pages, pages: true),
          ],
        ),
        const Divider(height: 1),
        Expanded(
          child: IndexedStack(
            index: _pages ? 1 : 0,
            sizing: StackFit.expand,
            children: [
              // Kept while hidden, with what is collapsed in it.
              OutlinePanel(
                notebook: widget.notebook,
                index: widget.index,
                place: widget.place,
                onOpen: widget.onOpen,
              ),
              // Thumbnails cost: only while shown.
              if (_pages)
                PagesPanel(
                  notebook: widget.notebook,
                  tiles: widget.tiles,
                  assetPath: widget.assetPath,
                  place: widget.place,
                  onOpen: widget.onOpen,
                  onMessage: widget.onMessage,
                  keepingPlace: widget.keepingPlace,
                  onAttach: widget.onAttach,
                )
              else
                const SizedBox.shrink(),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _tab(
    BuildContext context,
    String label, {
    required bool selected,
    required bool pages,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Expanded(
      child: InkWell(
        onTap: () => _show(pages: pages),
        child: Container(
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                width: 2,
                color: selected ? colors.primary : Colors.transparent,
              ),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? colors.primary : colors.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : null,
            ),
          ),
        ),
      ),
    );
  }
}
