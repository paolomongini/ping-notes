import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:saber/pin/import/new_notebook.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/storage/notebook_directory.dart';

/// Reads the size in points of every page of a PDF.
typedef PdfPageSizeReader = Future<List<PageSize>> Function(File pdf);

/// Page sizes as pdfium sees them (rotation applied).
Future<List<PageSize>> readPdfPageSizes(File pdf) async {
  final document = await PdfDocument.openFile(pdf.path);
  try {
    return [
      for (final page in document.pages) PageSize(page.width, page.height),
    ];
  } finally {
    await document.dispose();
  }
}

/// Creates a notebook from [pdf]: one Pin page per PDF page, at the PDF
/// page's own size, drawing that page as vectors. The PDF is stored once in
/// the notebook's assets; the original file is not touched.
Future<NotebookDirectory> importPdf({
  required File pdf,
  required Directory parent,
  String? title,
  PdfPageSizeReader readSizes = readPdfPageSizes,
}) async {
  final sizes = await readSizes(pdf);
  if (sizes.isEmpty) throw FormatException('PDF has no pages: ${pdf.path}');
  return createNotebook(
    parent: parent,
    title: title ?? p.basenameWithoutExtension(pdf.path),
    build: (staging) async {
      final asset = await staging.putAsset(await pdf.readAsBytes(), 'pdf');
      return (
        pages: [
          for (final (index, size) in sizes.indexed)
            PageData(
              id: PinId.page(),
              size: size,
              background: PdfBackground(asset: asset, page: index),
            ),
        ],
        settings: const <String, Object?>{},
      );
    },
  );
}
