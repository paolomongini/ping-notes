import 'dart:async';
import 'dart:math';

import 'package:flex_color_picker/flex_color_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/paper/paper_dialog.dart';
import 'package:ping_notes/pin/sheets/sheets_controller.dart';
import 'package:ping_notes/pin/viewport/page_layout.dart';

/// The paper colors offered for post-its.
const postItColors = <(Color, String)>[
  (Color(0xfffff176), 'Yellow'),
  (Color(0xfff8bbd0), 'Pink'),
  (Color(0xffc5e1a5), 'Green'),
  (Color(0xffb3e5fc), 'Light blue'),
  (Color(0xffffcc80), 'Orange'),
  (Color(0xffd1c4e9), 'Purple'),
  (Color(0xffffffff), 'White'),
];

/// The sizes offered, in points; the corner gives any other.
const postItSizes = <(PageSize, String)>[
  (PageSize(120, 100), 'Small'),
  (PageSize(170, 150), 'Medium'),
  (PageSize(250, 220), 'Large'),
];

/// How much shows through the paper: the opacity, and what it is called.
const postItOpacities = <(double, String)>[
  (1, '0%'),
  (0.85, '15%'),
  (0.7, '30%'),
  (0.5, '50%'),
];

/// The paper color of a post-it.
Color postItColorOf(PageData? page) => switch (page?.background) {
  PatternBackground(color: final int color) => Color(color),
  _ => postItColors.first.$1,
};

/// The sticky side is a bit darker than the paper, and never transparent.
Color stickyColorOf(Color paper) =>
    Color.alphaBlend(const Color(0x26000000), paper.withAlpha(255));

/// Puts a new post-it on [mother] (a page, a sheet or another post-it), looking like the last one changed,
/// with the middle of its sticky side at [at]. Returns its id.
/// [mergeKey]: see `EditHistory.record`.
String addPostItAt(
  OpenNotebook notebook,
  String mother,
  Offset at, {
  Object? mergeKey,
}) {
  final size = PageSize(
    max(stows.pinPostItWidth.value, minPostItSize.width),
    max(stows.pinPostItHeight.value, minPostItSize.height),
  );
  final page = PageData(
    id: PinId.page(),
    size: size,
    background: PatternBackground(color: stows.pinPostItColor.value),
  );
  notebook.addPostIt(
    mother,
    page,
    x: at.dx - size.width / 2,
    y: at.dy - PostItStrip.width / 2,
    opacity: stows.pinPostItOpacity.value.clamp(0.1, 1),
    mergeKey: mergeKey,
  );
  return page.id;
}

/// The next post-it will be as big.
void rememberPostItSize(PageSize size) {
  stows.pinPostItWidth.value = size.width;
  stows.pinPostItHeight.value = size.height;
}

