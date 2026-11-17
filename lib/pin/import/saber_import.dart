import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bson/bson.dart';
import 'package:fixnum/fixnum.dart';
import 'package:path/path.dart' as p;
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/pin/elements/image/image_element.dart';
import 'package:saber/pin/elements/markdown/markdown_element.dart';
import 'package:saber/pin/elements/pin_element.dart';
import 'package:saber/pin/elements/stroke/stroke_element.dart';
import 'package:saber/pin/import/quill_to_markdown.dart';
import 'package:saber/pin/model/geometry.dart';
import 'package:saber/pin/model/manifest.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/model/pin_id.dart';
import 'package:saber/pin/storage/notebook_directory.dart';

/// What an import kept and what it could not.
final class SaberImportReport {
  var pages = 0;
  var strokes = 0;
  var images = 0;
  var pdfPages = 0;
  var textBlocks = 0;

  /// Text formatting Markdown cannot express (colors, sizes, …).
  final lostTextFormatting = <String>{};

  /// Images that were cropped in Saber; shown uncropped for now.
  var croppedImages = 0;

  /// Non-PDF background images, turned into an ordinary image on the page.
  var backgroundImages = 0;

  /// Strokes with an unknown shape, skipped.
  var skippedStrokes = 0;

  bool get isLossless =>
      lostTextFormatting.isEmpty &&
      croppedImages == 0 &&
      backgroundImages == 0 &&
      skippedStrokes == 0;
}

/// Saber's page width (its default width, also used for PDF pages).
const _saberPageWidth = 1000.0;

/// Converts a Saber note, as produced by [EditorCoreInfo.toJson] (the
/// normalized current format, whatever version the file was), into Pin pages
/// written to [notebook].
///
/// [assetBytes] returns the bytes of Saber asset number `i`.
class SaberConverter {
  new({required this.notebook, required this.assetBytes});

  final NotebookDirectory notebook;
  final Future<List<int>> Function(int index) assetBytes;
  final report = SaberImportReport();

  final _assetNames = <int, String>{};

  Future<List<PageData>> convert(Map<String, Object?> note) async {
    final pattern = note['p'] as String? ?? PatternBackground.none;
    final color = _int(note['b']);
    return [
      for (final page in (note['z'] as List? ?? const []).cast<Map>())
        await _convertPage(
          page.cast<String, Object?>(),
          PatternBackground(pattern: pattern, color: color),
        ),
    ];
  }

  /// Notebook settings carried over from the note (line spacing), scaled
  /// like a normal page.
  Map<String, Object?> settings(Map<String, Object?> note) => {
    if (note['l'] case final num lineHeight)
      'lineHeight': lineHeight * _a4Scale,
    if (note['lt'] case final num lineThickness)
      'lineThickness': lineThickness * _a4Scale,
  };

  static const _a4Scale = 595.2756 / _saberPageWidth;

  Future<PageData> _convertPage(
    Map<String, Object?> page,
    PatternBackground patternBackground,
  ) async {
    report.pages++;
    final width = _double(page['w']) ?? _saberPageWidth;
    final height = _double(page['h']) ?? _saberPageWidth * 1.4;
    final background = (page['b'] as Map?)?.cast<String, Object?>();
    final isPdf = background?['e'] == '.pdf';

    // PDF pages go back to the PDF's own size in points; other pages map
    // Saber's 1000-unit width to the width of an A4 sheet.
    final naturalWidth = _double(background?['nw']) ?? 0;
    final scale = isPdf && naturalWidth > 0 ? naturalWidth / width : _a4Scale;

    final elements = <PinElement>[];
    PageBackground pageBackground = patternBackground;
    if (background != null) {
      if (isPdf) {
        report.pdfPages++;
        pageBackground = PdfBackground(
          asset: await _asset(background),
          page: _int(background['pdfi']) ?? 0,
        );
      } else {
        report.backgroundImages++;
        elements.add(await _image(background, scale));
      }
    }

    for (final image in (page['i'] as List? ?? const []).cast<Map>()) {
      elements.add(await _image(image.cast<String, Object?>(), scale));
    }

    final quill = page['q'];
    if (quill is List && quill.isNotEmpty) {
      final conversion = quillToMarkdown(quill);
      report.lostTextFormatting.addAll(conversion.lost);
      if (conversion.markdown.trim().isNotEmpty) {
        report.textBlocks++;
        elements.add(
          MarkdownElement(
            id: PinId.element(),
            layout: MarkdownLayout.flow,
            source: conversion.markdown,
          ),
        );
      }
    }

    for (final stroke in (page['s'] as List? ?? const []).cast<Map>()) {
      final element = _stroke(stroke.cast<String, Object?>(), scale);
      if (element == null) {
        report.skippedStrokes++;
      } else {
        report.strokes++;
        elements.add(element);
      }
    }

    return PageData(
      id: PinId.page(),
      size: PageSize(width * scale, height * scale),
      background: pageBackground,
      elements: elements,
    );
  }

