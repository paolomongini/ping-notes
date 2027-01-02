import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/editor/pin_tools.dart';

/// The bar under something read-only, a past state of a notebook or a version
/// of a page: the tools that copy, and the [actions] that bring it back.
class PastBar extends StatelessWidget {
  const new({
    super.key,
    required this.tools,
    required this.onCopyText,
    required this.actions,
  });

  final PinToolState tools;

  final VoidCallback onCopyText;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Material(
    elevation: 3,
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            ListenableBuilder(
              listenable: tools,
              builder: (context, _) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (tool, icon, label) in const [
                    (PinTool.hand, Icons.pan_tool_outlined, 'Hand'),
                    (PinTool.lasso, Icons.gesture, 'Lasso: pick and copy'),
                    (
                      PinTool.text,
                      Icons.text_fields,
                      'Select the text of the PDF',
                    ),
                  ])
                    IconButton(
                      tooltip: label,
                      isSelected: tools.tool == tool,
                      icon: Icon(icon),
                      onPressed: () => tools.select(tool),
                    ),
                  IconButton(
                    tooltip: 'Copy the text of this page',
                    icon: const Icon(Icons.copy_all),
                    onPressed: onCopyText,
                  ),
                ],
              ),
            ),
            ...actions,
          ],
        ),
      ),
    ),
  );
}