/// The menu of post-it [pageId].
Future<void> showPostItMenu(
  BuildContext context, {
  required Offset global,
  required OpenNotebook notebook,
  required String pageId,
  required VoidCallback onDelete,
  required void Function(String message) onMessage,
  List<PopupMenuEntry<VoidCallback>> before = const [],
}) async {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  // Its size and color are changed on the page itself; one that cannot be
  // read can still be moved, turned and deleted.
  PageData? page;
  try {
    page = await notebook.page(pageId);
  } on Object {
    page = null;
  }
  final place = notebook.outline.attachmentOf(pageId);
  if (place == null || !context.mounted) return;
  final attachment = place.attachment;
  final front = notebook.outline.attachments[place.mother]!
      .where((child) => child.isPostIt)
      .last;

  // What is changed here is also for the next post-it; the rest is not.
  void setColor(Color color) {
    final argb = color.withAlpha(255).toARGB32();
    notebook.updatePage(
      pageId,
      (page) => page.copyWith(
        background: switch (page.background) {
          final PatternBackground paper => paper.withColor(argb),
          _ => PatternBackground(color: argb),
        },
      ),
      label: 'Post-it color',
    );
    stows.pinPostItColor.value = argb;
  }

  void setSize(PageSize size) {
    notebook.updatePage(
      pageId,
      (page) => page.copyWith(size: size),
      label: 'Post-it size',
    );
    rememberPostItSize(size);
  }

  void setOpacity(double opacity) {
    notebook.updateAttachment(
      pageId,
      (a) => a.copyWith(opacity: opacity),
      label: 'Post-it transparency',
    );
    stows.pinPostItOpacity.value = opacity;
  }

  Future<void> pickColor() async {
    if (!context.mounted) return;
    final color = await _pickColor(context, postItColorOf(page));
    if (color == null || !notebook.outline.containsPage(pageId)) return;
    setColor(color);
  }

  PopupMenuItem<FutureOr<void> Function()> row(
    String label,
    List<Widget> choices,
  ) => PopupMenuItem(
    // Only the choices in it can be picked.
    enabled: false,
    height: 0,
    child: Builder(
      builder: (context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            Row(children: choices),
          ],
        ),
      ),
    ),
  );

  Widget choice(String label, VoidCallback action, {required bool selected}) =>
      Builder(
        builder: (context) => TextButton(
          style: TextButton.styleFrom(
            backgroundColor: selected
                ? Theme.of(context).colorScheme.primaryContainer
                : null,
            minimumSize: const Size(56, 36),
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          onPressed: () => Navigator.pop(context, action),
          child: Text(label),
        ),
      );

  final action = await showMenu<FutureOr<void> Function()>(
    context: context,
    constraints: const BoxConstraints(minWidth: 280, maxWidth: 340),
    position: RelativeRect.fromRect(
      overlay.globalToLocal(global) & Size.zero,
      Offset.zero & overlay.size,
    ),
    items: [
      ...before,
      PopupMenuItem(
        value: () => notebook.updateAttachment(
          pageId,
          (a) => a.copyWith(stick: a.stick.next),
          label: 'Turn post-it',
        ),
        child: const Text('Turn the strip'),
      ),
      if (page != null) ...[
        row('Size', [
          for (final (size, label) in postItSizes)
            choice(label, () => setSize(size), selected: page.size == size),
        ]),
        row('Color', [
          for (final (color, label) in postItColors)
            Builder(
              builder: (context) => PostItSwatch(
                color: color,
                label: label,
                selected: postItColorOf(page) == color,
                onTap: () => Navigator.pop(context, () => setColor(color)),
              ),
            ),
          Builder(
            builder: (context) => IconButton(
              tooltip: 'Other color',
              icon: const Icon(Icons.palette_outlined, size: 20),
              onPressed: () => Navigator.pop(context, pickColor),
            ),
          ),
        ]),
        PopupMenuItem(
          value: () =>
              choosePaper(context, notebook, [pageId], onMessage: onMessage),
          child: const Text('Paper…'),
        ),
      ],
      row('Paper transparency', [
        for (final (opacity, label) in postItOpacities)
          choice(
            label,
            () => setOpacity(opacity),
            selected: attachment.opacity == opacity,
          ),
      ]),
      if (front.pageId != pageId)
        PopupMenuItem(
          value: () => notebook.updateAttachment(
            pageId,
            (a) => a,
            label: 'Bring to front',
            toFront: true,
          ),
          child: const Text('Bring to front'),
        ),
      PopupMenuItem(value: onDelete, child: const Text('Delete the post-it')),
    ],
  );
  // It may have gone away while the menu was open.
  if (action == null || !notebook.outline.containsPage(pageId)) return;
  await action();
}

Future<Color?> _pickColor(BuildContext context, Color initial) {
  var picked = initial;
  return showDialog<Color>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Post-it color'),
      content: SingleChildScrollView(
        child: ColorPicker(
          color: initial,
          pickersEnabled: const {ColorPickerType.wheel: true},
          onColorChanged: (color) => picked = color,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, picked),
          child: const Text('Use'),
        ),
      ],
    ),
  );
}

