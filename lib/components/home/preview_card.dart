import 'dart:async';

import 'package:animations/animations.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/canvas/_stroke.dart';
import 'package:ping_notes/components/canvas/inner_canvas.dart';
import 'package:ping_notes/components/canvas/invert_widget.dart';
import 'package:ping_notes/data/constants.dart';
import 'package:ping_notes/data/extensions/color_extensions.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/data/is_this_a_test.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/data/routes.dart';
import 'package:ping_notes/i18n/strings.g.dart';
import 'package:ping_notes/pages/editor/editor.dart';
import 'package:ping_notes/pin/app/notebook_paper.dart';
import 'package:ping_notes/pin/app/notebook_screen.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_card_title.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/sync_badge.dart';

class PreviewCard extends StatefulWidget {
  new({
    required this.filePath,
    required this.toggleSelection,
    required this.selected,
    required this.isAnythingSelected,
  }) : super(key: ValueKey('PreviewCard$filePath'));

  final String filePath;
  final bool selected;
  final bool isAnythingSelected;
  final void Function(String, bool) toggleSelection;

  @override
  State<PreviewCard> createState() => _PreviewCardState();
}

class _PreviewCardState extends State<PreviewCard> {
  final expanded = ValueNotifier(false);
  final thumbnail = _ThumbnailState();

  @override
  void initState() {
    fileWriteSubscription = FileManager.fileWriteStream.stream.listen(
      fileWriteListener,
    );

    expanded.value = widget.selected;
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    // Pin: notebooks keep their preview inside the notebook folder.
    final imageFile = PinLibrary.isNotebookPath(widget.filePath)
        ? PinLibrary.thumbnailFile(widget.filePath)
        : FileManager.getFile('${widget.filePath}${Editor.extension}.p');
    if (isThisATest) {
      // Avoid FileImages in tests
      thumbnail.image = imageFile.existsSync()
          ? MemoryImage(imageFile.readAsBytesSync())
          : null;
    } else {
      thumbnail.image = FileImage(imageFile);
    }
  }

  @override
  void didUpdateWidget(PreviewCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Ping: what unselects all the cards may leave them where they are.
    expanded.value = widget.selected;
  }

  StreamSubscription? fileWriteSubscription;
  void fileWriteListener(FileOperation event) {
    if (event.filePath != widget.filePath) return;
    if (event.type == .delete) {
      thumbnail.image = null;
    } else if (event.type == .write) {
      thumbnail.image?.evict();
      thumbnail.markAsChanged();
    } else {
      throw Exception('Unknown file operation type: ${event.type}');
    }
  }

  void _toggleCardSelection() {
    expanded.value = !expanded.value;
    widget.toggleSelection(widget.filePath, expanded.value);
  }

