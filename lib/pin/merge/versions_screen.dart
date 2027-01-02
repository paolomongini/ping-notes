import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/model/manifest.dart';

/// One version of a page in doubt, for [PinNotebookScreen] to show.
typedef ShownVersion = ({
  String pageId,
  PageConflict conflict,
  int index,

  /// Goes to another version, or to [ConflictBar.merged].
  ValueChanged<int> onShow,
});

/// The versions of a page in doubt, side by side: the merged page is the
/// notebook itself, at the left of the first. Pops with what was done, if
/// anything, like the screens of the history.
class VersionsScreen extends StatefulWidget {
  const new({
    super.key,
    required this.path,
    required this.pageId,
    required this.conflict,
    required this.first,
  });

  final String path;
  final String pageId;
  final PageConflict conflict;
  final int first;

  @override
  State<VersionsScreen> createState() => _VersionsScreenState();
}

class _VersionsScreenState extends State<VersionsScreen> {
  late int _index = widget.first;
  var _forward = true;

  void _show(int index) {
    if (index == _index || index >= widget.conflict.versions.length) return;
    if (index < 0) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _forward = index > _index;
      _index = index;
    });
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 220),
    transitionBuilder: (child, animation) {
      final entering = child.key == ValueKey(_index);
      return SlideTransition(
        position: animation.drive(
          Tween(
            begin: Offset(entering == _forward ? 1 : -1, 0),
            end: Offset.zero,
          ).chain(CurveTween(curve: Curves.easeOut)),
        ),
        child: child,
      );
    },
    child: PinNotebookScreen(
      key: ValueKey(_index),
      path: widget.path,
      version: (
        pageId: widget.pageId,
        conflict: widget.conflict,
        index: _index,
        onShow: _show,
      ),
    ),
  );
}

/// Slides in from the right, as the version is at the right of the page.
Route<T> versionsRoute<T>(Widget screen) => PageRouteBuilder<T>(
  transitionDuration: const Duration(milliseconds: 220),
  reverseTransitionDuration: const Duration(milliseconds: 220),
  pageBuilder: (_, _, _) => screen,
  transitionsBuilder: (_, animation, _, child) => SlideTransition(
    position: animation.drive(
      Tween(
        begin: const Offset(1, 0),
        end: Offset.zero,
      ).chain(CurveTween(curve: Curves.easeOut)),
    ),
    child: child,
  ),
);
