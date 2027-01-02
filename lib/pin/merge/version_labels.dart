import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/merge/conflict_bar.dart';
import 'package:ping_notes/pin/merge/page_marks.dart';
import 'package:ping_notes/pin/merge/versions_beside.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';
import 'package:ping_notes/pin/viewport/viewport_camera.dart';

/// Above each version beside a page: whose it is, and what to do with it. It
/// stays in view while its page scrolls. Place it in a [Stack].
class VersionLabels extends StatelessWidget {
  const new({
    super.key,
    required this.camera,
    required this.versions,
    required this.layout,
    required this.actions,
  });

  final ViewportCamera camera;
  final VersionsBeside versions;
  final ContinuousLayout? Function() layout;

  /// What can be done with a version; the last one is less important.
  final List<(String, IconData, void Function(ShownVersion shown))> actions;

  static const _height = 36.0;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: ListenableBuilder(
      listenable: Listenable.merge([camera, versions.notebook]),
      builder: (context, _) => Stack(
        children: [
          for (final slot
              in layout()?.visible(camera.visibleWorld) ?? const <PageSlot>[])
            if (slot.isVersion && slot.postIt == null)
              if (versions.versionOf(slot.pageId) case final shown?)
                _label(context, camera.rectToScreen(slot.rect), shown),
        ],
      ),
    ),
  );

  Widget _label(BuildContext context, Rect page, ShownVersion shown) {
    final attachment = versions.notebook.outline
        .attachmentOf(shown.pageId)
        ?.attachment;
    final width = page.width.clamp(88.0, 560.0);
    final above = page.top - _height - 4;
    // A post-it is small: what is on it must not be covered.
    final top = attachment != null && above < 4
        ? page.bottom + 4
        : above
              .clamp(4.0, double.infinity)
              .clamp(double.negativeInfinity, page.bottom - _height);
    final color = shown.index < 2
        ? markColor(MarkKind.values[shown.index + 1])
        : Theme.of(context).colorScheme.outline;
    return Positioned(
      left: page.left,
      top: top,
      width: width,
      height: _height,
      child: Material(
        elevation: 2,
        borderRadius: BorderRadius.circular(8),
        child: Row(
          children: [
            SizedBox(width: width < 150 ? 6 : 10),
            Icon(Icons.circle, size: 12, color: color),
            SizedBox(width: width < 150 ? 4 : 8),
            Expanded(
              child: Text(
                [
                  if (attachment != null && width >= 200)
                    if (attachment.isPostIt) 'Post-it' else 'Sheet',
                  versionName(shown.conflict.versions[shown.index]),
                ].join(' · '),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
            if (width >= 480)
              for (final (label, _, action) in actions.take(2))
                Flexible(
                  child: TextButton(
                    onPressed: () => action(shown),
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                ),
            PopupMenuButton<void Function(ShownVersion)>(
              tooltip: 'What to do with this version',
              padding: EdgeInsets.zero,
              icon: const Icon(Icons.more_vert, size: 20),
              onSelected: (action) => action(shown),
              itemBuilder: (_) => [
                for (final (label, icon, action) in actions)
                  PopupMenuItem(
                    value: action,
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
        ),
      ),
    );
  }
}