  StrokeElement? _stroke(Map<String, Object?> json, double scale) {
    final shapeKind = json['shape'];
    StrokeShape? shape;
    switch (shapeKind) {
      case null:
        break;
      case 'circle':
        shape = CircleShape(
          cx: _double(json['cx'])! * scale,
          cy: _double(json['cy'])! * scale,
          radius: _double(json['r'])! * scale,
        );
      case 'rect':
        shape = RectShape(
          PinRect(
            _double(json['rl'])! * scale,
            _double(json['rt'])! * scale,
            _double(json['rw'])! * scale,
            _double(json['rh'])! * scale,
          ),
        );
      default:
        return null;
    }

    final points = <double>[];
    for (final point in json['p'] as List? ?? const []) {
      final xyp = _pointValues(point);
      points
        ..add(xyp[0] * scale)
        ..add(xyp[1] * scale)
        ..add(xyp.length > 2 ? xyp[2] : double.nan);
    }

    return StrokeElement(
      id: PinId.element(),
      tool:
          json['ty'] as String? ?? (shape == null ? 'fountainPen' : 'ShapePen'),
      color: _int(json['c']) ?? 0xff000000,
      // perfect_freehand's default size as configured by Saber.
      size: (_double(json['s']) ?? 10) * scale,
      pressure: json['pe'] as bool? ?? true,
      pen: _penOptions(json),
      shape: shape,
      points: Float32List.fromList(points),
    );
  }

  /// Saber stores perfect_freehand options with short keys, omitting
  /// defaults. Pin stores every value with a readable key.
  static Map<String, Object?> _penOptions(Map<String, Object?> json) => {
    'thinning': _double(json['t']) ?? 0.5,
    'smoothing': _double(json['sm']) ?? 0,
    'streamline': _double(json['sl']) ?? 0.5,
    'simulatePressure': json['sp'] as bool? ?? true,
    'taperStart': _double(json['ts']),
    'taperEnd': _double(json['te']),
    'capStart': json['cs'] as bool? ?? true,
    'capEnd': json['ce'] as bool? ?? true,
  };

  static List<double> _pointValues(Object? point) => switch (point) {
    final BsonBinary binary => Float32List.sublistView(
      Uint8List.fromList(binary.byteList),
    ).toList(),
    final List<Object?> list => [for (final v in list) (v! as num).toDouble()],
    final Map<Object?, Object?> map => [
      _double(map['x'])!,
      _double(map['y'])!,
      ?_double(map['p']),
    ],
    _ => throw FormatException('Unknown point: $point'),
  };

  Future<ImageElement> _image(Map<String, Object?> json, double scale) async {
    report.images++;
    final saber = <String, Object?>{
      for (final key in ['sx', 'sy', 'sw', 'sh', 'nw', 'nh'])
        if (json[key] != null) key: json[key],
      if (json['v'] == false) 'invertible': false,
      if (json['f'] != null) 'fit': json['f'],
    };
    if (_isCropped(json)) report.croppedImages++;
    return ImageElement(
      id: PinId.element(),
      asset: await _asset(json),
      rect: PinRect(
        (_double(json['x']) ?? 0) * scale,
        (_double(json['y']) ?? 0) * scale,
        (_double(json['w']) ?? 0) * scale,
        (_double(json['h']) ?? 0) * scale,
      ),
      extra: saber.isEmpty ? const {} : {'saber': saber},
    );
  }