  Timer? _refreshThumbnailTimer;
  void _refreshThumbnailAfterDelay() {
    _refreshThumbnailTimer?.cancel();
    _refreshThumbnailTimer = Timer(const Duration(milliseconds: 500), () {
      thumbnail.image?.evict();
      thumbnail.markAsChanged();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final transitionDuration = Duration(
      milliseconds: disableAnimations ? 0 : 300,
    );
    final invert = theme.brightness == .dark && stows.editorAutoInvert.value;

    final borderWidth = MediaQuery.highContrastOf(context)
        ? kPingBorderWidthAccessible
        : kPingBorderWidthInaccessible;

    final Widget card = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.isAnythingSelected ? _toggleCardSelection : null,
        // Pin: its notebooks have a menu, with the selection in it.
        onSecondaryTapUp: (details) =>
            !widget.isAnythingSelected &&
                PinLibrary.isNotebookPath(widget.filePath)
            ? showNotebookCardMenu(
                context,
                global: details.globalPosition,
                path: widget.filePath,
                onSelect: _toggleCardSelection,
              )
            : _toggleCardSelection(),
        onLongPress: _toggleCardSelection,
        child: Column(
          mainAxisSize: stows.homeLayout.value.fillVertical ? .max : .min,
          children: [
            Flexible(
              fit: stows.homeLayout.value.fillVertical ? .tight : .loose,
              child: Stack(
                children: [
                  Positioned.fill(
                    top: kPingCardRadius,
                    left: borderWidth,
                    right: borderWidth,
                    child: ColoredBox(
                      color: InnerCanvas.defaultBackgroundColor.withInversion(
                        invert,
                      ),
                    ),
                  ),
                  ListenableBuilder(
                    listenable: thumbnail,
                    builder: (context, _) => AnimatedSwitcher(
                      duration: const Duration(milliseconds: 300),
                      child: ConstrainedBox(
                        key: ValueKey(thumbnail.updateCount),
                        constraints: const BoxConstraints(
                          minWidth: double.infinity,
                          minHeight: 100,
                        ),
                        child: Padding(
                          padding: EdgeInsets.only(
                            top: borderWidth,
                            left: borderWidth,
                            right: borderWidth,
                          ),
                          child: ClipRRect(
                            borderRadius: .only(
                              topLeft: .circular(kPingCardRadius - borderWidth),
                              topRight: .circular(
                                kPingCardRadius - borderWidth,
                              ),
                            ),
                            child: InvertWidget(
                              invert: invert,
                              child: thumbnail.doesImageExist
                                  ? Image(
                                      image: thumbnail.image!,
                                      alignment: .topCenter,
                                      fit: .cover,
                                    )
                                  : const _FallbackThumbnail(),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: SyncCardMark(path: widget.filePath), // Pin
                  ),
                  Positioned.fill(
                    left: -1,
                    top: -1,
                    right: -1,
                    bottom: -1,
                    child: ValueListenableBuilder(
                      valueListenable: expanded,
                      builder: (context, expanded, child) => AnimatedOpacity(
                        opacity: expanded ? 1 : 0,
                        duration: const Duration(milliseconds: 200),
                        child: IgnorePointer(
                          ignoring: !expanded,
                          child: child!,
                        ),
                      ),
                      child: GestureDetector(
                        onTap: _toggleCardSelection,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: .topCenter,
                              end: .bottomCenter,
                              colors: [
                                colorScheme.surface.withValues(alpha: 0.2),
                                colorScheme.surface.withValues(alpha: 0.8),
                                colorScheme.surface.withValues(alpha: 1),
                              ],
                            ),
                          ),
                          child: ColoredBox(
                            color: colorScheme.primary.withValues(alpha: 0.05),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const .all(8),
              // Pin: name plus a "Pin" / "Saber" label.
              child: PinCardTitle(filePath: widget.filePath),
            ),
          ],
        ),
      ),
    );

    return ValueListenableBuilder(
      valueListenable: expanded,
      builder: (context, expanded, _) {
        return OpenContainer(
          clipBehavior: Clip.none,
          closedColor: colorScheme.surface,
          closedShape: RoundedRectangleBorder(
            side: BorderSide(
              color: expanded
                  ? colorScheme.primary
                  : colorScheme.onSurface.withValues(alpha: 0.12),
              width: borderWidth,
            ),
            borderRadius: const .all(.circular(kPingCardRadius)),
          ),
          closedElevation: 0,
          closedBuilder: (context, action) => card,
          openColor: colorScheme.surface,
          openBuilder: (context, action) =>
              PinLibrary.isNotebookPath(widget.filePath)
              ? PinNotebookScreen(path: widget.filePath) // Pin
              : Editor(path: widget.filePath),
          transitionDuration: transitionDuration,
          routeSettings: RouteSettings(
            name: PinLibrary.isNotebookPath(widget.filePath)
                ? PinRoutes.notebookPath(widget.filePath) // Pin
                : RoutePaths.editFilePath(widget.filePath),
          ),
          onClosed: (_) => _refreshThumbnailAfterDelay(),
        );
      },
    );
  }

  @override
  void dispose() {
    _refreshThumbnailTimer?.cancel();
    fileWriteSubscription?.cancel();
    super.dispose();
  }
}

class const _FallbackThumbnail() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: InnerCanvas.defaultBackgroundColor,
      child: Center(
        child: Text(
          t.home.noPreviewAvailable,
          style: TextTheme.of(context).bodyMedium?.copyWith(
            color: Stroke.defaultColor.withValues(alpha: 0.7),
            fontStyle: FontStyle.italic,
          ),
          textAlign: .center,
        ),
      ),
    );
  }
}

class _ThumbnailState extends ChangeNotifier {
  var updateCount = 0;
  ImageProvider? _image;

  void markAsChanged() {
    ++updateCount;
    notifyListeners();
  }

  ImageProvider? get image => _image;
  set image(ImageProvider? image) {
    _image = image;
    markAsChanged();
  }

  bool get doesImageExist => switch (image) {
    (final FileImage fileImage) => fileImage.file.existsSync(),
    null => false,
    _ => true,
  };
}
