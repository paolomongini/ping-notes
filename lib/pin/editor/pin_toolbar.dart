import 'dart:math';

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/toolbar/color_bar.dart';
import 'package:ping_notes/pin/editor/number_panel.dart';
import 'package:ping_notes/pin/editor/pin_tools.dart';
import 'package:ping_notes/pin/editor/shapes.dart';
import 'package:ping_notes/pin/elements/markdown/md_view.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:ping_notes/pin/images/image_sources.dart';
import 'package:ping_notes/pin/model/edit_history.dart';
import 'package:ping_notes/pin/ruler/ruler_controller.dart';
import 'package:ping_notes/pin/sheets/post_it.dart';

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
    this.ruler,
    this.onZoomWindow,
    this.isZoomWindowOpen = false,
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

  /// The ruler and the protractor; no button for them without it.
  final RulerController? ruler;

  /// Opens and closes the zoom window; no button without it.
  final VoidCallback? onZoomWindow;
  final bool isZoomWindowOpen;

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
    PinTool.eraser: (Icons.auto_fix_normal, 'Eraser'),
    PinTool.lasso: (Icons.highlight_alt, 'Lasso: circle to select'),
    PinTool.text: (Icons.text_fields, 'Text: select and copy from the PDF'),
    PinTool.write: (Icons.edit_note, 'Write: Markdown text'),
    PinTool.postIt: (
      Icons.sticky_note_2_outlined,
      'Post-it: click where to put it',
    ),
    PinTool.laser: (Symbols.stylus_laser_pointer, 'Laser pointer'),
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
                    SizedBox(width: _sizeWidth, child: _PenSize(tools)),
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

  static const _sizeWidth = 140.0;

  bool get _showsColors =>
      tools.tool != PinTool.eraser &&
      tools.tool != PinTool.hand &&
      tools.tool != PinTool.laser &&
      tools.tool != PinTool.write;

  /// What the tools leave free: undo and redo, the size, some colors.
  double get _besideTools =>
      2 * _Divider.width +
      2 * kMinInteractiveDimension +
      4 +
      (tools.tool.draws ? _Divider.width + _sizeWidth : 0) +
      (_showsColors ? 96 : 0);

  List<Widget> _tools(ColorScheme colors) {
    ButtonStyle selectedStyle(bool selected) => IconButton.styleFrom(
      backgroundColor: selected ? colors.primaryContainer : null,
      // Some accent colors are not readable on it.
      foregroundColor: selected ? colors.onPrimaryContainer : null,
    );
    return [
      for (final MapEntry(key: tool, value: (icon, label))
          in _toolIcons.entries)
        if (tool == PinToolState.plainPens.first)
          _HoldButton(
            icon: _toolIcons[tools.plainPen]!.$1,
            label: _toolIcons[tools.plainPen]!.$2,
            isSelected: PinToolState.plainPens.contains(tools.tool),
            style: selectedStyle(PinToolState.plainPens.contains(tools.tool)),
            onPressed: () => tools.select(tools.plainPen),
            menu: () => [
              for (final pen in PinToolState.plainPens)
                _HoldButton.entry(
                  _toolIcons[pen]!.$1,
                  _toolIcons[pen]!.$2,
                  () => tools.select(pen),
                  selected: pen == tools.plainPen,
                ),
              const PopupMenuDivider(),
              _HoldButton.entry(Icons.category_outlined, 'Shapes', () {
                tools.drawsShapes = !tools.drawsShapes;
                if (tools.drawsShapes) tools.select(tools.plainPen);
              }, selected: tools.drawsShapes),
            ],
          )
        else if (tool == PinToolState.textTools.first)
          _HoldButton(
            icon: _toolIcons[tools.textTool]!.$1,
            label: _toolIcons[tools.textTool]!.$2,
            isSelected: PinToolState.textTools.contains(tools.tool),
            style: selectedStyle(PinToolState.textTools.contains(tools.tool)),
            onPressed: () => tools.select(tools.textTool),
            menu: () => [
              for (final text in PinToolState.textTools)
                _HoldButton.entry(
                  _toolIcons[text]!.$1,
                  _toolIcons[text]!.$2,
                  () => tools.select(text),
                  selected: text == tools.textTool,
                ),
            ],
          )
        else if (!PinToolState.plainPens.contains(tool) &&
            !PinToolState.textTools.contains(tool))
          IconButton(
            tooltip: label,
            isSelected: tools.tool == tool,
            icon: Icon(icon),
            style: selectedStyle(tools.tool == tool),
            onPressed: () => tools.select(tool),
          ),
      if (ruler case final ruler?)
        ValueListenableBuilder(
          valueListenable: ruler.mode,
          builder: (context, mode, _) => _HoldButton(
            icon: ruler.last.icon,
            label: ruler.last.label,
            isSelected: mode.shown != null,
            style: selectedStyle(mode.shown != null),
            onPressed: ruler.toggle,
            menu: () => [
              for (final kind in RulerKind.values)
                _HoldButton.entry(
                  kind.icon,
                  kind.label,
                  () => ruler.show(kind),
                  selected: kind == mode.shown,
                ),
              const PopupMenuDivider(),
              _HoldButton.entry(
                Icons.grid_4x4,
                'Snap to the paper',
                () => ruler.setSnaps(snaps: !mode.snaps),
                selected: mode.snaps,
              ),
            ],
          ),
        ),
      if (onZoomWindow case final toggle?)
        IconButton(
          tooltip: 'Zoom window: write large, see the whole page',
          isSelected: isZoomWindowOpen,
          icon: const Icon(Icons.center_focus_strong_outlined),
          style: selectedStyle(isZoomWindowOpen),
          onPressed: toggle,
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
      if (tools.activeShape != null) ...[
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

/// A button with more under it: held, or with the right button of the mouse,
/// it opens a menu.
class _HoldButton extends StatelessWidget {
  const new({
    required this.icon,
    required this.label,
    required this.isSelected,
    required this.style,
    required this.onPressed,
    required this.menu,
  });

  final IconData icon;
  final String label;
  final bool isSelected;
  final ButtonStyle style;
  final VoidCallback onPressed;

  /// What the menu offers; picking an entry runs its value.
  final List<PopupMenuEntry<VoidCallback>> Function() menu;

  Future<void> _open(BuildContext context) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final button = context.findRenderObject()! as RenderBox;
    final action = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        button.localToGlobal(Offset.zero, ancestor: overlay) & button.size,
        Offset.zero & overlay.size,
      ),
      items: menu(),
    );
    action?.call();
  }

  static PopupMenuItem<VoidCallback> entry(
    IconData icon,
    String label,
    VoidCallback action, {
    bool selected = false,
  }) => PopupMenuItem(
    value: action,
    child: Row(
      children: [
        Icon(icon, size: 20),
        const SizedBox(width: 12),
        Flexible(child: Text(label)),
        if (selected) ...[
          const SizedBox(width: 12),
          const Icon(Icons.check, size: 18),
        ],
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Tooltip(
    message: '$label (hold or right-click for others)',
    // Holding it opens the menu.
    triggerMode: TooltipTriggerMode.manual,
    child: GestureDetector(
      onLongPress: () {
        Feedback.forLongPress(context);
        _open(context);
      },
      onSecondaryTap: () => _open(context),
      child: IconButton(
        isSelected: isSelected,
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
        onPressed: onPressed,
      ),
    ),
  );
}

/// How thick the pen is, in millimetres: a little less, the value (tapped,
/// another can be typed or picked), a little more.
class _PenSize extends StatelessWidget {
  const new(this.tools);

  final PinToolState tools;

  static const _usual = [0.3, 0.5, 0.7, 1.0, 1.5, 2.0, 3.0, 5.0];
  static const _usualHighlighter = [3.0, 4.0, 5.0, 6.0, 8.0, 10.0, 15.0, 20.0];

  bool get _isHighlighter => tools.tool == PinTool.highlighter;

  /// To the next tenth of a millimetre, or whole one for the highlighter.
  void _step(int by) {
    final perMillimetre = _isHighlighter ? 1 : 10;
    final at = tools.millimetres * perMillimetre;
    final from = by > 0 ? (at + 1e-6).floor() : (at - 1e-6).ceil();
    tools.millimetres = (from + by) / perMillimetre;
  }

  Future<void> _pick(BuildContext context) async {
    final box = context.findRenderObject()! as RenderBox;
    final tool = tools.tool;
    final value = await showNumberPanel(
      context,
      anchor: box.localToGlobal(Offset.zero) & box.size,
      label: 'Thickness',
      value: tools.millimetres,
      unit: 'mm',
      usual: [
        for (final size in _isHighlighter ? _usualHighlighter : _usual)
          if (size <= tools.maxMillimetres) size,
      ],
      // On a tablet the keyboard comes only if the field is tapped.
      typesAtOnce: switch (Theme.of(context).platform) {
        TargetPlatform.iOS || TargetPlatform.android => false,
        _ => true,
      },
    );
    if (value != null && tools.tool == tool) tools.millimetres = value;
  }

  @override
  Widget build(BuildContext context) {
    final size = tools.millimetres;
    Widget step(IconData icon, String label, int by, {required bool can}) =>
        IconButton(
          tooltip: label,
          icon: Icon(icon, size: 20),
          padding: EdgeInsets.zero,
          style: IconButton.styleFrom(
            fixedSize: const Size(36, 44),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: can ? () => _step(by) : null,
        );
    return Row(
      children: [
        step(
          Icons.remove,
          'Thinner',
          -1,
          can: size > tools.minMillimetres + 1e-6,
        ),
        Expanded(
          child: Builder(
            builder: (context) => Tooltip(
              message: 'Thickness: type it or pick one',
              child: TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: ColorScheme.of(context).onSurface,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: const Size(0, 44),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _pick(context),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('${shortNumber(size)} mm', maxLines: 1),
                ),
              ),
            ),
          ),
        ),
        step(Icons.add, 'Thicker', 1, can: size < tools.maxMillimetres - 1e-6),
      ],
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
