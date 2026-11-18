import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/editor/pin_tools.dart';
import 'package:saber/pin/model/edit_history.dart';

/// Tools, color, size and undo/redo for a Pin notebook.
class PinToolbar extends StatelessWidget {
  const new({
    super.key,
    required this.tools,
    required this.history,
    required this.onUndo,
    required this.onRedo,
    required this.historyChanges,
  });

  final PinToolState tools;
  final EditHistory history;
  final VoidCallback onUndo;
  final VoidCallback onRedo;

  /// Notifies when undo/redo availability may have changed.
  final Listenable historyChanges;

  static const height = 56.0;

  static const _toolIcons = <PinTool, (IconData, String)>{
    PinTool.fountainPen: (Icons.edit, 'Penna stilografica'),
    PinTool.ballpointPen: (Icons.create_outlined, 'Biro'),
    PinTool.highlighter: (Icons.highlight, 'Evidenziatore'),
    PinTool.pencil: (Icons.draw_outlined, 'Matita'),
    PinTool.eraser: (Icons.auto_fix_normal, 'Gomma'),
    PinTool.text: (Icons.text_fields, 'Testo: seleziona e copia dal PDF'),
    PinTool.hand: (Icons.pan_tool_outlined, 'Mano: scorri con penna e mouse'),
  };

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainer,
      elevation: 2,
      child: SafeArea(
        top: false,
        // A fixed height: a horizontal scroll view has none of its own and
        // would otherwise fill the whole screen as a bottom bar.
        child: SizedBox(
          height: height,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: ListenableBuilder(
              listenable: Listenable.merge([tools, historyChanges]),
              builder: (context, _) => Row(
                children: [
                  for (final MapEntry(key: tool, value: (icon, label))
                      in _toolIcons.entries)
                    IconButton(
                      tooltip: label,
                      isSelected: tools.tool == tool,
                      icon: Icon(icon),
                      style: IconButton.styleFrom(
                        backgroundColor: tools.tool == tool
                            ? colors.primaryContainer
                            : null,
                      ),
                      onPressed: () => tools.select(tool),
                    ),
                  const _Divider(),
                  for (final color in PinToolState.palette)
                    _ColorDot(
                      color: color,
                      selected:
                          tools.color.withAlpha(255).toARGB32() ==
                          color.toARGB32(),
                      onTap: () => tools.color = color,
                    ),
                  const _Divider(),
                  SizedBox(
                    width: 160,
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
                  if (tools.tool == PinTool.highlighter)
                    IconButton(
                      tooltip: tools.highlighterSnapsToText
                          ? 'Aggancia al testo del PDF: attivo'
                          : 'Aggancia al testo del PDF: spento',
                      isSelected: tools.highlighterSnapsToText,
                      style: IconButton.styleFrom(
                        backgroundColor: tools.highlighterSnapsToText
                            ? colors.primaryContainer
                            : null,
                      ),
                      icon: const Icon(Icons.format_color_text),
                      onPressed: () => tools.highlighterSnapsToText =
                          !tools.highlighterSnapsToText,
                    ),
                  const _Divider(),
                  IconButton(
                    tooltip: 'Annulla (Ctrl+Z)',
                    icon: const Icon(Icons.undo),
                    onPressed: history.canUndo ? onUndo : null,
                  ),
                  IconButton(
                    tooltip: 'Ripeti (Ctrl+Shift+Z)',
                    icon: const Icon(Icons.redo),
                    onPressed: history.canRedo ? onRedo : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class const _Divider() extends StatelessWidget {
  @override
  Widget build(BuildContext context) =>
      const SizedBox(height: 32, child: VerticalDivider(width: 16));
}

class _ColorDot extends StatelessWidget {
  const new({required this.color, required this.selected, required this.onTap});

  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 3),
    child: InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Colors.black26,
            width: selected ? 3 : 1,
          ),
        ),
      ),
    ),
  );
}
