import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/data/editor/editor_core_info.dart';
import 'package:ping_notes/data/file_manager/file_manager.dart';
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_library.dart';
import 'package:ping_notes/pin/import/new_notebook.dart';
import 'package:ping_notes/pin/import/pdf_import.dart';
import 'package:ping_notes/pin/import/saber_import.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';
import 'package:ping_notes/pin/paper/paper_dialog.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';

/// Lets the user pick a PDF or a Saber note and imports it as a new Pin
/// notebook in the folder [path] (relative to the documents folder), then
/// opens it.
Future<void> pinImportFromPicker(BuildContext context, String? path) async {
  final picked = await FilePicker.pickFile(type: FileType.any);
  final filePath = picked?.path;
  if (filePath == null || !context.mounted) return;

  final folder = path ?? '/';
  final parent = Directory(
    p.join(FileManager.documentsDirectory, folder.replaceFirst('/', '')),
  );
  final messenger = ScaffoldMessenger.of(context);
  final lower = filePath.toLowerCase();

  try {
    final NotebookDirectory notebook;
    String? warning;
    if (lower.endsWith('.pdf')) {
      final chosen = await askImportPaper(context);
      if (chosen == null) return;
      notebook = await importPdf(
        pdf: File(filePath),
        parent: parent,
        paper: chosen.paper,
        overPdf: chosen.overPdf,
        text: chosen.text,
      );
    } else if (lower.endsWith('.sbn') ||
        lower.endsWith('.sbn2') ||
        lower.endsWith('.sba')) {
      // A note already in the Saber library is read where it is. One from
      // elsewhere first goes through Saber's own import, which copies it
      // (and its assets) into the library. The picked file is never touched.
      final docs = FileManager.documentsDirectory;
      final inLibrary = p.isWithin(docs, filePath) && !lower.endsWith('.sba');
      final String? libraryPath = inLibrary
          ? PinLibrary.libraryPath(p.withoutExtension(filePath), from: docs)
          : await FileManager.importFile(filePath, '$folder/');
      if (libraryPath == null) return;
      final note = await EditorCoreInfo.loadFromFilePath(libraryPath);
      final (imported, report) = await importSaberNote(
        note: note,
        title: p.basename(libraryPath),
        parent: parent,
      );
      notebook = imported;
      final losses = [
        if (report.lostTextFormatting.isNotEmpty)
          'text formatting (${report.lostTextFormatting.join(', ')})',
        if (report.croppedImages > 0) '${report.croppedImages} image crops',
        if (report.backgroundImages > 0)
          '${report.backgroundImages} background images (now plain images)',
        if (report.skippedStrokes > 0)
          '${report.skippedStrokes} strokes of an unknown shape',
      ];
      if (losses.isNotEmpty) {
        warning = 'Imported. These could not be kept: ${losses.join('; ')}.';
      }
    } else {
      messenger.showSnackBar(
        const SnackBar(content: Text('Choose a PDF or a Saber note.')),
      );
      return;
    }

    await PinLibrary.updateThumbnail(notebook);
    if (warning != null) {
      messenger.showSnackBar(SnackBar(content: Text(warning)));
    }
    if (!context.mounted) return;
    context.push(
      PinRoutes.notebookPath(PinLibrary.relativePath(notebook.root)),
    );
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Import failed: $e')));
  }
}

/// Creates an empty Pin notebook (one blank A4 page) in the folder [path]
/// and opens it, ready to write or draw.
Future<void> pinCreateNotebook(BuildContext context, String? path) async {
  final folder = path ?? '/';
  final parent = Directory(
    p.join(FileManager.documentsDirectory, folder.replaceFirst('/', '')),
  );
  final messenger = ScaffoldMessenger.of(context);
  try {
    final notebook = await createNotebook(
      parent: parent,
      title: 'New notebook',
      build: (_) async => (
        pages: [PageData(id: PinId.generate('pg'), size: PageSize.a4Portrait)],
        settings: <String, Object?>{},
      ),
    );
    if (!context.mounted) return;
    context.push(
      PinRoutes.notebookPath(PinLibrary.relativePath(notebook.root)),
    );
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text('Cannot create the notebook: $e')),
    );
  }
}
