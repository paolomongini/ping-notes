import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/pin/app/pin_app.dart';
import 'package:saber/pin/app/pin_library.dart';
import 'package:saber/pin/import/new_notebook.dart';
import 'package:saber/pin/import/pdf_import.dart';
import 'package:saber/pin/import/saber_import.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/storage/notebook_directory.dart';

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
      notebook = await importPdf(pdf: File(filePath), parent: parent);
    } else if (lower.endsWith('.sbn') ||
        lower.endsWith('.sbn2') ||
        lower.endsWith('.sba')) {
      // A note already in the Saber library is read where it is. One from
      // elsewhere first goes through Saber's own import, which copies it
      // (and its assets) into the library. The picked file is never touched.
      final docs = FileManager.documentsDirectory;
      final inLibrary = p.isWithin(docs, filePath) && !lower.endsWith('.sba');
      final String? saberPath = inLibrary
          ? PinLibrary.saberPath(p.withoutExtension(filePath), from: docs)
          : await FileManager.importFile(filePath, '$folder/');
      if (saberPath == null) return;
      final note = await EditorCoreInfo.loadFromFilePath(saberPath);
      final (imported, report) = await importSaberNote(
        note: note,
        title: p.basename(saberPath),
        parent: parent,
      );
      notebook = imported;
      final losses = [
        if (report.lostTextFormatting.isNotEmpty)
          'formattazione del testo (${report.lostTextFormatting.join(', ')})',
        if (report.croppedImages > 0)
          '${report.croppedImages} ritagli di immagini',
        if (report.backgroundImages > 0)
          '${report.backgroundImages} sfondi immagine (diventati immagini)',
        if (report.skippedStrokes > 0)
          '${report.skippedStrokes} tratti di forma sconosciuta',
      ];
      if (losses.isNotEmpty) {
        warning =
            'Importato. Non si sono potuti conservare: ${losses.join('; ')}.';
      }
    } else {
      messenger.showSnackBar(
        const SnackBar(content: Text('Scegli un PDF o una nota di Saber.')),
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
    messenger.showSnackBar(SnackBar(content: Text('Import non riuscito: $e')));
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
      title: 'Nuovo quaderno',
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
      SnackBar(content: Text('Non riesco a creare il quaderno: $e')),
    );
  }
}
