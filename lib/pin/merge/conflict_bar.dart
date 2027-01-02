import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/merge/page_marks.dart';
import 'package:ping_notes/pin/model/manifest.dart';

/// The color of what is in doubt.
const doubtColor = Color(0xffff8f00);

/// Orange for what is in doubt, and one color for each version: what only
/// that device changed, and its name.
Color markColor(MarkKind kind) => switch (kind) {
  .doubt => doubtColor,
  .first => const Color(0xff1e88e5),
  .second => const Color(0xff43a047),
};

/// "iPad 14:32", with the day if it is not today.
String versionName(PageVersion version) {
  final time = version.time.toLocal();
  final format = DateUtils.isSameDay(time, .now()) ? 'HH:mm' : 'd MMM HH:mm';
  return '${version.device} ${DateFormat(format).format(time)}';
}

/// Over the pages while some are in doubt: how many, the next one, and for
/// the one on screen its versions.
class ConflictBar extends StatelessWidget {
  const new({
    super.key,
    required this.count,
    required this.conflict,
    required this.shown,
    required this.onShow,
    this.onNext,
    this.onDone,
  });

  /// Shown instead of a version: the page of the notebook.
  static const merged = -1;

  /// Pages in doubt in the notebook.
  final int count;

  /// Of the page on screen, if it is one of them.
  final PageConflict? conflict;

  /// The version on screen, or [merged].
  final int shown;
  final ValueChanged<int> onShow;
  final VoidCallback? onNext;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final versions = conflict?.versions ?? const <PageVersion>[];
    return Material(
      color: Color.alphaBlend(
        doubtColor.withValues(alpha: 0.18),
        Theme.of(context).colorScheme.surface,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Wrap(
          spacing: 8,
          runSpacing: 2,
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Icon(Icons.error, color: doubtColor, size: 20),
            Text(count == 1 ? '1 page in doubt' : '$count pages in doubt'),
            if (onNext != null && (count > 1 || conflict == null))
              TextButton(
                onPressed: onNext,
                child: Text(conflict == null ? 'Show it' : 'Next'),
              ),
            if (versions.isNotEmpty) ...[
              ChoiceChip(
                showCheckmark: false,
                label: const Text('Merged'),
                selected: shown == merged,
                onSelected: (_) => onShow(merged),
              ),
              for (final (index, version) in versions.indexed)
                ChoiceChip(
                  showCheckmark: false,
                  avatar: index < 2
                      ? Icon(
                          Icons.circle,
                          size: 12,
                          color: markColor(MarkKind.values[index + 1]),
                        )
                      : null,
                  label: Text(versionName(version)),
                  selected: shown == index,
                  onSelected: (_) => onShow(index),
                ),
            ],
            if (onDone != null && conflict != null)
              FilledButton.tonal(
                onPressed: onDone,
                child: const Text('Keep as it is'),
              ),
          ],
        ),
      ),
    );
  }
}