/// A round button showing a paper color.
class PostItSwatch extends StatelessWidget {
  const new({
    super.key,
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    child: InkResponse(
      onTap: onTap,
      radius: 18,
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: Container(
          width: 24,
          height: 24,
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
    ),
  );
}

/// The sticky side of a post-it, to grab: a tap lifts or lowers it, a drag
/// moves it; let go, it sticks to what is under the pointer (one undo step). It draws itself only when lifted:
/// otherwise it is part of the paper, below what is written on it.
class PostItStripView extends StatefulWidget {
  const new({
    super.key,
    required this.notebook,
    required this.sheets,
    required this.strip,
    required this.canMove,
    required this.worldAt,
    required this.targetAt,
    required this.onTap,
    required this.onMenu,
  });

  final OpenNotebook notebook;
  final SheetsController sheets;
  final PostItStrip strip;
  final bool canMove;

  /// The place in the world of a point of the screen.
  final Offset Function(Offset global) worldAt;

  /// What a post-it let go there sticks to.
  final PageSlot? Function(Offset world) targetAt;

  final VoidCallback onTap;

  /// A right click or a long press.
  final void Function(Offset global) onMenu;

  @override
  State<PostItStripView> createState() => _PostItStripViewState();
}

class _PostItStripViewState extends State<PostItStripView> {
  /// Where it was grabbed, from its corner; null if it is not dragged.
  Offset? _grab;

  /// Where the pointer is, in the world.
  Offset _pointer = Offset.zero;

  String get _id => widget.strip.pageId;

  @override
  void initState() {
    super.initState();
    // For its color; one that cannot be read shows its error.
    widget.notebook.page(_id).ignore();
  }

  @override
  void dispose() {
    // Gone in the middle of a drag (scrolled away, or undone).
    if (_grab != null) scheduleMicrotask(widget.sheets.endMove);
    super.dispose();
  }

  void _update(DragUpdateDetails details) {
    final grab = _grab;
    if (grab == null) return;
    _pointer = widget.worldAt(details.globalPosition);
    widget.sheets.move(_id, _pointer - grab);
  }

  void _end() {
    final moving = widget.sheets.moving, target = widget.targetAt(_pointer);
    _grab = null;
    if (moving != null &&
        moving.pageId == _id &&
        target != null &&
        widget.notebook.outline.attachmentOf(_id) != null) {
      final size = widget.strip.note.size;
      widget.notebook.updateAttachment(
        _id,
        (a) {
          final at = PostItStrip.place(
            moving.at - target.rect.topLeft,
            size,
            a.stick,
            mother: target.rect,
          ).topLeft;
          return a.copyWith(
            x: at.dx - target.rect.left,
            y: at.dy - target.rect.top,
          );
        },
        label: 'Move post-it',
        to: target.pageId,
        toFront: true,
      );
    }
    widget.sheets.endMove();
  }

  @override
  Widget build(BuildContext context) {
    final lifted = widget.strip.lifted;
    return Tooltip(
      message: lifted ? 'Put the post-it down' : 'Lift the post-it',
      waitDuration: const Duration(milliseconds: 700),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Listener(
          // A cancelled drag ends like any other for the detector below: the
          // post-it must go back to its place.
          onPointerCancel: (_) {
            if (_grab == null) return;
            _grab = null;
            widget.sheets.endMove();
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onSecondaryTapUp: (details) =>
                widget.onMenu(details.globalPosition),
            onLongPressStart: (details) =>
                widget.onMenu(details.globalPosition),
            onPanStart: !widget.canMove
                ? null
                : (details) {
                    _pointer = widget.worldAt(details.globalPosition);
                    _grab = _pointer - widget.strip.note.topLeft;
                  },
            onPanUpdate: widget.canMove ? _update : null,
            onPanEnd: widget.canMove ? (_) => _end() : null,
            onPanCancel: () {
              if (_grab == null) return;
              _grab = null;
              widget.sheets.endMove();
            },
            child: !lifted
                ? const SizedBox.expand()
                : ValueListenableBuilder<PageData?>(
                    valueListenable: widget.notebook.watchPage(_id),
                    builder: (context, page, _) => DecoratedBox(
                      decoration: BoxDecoration(
                        color: stickyColorOf(postItColorOf(page)),
                        border: Border.all(color: const Color(0x55000000)),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