  /// Saber always stores the source rectangle; it is a crop only when it is
  /// not the whole image.
  static bool _isCropped(Map<String, Object?> json) {
    final sx = _double(json['sx']) ?? 0;
    final sy = _double(json['sy']) ?? 0;
    final sw = _double(json['sw']);
    final sh = _double(json['sh']);
    final nw = _double(json['nw']);
    final nh = _double(json['nh']);
    return sx != 0 ||
        sy != 0 ||
        (sw != null && nw != null && (sw - nw).abs() > 0.5) ||
        (sh != null && nh != null && (sh - nh).abs() > 0.5);
  }

  Future<String> _asset(Map<String, Object?> json) async {
    final index = _int(json['a']);
    if (index == null) throw FormatException('Image without asset: $json');
    final cached = _assetNames[index];
    if (cached != null) return cached;
    final extension = (json['e'] as String? ?? '.bin').replaceFirst('.', '');
    final bytes = Uint8List.fromList(await assetBytes(index));
    return _assetNames[index] = await notebook.putAsset(bytes, extension);
  }

  static double? _double(Object? value) => (value as num?)?.toDouble();

  static int? _int(Object? value) => switch (value) {
    final int v => v,
    final Int64 v => v.toInt(),
    _ => null,
  };
}

/// Imports a loaded Saber note as a new notebook `<parent>/<title>.pin`
/// (or `<title> (2).pin`, … if that exists). The original is not touched.
///
/// The notebook is written to a temporary folder and renamed into place at
/// the end, so an interrupted import never leaves a half-made notebook.
Future<(NotebookDirectory, SaberImportReport)> importSaberNote({
  required EditorCoreInfo note,
  required String title,
  required Directory parent,
}) async {
  final (json, assets) = note.toJson();
  final temp = Directory(
    p.join(parent.path, '.${PinId.generate('import')}.tmp'),
  );
  try {
    final staging = await NotebookDirectory.prepare(temp);
    final converter = SaberConverter(
      notebook: staging,
      assetBytes: assets.getBytes,
    );
    final pages = await converter.convert(json);
    final files = {
      for (final page in pages) page.id: await staging.writePage(page),
    };
    await staging.commit(
      Manifest(
        id: PinId.notebook(),
        title: title,
        chapters: [
          Chapter(
            id: PinId.chapter(),
            title: title,
            items: [for (final page in pages) PageRef(page.id)],
          ),
        ],
        pages: {
          for (final page in pages)
            page.id: PageEntry(file: files[page.id]!, size: page.size),
        },
        settings: converter.settings(json),
      ),
    );

    final target = _uniqueFolder(parent, title);
    await temp.rename(target.path);
    return (NotebookDirectory(target), converter.report);
  } catch (_) {
    if (temp.existsSync()) await temp.delete(recursive: true);
    rethrow;
  }
}

Directory _uniqueFolder(Directory parent, String title) {
  final base = safeFolderName(title);
  for (var n = 1; ; n++) {
    final name = n == 1 ? base : '$base ($n)';
    final dir = Directory(
      p.join(parent.path, '$name${NotebookDirectory.extension}'),
    );
    if (!dir.existsSync()) return dir;
  }
}

/// A folder name that is valid on every platform Pin runs on: characters
/// Windows or POSIX forbid become `_`, Windows device names get a suffix,
/// and the name stays well under the 255-byte limit. The notebook's real
/// title is kept in its manifest.
String safeFolderName(String title) {
  var name = title
      .replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), '_')
      .trim()
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty) name = 'Quaderno';
  if (RegExp(
    r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)',
    caseSensitive: false,
  ).hasMatch(name)) {
    name = '${name}_';
  }
  // Leave room for " (99).pin" within 255 bytes.
  while (utf8.encode(name).length > 200) {
    name = String.fromCharCodes(name.runes.take(name.runes.length - 1));
  }
  return name;
}
