import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/app/conflict_mark.dart';
import 'package:ping_notes/pin/app/pin_library.dart';

/// Title of a home-screen card, with a label saying whether it is a Pin
/// notebook or a Saber note, since both live side by side.
class PinCardTitle extends StatelessWidget {
  const new({super.key, required this.filePath});

  /// Library path: a note without extension, or a `.ping` folder.
  final String filePath;

  @override
  Widget build(BuildContext context) {
    final isPin = PinLibrary.isNotebookPath(filePath);
    final colors = Theme.of(context).colorScheme;
    final name = isPin
        ? PinLibrary.displayName(filePath)
        : filePath.substring(filePath.lastIndexOf('/') + 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 4),
        DecoratedBox(
          decoration: BoxDecoration(
            color: isPin
                ? colors.primaryContainer
                : colors.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Text(
              isPin ? 'Ping · notebook' : 'Saber · note',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: isPin
                    ? colors.onPrimaryContainer
                    : colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
        if (isPin) ConflictMark(path: filePath),
      ],
    );
  }
}
