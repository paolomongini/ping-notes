import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:saber/components/toolbar/color_bar.dart';
import 'package:saber/pin/editor/pin_tools.dart';
import 'package:saber/pin/editor/shapes.dart';
import 'package:saber/pin/elements/markdown/md_view.dart';
import 'package:saber/pin/elements/text_mark/text_mark_element.dart';
import 'package:saber/pin/images/image_sources.dart';
import 'package:saber/pin/model/edit_history.dart';
import 'package:saber/pin/sheets/post_it.dart';

/// Tools, color, size and undo/redo for a Pin notebook.
///
/// The colors are Saber's color bar (presets, pastels, pinned and recent
/// colors, color picker). With the Text tool it sets the color of
/// highlights or of underlines/strikes, two separate colors.
class PinToolbar extends StatelessWidget {
  const new({
    super.key,
    required this.tools,
    required this.history,
    required this.onUndo,
    required this.onRedo,
    required this.historyChanges,
    this.onColorPicked,
    this.onFontSizePicked,
    this.onInsert,
    this.onPaste,
    this.onInsertImage,
  });

  final PinToolState tools;
  final EditHistory history;
  final VoidCallback onUndo;
  final VoidCallback onRedo;

  /// Notifies when undo/redo availability may have changed.
  final Listenable historyChanges;

  /// Called after the user picks a color (e.g. to recolor a picked mark).
  final ValueChanged<Color>? onColorPicked;

  /// Inserts a ready-made Markdown block (`‸` marks the caret).
  final ValueChanged<String>? onInsert;

  /// Pastes objects, or an image from another app.
  final VoidCallback? onPaste;

  /// Lets the user pick images to put on the page.
  final ValueChanged<PinImageSource>? onInsertImage;

  /// The Insert menu of the Write tool: label, icon, snippet.
  static final insertables = <(String, IconData, String)>[
    for (final (type, name, icon, _) in MdCallouts.kinds)
      (name, icon, '> [!$type] ‸\n> '),
    ('Formula', Icons.functions, '\$\$\n‸\n\$\$'),
    ('Code', Icons.code, '```\n‸\n```'),
    ('Table', Icons.table_chart_outlined, '| ‸ |  |\n|---|---|\n|  |  |'),
    ('To-do list', Icons.checklist, '- [ ] ‸'),
  ];

  /// Called after the user picks a text size with the Write tool.
  final ValueChanged<double>? onFontSizePicked;

  /// Text sizes offered with the Write tool, in points.
  static const fontSizes = [
    8.0,
    9.0,
    10.0,
    11.0,
    12.0,
    14.0,
    16.0,
    18.0,
    20.0,
    24.0,
    28.0,
    36.0,
  ];

  static const height = 56.0;

  static const _toolIcons = <PinTool, (IconData, String)>{
    PinTool.ballpointPen: (Icons.create_outlined, 'Ballpoint pen'),
    PinTool.fountainPen: (Icons.edit, 'Fountain pen'),
    PinTool.highlighter: (Icons.highlight, 'Highlighter'),
    PinTool.pencil: (Icons.draw_outlined, 'Pencil'),
    PinTool.shapes: (Icons.category_outlined, 'Shapes'),
    PinTool.eraser: (Icons.auto_fix_normal, 'Eraser'),
    PinTool.lasso: (Icons.highlight_alt, 'Lasso: circle to select'),
    PinTool.text: (Icons.text_fields, 'Text: select and copy from the PDF'),
    PinTool.write: (Icons.edit_note, 'Write: Markdown text'),
    PinTool.postIt: (
      Icons.sticky_note_2_outlined,
      'Post-it: click where to put it',
    ),
    PinTool.hand: (Icons.pan_tool_outlined, 'Hand: move objects, scroll'),
  };

