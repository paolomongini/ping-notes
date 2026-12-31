import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/pin/search/notebook_search.dart';
import 'package:saber/pin/search/text_matcher.dart';
import 'package:saber/pin/viewport/page_layout.dart';
import 'package:saber/pin/viewport/viewport_camera.dart';

/// The search options the user last chose (shared by Ctrl+F and the search
/// from Home).
SearchOptions savedSearchOptions() => SearchOptions(
  caseSensitive: stows.pinSearchCaseSensitive.value,
  wholeWord: stows.pinSearchWholeWord.value,
  regex: stows.pinSearchRegex.value,
);

void saveSearchOptions(SearchOptions options) {
  stows.pinSearchCaseSensitive.value = options.caseSensitive;
  stows.pinSearchWholeWord.value = options.wholeWord;
  stows.pinSearchRegex.value = options.regex;
}

/// The Aa / ab / .* toggles, as in VS Code.
class SearchOptionsRow extends StatelessWidget {
  const new({super.key, required this.options, required this.onChanged});

  final SearchOptions options;
  final ValueChanged<SearchOptions> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      SearchOptionToggle(
        label: 'Aa',
        tooltip: 'Maiuscole/minuscole e accenti',
        value: options.caseSensitive,
        onChanged: (v) => onChanged(options.copyWith(caseSensitive: v)),
      ),
      SearchOptionToggle(
        label: 'ab',
        tooltip: 'Parola intera',
        value: options.wholeWord,
        underline: true,
        onChanged: (v) => onChanged(options.copyWith(wholeWord: v)),
      ),
      SearchOptionToggle(
        label: '.*',
        tooltip: 'Espressione regolare',
        value: options.regex,
        onChanged: (v) => onChanged(options.copyWith(regex: v)),
      ),
    ],
  );
}

/// The search bar of a notebook (Ctrl+F), like VS Code's: query, "3 di 27",
/// Aa / ab / .* toggles (remembered), previous / next, close. Its options
/// are the search's, so a search started elsewhere (the preview beside the
/// search from Home) shows its own.
class NotebookSearchBar extends StatefulWidget {
  const new({
    super.key,
    required this.search,
    required this.onClose,
    required this.startPageId,
    this.focusNode,
  });

  final NotebookSearch search;
  final VoidCallback onClose;

  /// The page on screen, read first.
  final String? Function() startPageId;

  final FocusNode? focusNode;

  @override
  State<NotebookSearchBar> createState() => _NotebookSearchBarState();
}

class _NotebookSearchBarState extends State<NotebookSearchBar> {
  late final _controller = TextEditingController(text: widget.search.query);

  /// Options of a bar opened without a search: the remembered ones.
  late var _idleOptions = savedSearchOptions();

  @override
  void didUpdateWidget(NotebookSearchBar old) {
    super.didUpdateWidget(old);
    // A query set from outside (the preview follows the picked result).
    if (widget.search.query != _controller.text &&
        widget.search.query.isNotEmpty) {
      _controller.text = widget.search.query;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  SearchOptions get _options =>
      widget.search.query.isEmpty ? _idleOptions : widget.search.options;

  void _run([SearchOptions? options]) => widget.search.search(
    _controller.text,
    options ?? _options,
    startPageId: widget.startPageId(),
  );

  void _setOptions(SearchOptions options) {
    saveSearchOptions(options);
    setState(() => _idleOptions = options);
    _run(options);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: ListenableBuilder(
          listenable: widget.search,
          builder: (context, _) {
            final search = widget.search;
            final count = search.hits.length;
            final status = search.error != null
                ? 'Espressione non valida'
                : search.query.isEmpty
                ? ''
                : count == 0
                ? (search.running ? 'Cerco…' : 'Nessun risultato')
                : '${search.current + 1} di $count${search.running ? '…' : ''}';
            return Row(
              children: [
                Expanded(
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.enter): () =>
                          search.step(),
                      const SingleActivator(
                        LogicalKeyboardKey.enter,
                        shift: true,
                      ): () =>
                          search.step(back: true),
                      const SingleActivator(LogicalKeyboardKey.escape):
                          widget.onClose,
                    },
                    child: TextField(
                      controller: _controller,
                      focusNode: widget.focusNode,
                      autofocus: true,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Cerca nel quaderno',
                        prefixIcon: const Icon(Icons.search, size: 20),
                        border: const OutlineInputBorder(),
                        errorText: search.error == null ? null : '',
                        errorStyle: const TextStyle(height: 0, fontSize: 0),
                      ),
                      onChanged: (_) => _run(),
                    ),
                  ),
                ),
                SearchOptionsRow(options: _options, onChanged: _setOptions),
                SizedBox(
                  width: 120,
                  child: Text(
                    status,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: search.error != null ? colors.error : null,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Precedente (Maiusc+Invio)',
                  icon: const Icon(Icons.keyboard_arrow_up),
                  onPressed: count == 0 ? null : () => search.step(back: true),
                ),
                IconButton(
                  tooltip: 'Successivo (Invio)',
                  icon: const Icon(Icons.keyboard_arrow_down),
                  onPressed: count == 0 ? null : search.step,
                ),
                IconButton(
                  tooltip: 'Chiudi (Esc)',
                  icon: const Icon(Icons.close),
                  onPressed: widget.onClose,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class SearchOptionToggle extends StatelessWidget {
  const new({
    super.key,
    required this.label,
    required this.tooltip,
    required this.value,
    required this.onChanged,
    this.underline = false,
  });

  final String label;
  final String tooltip;
  final bool value;
  final bool underline;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Padding(
        padding: const EdgeInsets.only(left: 4),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => onChanged(!value),
          child: Container(
            width: 34,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: value ? colors.primaryContainer : null,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: value ? colors.primary : colors.outlineVariant,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                decoration: underline ? TextDecoration.underline : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Paints search results over the pages (orange; the current one stronger),
/// in screen coordinates. Only pages on screen are visited, so the cost per
/// frame does not grow with the number of results.
class SearchHighlightPainter extends CustomPainter {
  new({required this.search, required this.camera, required this.visibleSlots})
    : super(repaint: Listenable.merge([search, camera]));

  final NotebookSearch search;
  final ViewportCamera camera;

  /// The page slots intersecting [visible] (world coordinates).
  final List<PageSlot> Function(Rect visible) visibleSlots;

  static const _color = Color(0xffff9800);

  @override
  void paint(Canvas canvas, Size size) {
    if (search.query.isEmpty) return;
    final current = search.currentHit;
    final normal = Paint()..color = _color.withValues(alpha: 0.35);
    final strong = Paint()..color = _color.withValues(alpha: 0.7);
    final outline = Paint()
      ..color = _color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final slots = visibleSlots(camera.visibleWorld);
    for (final slot in slots) {
      canvas.save();
      if (slot.postIt == null) {
        // What is under a post-it is not seen.
        for (final note in slots) {
          if (note.index != slot.index || note.postIt?.opacity != 1) continue;
          canvas.clipRect(
            camera.rectToScreen(note.rect),
            clipOp: ClipOp.difference,
          );
        }
      }
      for (final hit in search.hitsOn(slot.pageId)) {
        for (final rect in hit.rects) {
          final screen = camera.rectToScreen(rect.shift(slot.rect.topLeft));
          if (identical(hit, current)) {
            canvas
              ..drawRect(screen, strong)
              ..drawRect(screen.inflate(1.5), outline);
          } else {
            canvas.drawRect(screen, normal);
          }
        }
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(SearchHighlightPainter old) =>
      old.search != search || old.camera != camera;
}
