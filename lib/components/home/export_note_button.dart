import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_speed_dial/flutter_speed_dial.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/theming/adaptive_circular_progress_indicator.dart';
import 'package:ping_notes/data/editor/editor_core_info.dart';
import 'package:ping_notes/data/editor/editor_exporter.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/i18n/strings.g.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/app/share_notebook.dart';

class ExportNoteButton extends StatefulWidget {
  const new({super.key, required this.selectedFiles});

  final List<String> selectedFiles;

  @override
  State<ExportNoteButton> createState() => _ExportNoteButtonState();
}

class _ExportNoteButtonState extends State<ExportNoteButton> {
  final ValueNotifier<bool> isDialOpen = ValueNotifier(false);
  var _currentlyExporting = false;

  bool get _hasPinNotebook =>
      widget.selectedFiles.any(PinLibrary.isNotebookPath); // Pin

  Future exportFile(List<String> selectedFiles, bool exportPdf) async {
    setState(() => _currentlyExporting = true);

    final files = <ArchiveFile>[];
    for (final filePath in selectedFiles) {
      final coreInfo = await EditorCoreInfo.loadFromFilePath(filePath);
      if (!mounted) break;

      final fileNameWithoutExtension = coreInfo.filePath.substring(
        coreInfo.filePath.lastIndexOf('/') + 1,
      );

      if (exportPdf) {
        final pdfDoc = await EditorExporter.generatePdf(coreInfo, context);
        final pdfBytes = await pdfDoc.save();
        files.add(
          ArchiveFile(
            '$fileNameWithoutExtension.pdf',
            pdfBytes.length,
            pdfBytes,
          ),
        );
      } else {
        final sba = await coreInfo.saveToSba(currentPageIndex: null);
        files.add(
          ArchiveFile('$fileNameWithoutExtension.sba', sba.length, sba),
        );
      }
    }

    if (!mounted) return;
    if (selectedFiles.length == 1) {
      await FileManager.exportFile(
        files.single.name,
        files.single.content,
        context: context,
      );
    } else if (selectedFiles.length > 1) {
      final archive = Archive();
      for (final archiveFile in files) {
        archive.addFile(archiveFile);
      }
      await FileManager.exportFile(
        '${files.first.name}.zip',
        Uint8List.fromList(ZipEncoder().encode(archive)),
        context: context,
      );
    }

    setState(() => _currentlyExporting = false);
  }

  @override
  Widget build(BuildContext context) {
    // Ping: a notebook is given away as its file.
    if (widget.selectedFiles.isNotEmpty &&
        widget.selectedFiles.every(PinLibrary.isNotebookPath)) {
      return IconButton(
        padding: .zero,
        tooltip: 'Share',
        icon: const Icon(Icons.share),
        onPressed: () => ShareNotebook.share(context, widget.selectedFiles),
      );
    }
    return SpeedDial(
      spacing: 3,
      mini: true,
      openCloseDial: isDialOpen,
      childPadding: const .all(5),
      spaceBetweenChildren: 4,
      switchLabelPosition: Directionality.of(context) == .rtl,
      dialRoot: (context, open, toggleChildren) {
        return _currentlyExporting
            ? AdaptiveCircularProgressIndicator.textStyled()
            : IconButton(
                padding: .zero,
                // Ping: these are for the notes of Saber.
                tooltip: _hasPinNotebook
                    ? 'Share notebooks and Saber notes separately'
                    : t.home.tooltips.exportNote,
                onPressed: _hasPinNotebook ? null : toggleChildren,
                icon: const Icon(Icons.share),
              );
      },
      children: [
        SpeedDialChild(
          child: const Icon(CupertinoIcons.doc_text),
          label: 'PDF',
          onTap: () => exportFile(widget.selectedFiles, true),
        ),
        SpeedDialChild(
          child: const Icon(Icons.note),
          label: 'SBA',
          onTap: () => exportFile(widget.selectedFiles, false),
        ),
      ],
    );
  }
}