  static const _shapeIcons = <ShapeKind, (IconData, String)>{
    ShapeKind.freehand: (Icons.gesture, 'Freehand'),
    ShapeKind.line: (Icons.horizontal_rule, 'Line'),
    ShapeKind.arrow: (Icons.arrow_right_alt, 'Arrow'),
    ShapeKind.rectangle: (Icons.rectangle_outlined, 'Rectangle'),
    ShapeKind.circle: (Icons.circle_outlined, 'Circle'),
    ShapeKind.triangle: (Icons.change_history, 'Triangle'),
  };

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainer,
      elevation: 2,
      child: SafeArea(
        top: false,
        // A fixed height: scroll views have none of their own and would
        // otherwise fill the whole screen as a bottom bar.
        child: SizedBox(
          height: height,
          child: ListenableBuilder(
            listenable: tools,
            builder: (context, _) => LayoutBuilder(
              builder: (context, room) => Row(
                children: [
                  // Tools: as wide as they need, before the colors; scrolling
                  // on narrow screens.
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: max(0, room.maxWidth - _besideTools),
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(children: _tools(colors)),
                    ),
                  ),
                  const _Divider(),
                  // Saber's color bar takes the room that is left.
                  Expanded(
                    child: !_showsColors
                        ? const SizedBox.shrink()
                        : ColorBar(
                            axis: Axis.horizontal,
                            currentColor: tools.color,
                            invert: false,
                            setColor: (color) {
                              tools.color = color;
                              onColorPicked?.call(color);
                            },
                          ),
                  ),
                  if (tools.tool.draws) ...[
                    const _Divider(),
                    SizedBox(
                      width: _sliderWidth,
                      child: Slider(
                        value: tools.size.clamp(
                          tools.currentPen.sizeMin,
                          tools.currentPen.sizeMax,
                        ),
                        min: tools.currentPen.sizeMin,
                        max: tools.currentPen.sizeMax,
                        label: tools.size.round().toString(),
                        onChanged: (value) => tools.size = value,
                      ),
                    ),
                  ],
                  const _Divider(),
                  // Only these depend on the history: the rest (and Saber's color
                  // bar) does not rebuild on every stroke.
                  ListenableBuilder(
                    listenable: historyChanges,
                    builder: (context, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Undo (Ctrl+Z)',
                          icon: const Icon(Icons.undo),
                          onPressed: history.canUndo ? onUndo : null,
                        ),
                        IconButton(
                          tooltip: 'Redo (Ctrl+Shift+Z)',
                          icon: const Icon(Icons.redo),
                          onPressed: history.canRedo ? onRedo : null,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const _sliderWidth = 140.0;

  bool get _showsColors =>
      tools.tool != PinTool.eraser &&
      tools.tool != PinTool.hand &&
      tools.tool != PinTool.write;

  /// What the tools leave free: undo and redo, the size, some colors.
  double get _besideTools =>
      2 * _Divider.width +
      2 * kMinInteractiveDimension +
      4 +
      (tools.tool.draws ? _Divider.width + _sliderWidth : 0) +
      (_showsColors ? 96 : 0);

  List<Widget> _tools(ColorScheme colors) {
    ButtonStyle selectedStyle(bool selected) => IconButton.styleFrom(
      backgroundColor: selected ? colors.primaryContainer : null,
    );
    return [
      for (final MapEntry(key: tool, value: (icon, label))
          in _toolIcons.entries)
        if (tool == PinToolState.plainPens.first)
          _PenButton(
            tools: tools,
            style: selectedStyle(PinToolState.plainPens.contains(tools.tool)),
          )
        else if (!PinToolState.plainPens.contains(tool))
          IconButton(
            tooltip: label,
            isSelected: tools.tool == tool,
            icon: Icon(icon),
            style: selectedStyle(tools.tool == tool),
            onPressed: () => tools.select(tool),
          ),
      if (PinImageSource.available case [final only])
        IconButton(
          tooltip: 'Insert an image',
          icon: const Icon(Icons.add_photo_alternate_outlined),
          onPressed: () => onInsertImage?.call(only),
        )
      else
        PopupMenuButton<PinImageSource>(
          tooltip: 'Insert an image',
          icon: const Icon(Icons.add_photo_alternate_outlined),
          onSelected: onInsertImage,
          itemBuilder: (context) => [
            for (final source in PinImageSource.available)
              PopupMenuItem(
                value: source,
                child: Row(
                  children: [
                    Icon(source.icon, size: 18),
                    const SizedBox(width: 12),
                    Text(source.label),
                  ],
                ),
              ),
          ],
        ),
      if (tools.tool == PinTool.shapes) ...[
        const _Divider(),
        PopupMenuButton<ShapeKind>(
          tooltip: 'Which shape',
          initialValue: tools.shapeKind,
          onSelected: (kind) => tools.shapeKind = kind,
          itemBuilder: (context) => [
            for (final MapEntry(key: kind, value: (icon, label))
                in _shapeIcons.entries)
              PopupMenuItem(
                value: kind,
                child: Row(
                  children: [
                    Icon(icon, size: 18),
                    const SizedBox(width: 12),
                    Flexible(child: Text(label)),
                  ],
                ),
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                Icon(_shapeIcons[tools.shapeKind]!.$1),
                const Icon(Icons.arrow_drop_down, size: 18),
              ],
            ),
          ),
        ),
      ],
      if (tools.tool == PinTool.lasso || tools.tool == PinTool.hand) ...[
        const _Divider(),
        IconButton(
          tooltip: 'Paste (Ctrl+V)',
          icon: const Icon(Icons.paste),
          onPressed: onPaste,
        ),
      ],
      if (tools.tool == PinTool.postIt) ...[
        const _Divider(),
        for (final (color, label) in postItColors)
          PostItSwatch(
            color: color,
            label: label,
            selected: tools.color == color,
            onTap: () => tools.color = color,
          ),
      ],
      if (tools.tool == PinTool.highlighter) ...[
        const _Divider(),
        IconButton(
          tooltip: tools.highlighterSnapsToText
              ? 'Snap to PDF text: on'
              : 'Snap to PDF text: off',
          isSelected: tools.highlighterSnapsToText,
          style: selectedStyle(tools.highlighterSnapsToText),
          icon: const Icon(Icons.format_color_text),
          onPressed: () =>
              tools.highlighterSnapsToText = !tools.highlighterSnapsToText,
        ),
      ],
      if (tools.tool == PinTool.write) ...[
        const _Divider(),
        Tooltip(
          message: 'Text size (points)',
          child: DropdownButton<double>(
            value: fontSizes.contains(tools.writeFontSize)
                ? tools.writeFontSize
                : null,
            hint: Text(tools.writeFontSize.toStringAsFixed(0)),
            underline: const SizedBox.shrink(),
            items: [
              for (final size in fontSizes)
                DropdownMenuItem(
                  value: size,
                  child: Text('${size.toStringAsFixed(0)} pt'),
                ),
            ],
            onChanged: (size) {
              if (size == null) return;
              tools.writeFontSize = size;
              onFontSizePicked?.call(size);
            },
          ),
        ),
        PopupMenuButton<String>(
          tooltip: 'Insert a block',
          icon: const Icon(Icons.add_box_outlined),
          onSelected: (snippet) => onInsert?.call(snippet),
          itemBuilder: (context) => [
            for (final (label, icon, snippet) in insertables)
              PopupMenuItem(
                value: snippet,
                child: Row(
                  children: [
                    Icon(icon, size: 18),
                    const SizedBox(width: 12),
                    Text(label),
                  ],
                ),
              ),
          ],
        ),
      ],
      if (tools.tool == PinTool.text) ...[
        const _Divider(),
        // Which color the bar sets: highlights, or underlines and strikes.
        _MarkColorTarget(
          tooltip: 'Highlight color',
          icon: Icons.border_color_outlined,
          color: tools.markColor(TextMarkStyle.highlight),
          selected: tools.editsHighlightColor,
          style: selectedStyle(tools.editsHighlightColor),
          onPressed: () => tools.editsHighlightColor = true,
        ),
        _MarkColorTarget(
          tooltip: 'Underline and strikethrough color',
          icon: Icons.format_underlined,
          color: tools.markColor(TextMarkStyle.underline),
          selected: !tools.editsHighlightColor,
          style: selectedStyle(!tools.editsHighlightColor),
          onPressed: () => tools.editsHighlightColor = false,
        ),
      ],
    ];
  }
}

/// The pens in one button: a tap takes the last one used; held, or with the
/// right button of the mouse, it offers them all.
class _PenButton extends StatelessWidget {
  const new({required this.tools, required this.style});

  final PinToolState tools;
  final ButtonStyle style;

  Future<void> _choose(BuildContext context) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final button = context.findRenderObject()! as RenderBox;
    final pen = await showMenu<PinTool>(
      context: context,
      position: RelativeRect.fromRect(
        button.localToGlobal(Offset.zero, ancestor: overlay) & button.size,
        Offset.zero & overlay.size,
      ),
      initialValue: tools.plainPen,
      items: [
        for (final pen in PinToolState.plainPens)
          PopupMenuItem(
            value: pen,
            child: Row(
              children: [
                Icon(PinToolbar._toolIcons[pen]!.$1, size: 20),
                const SizedBox(width: 12),
                Text(PinToolbar._toolIcons[pen]!.$2),
              ],
            ),
          ),
      ],
    );
    if (pen != null) tools.select(pen);
  }

  @override
  Widget build(BuildContext context) {
    final (icon, label) = PinToolbar._toolIcons[tools.plainPen]!;
    return Tooltip(
      message: '$label (hold or right-click for others)',
      // Holding it opens the menu.
      triggerMode: TooltipTriggerMode.manual,
      child: GestureDetector(
        onLongPress: () {
          Feedback.forLongPress(context);
          _choose(context);
        },
        onSecondaryTap: () => _choose(context),
        child: IconButton(
          isSelected: PinToolState.plainPens.contains(tools.tool),
          style: style,
          icon: Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(icon),
              // There is more under it.
              const Positioned(
                right: -8,
                bottom: -8,
                child: Icon(Icons.arrow_drop_down, size: 14),
              ),
            ],
          ),
          onPressed: () => tools.select(tools.plainPen),
        ),
      ),
    );
  }
}

/// A button choosing which mark color the color bar sets, showing it.
class _MarkColorTarget extends StatelessWidget {
  const new({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.selected,
    required this.style,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final bool selected;
  final ButtonStyle style;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    isSelected: selected,
    style: style,
    onPressed: onPressed,
    icon: Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(icon),
        Positioned(
          right: -4,
          bottom: -4,
          child: Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: color.withAlpha(255),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.black26),
            ),
          ),
        ),
      ],
    ),
  );
}

class const _Divider() extends StatelessWidget {
  static const width = 16.0;

  @override
  Widget build(BuildContext context) =>
      const SizedBox(height: 32, child: VerticalDivider(width: width));
}
