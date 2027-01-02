import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/elements/ink_element.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';

/// The notebook [manifest] as one Markdown text, to read it without the app.
///
/// Chapters are headings, pages follow one another, and what is fastened to a
/// page (sheets, post-its) is a block after it. Ink is only mentioned.
/// [link] says where a PDF or an image is. [readPage] may throw: that page is
/// then said to be unreadable.
Future<String> notebookMarkdown(
  Manifest manifest, {
  required Future<PageData> Function(String id) readPage,
  required String Function(String asset) link,
}) async {
  final out = <String>['# ${manifest.title}'];
  final shown = <String>{};
  var number = 0;

  Future<List<String>> page(String id, String name) async {
    shown.add(id);
    final blocks = <String>[];
    try {
      final data = await readPage(id);
      if (data.background case PdfBackground(:final asset, :final page)) {
        blocks.add('*[$name: page ${page + 1} of a PDF](${link(asset)})*');
      }
      blocks.addAll(_blocks(data, link));
      if (data.elements.any((element) => element is InkElement)) {
        blocks.add('*[$name has handwriting or drawings]*');
      }
    } on Object {
      blocks.add('*[$name cannot be read]*');
    }
    for (final Attachment(:pageId, :isPostIt, :isSheet)
        in manifest.attachments[id] ?? const <Attachment>[]) {
      // Something damaged may be fastened to itself.
      if (!isPostIt && !isSheet || shown.contains(pageId)) continue;
      final kind = isPostIt ? 'Post-it' : 'Sheet';
      final inside = await page(pageId, kind);
      blocks.add(
        [
          '> [!note] $kind',
          for (final line in inside.join('\n\n').split('\n'))
            '> $line'.trimRight(),
        ].join('\n'),
      );
    }
    return blocks;
  }

  Future<void> write(Chapter chapter, int level) async {
    out.add('${'#' * level.clamp(1, 6)} ${chapter.title}');
    for (final item in chapter.items) {
      switch (item) {
        case PageRef(:final pageId):
          out.addAll(await page(pageId, 'Page ${++number}'));
        case final Chapter inner:
          await write(inner, level + 1);
      }
    }
  }

  final only = manifest.chapters.length == 1 ? manifest.chapters.single : null;
  for (final each in manifest.chapters) {
    await write(each, 2);
  }
  // A new notebook has one chapter with its own name: said once.
  if (only != null && only.title == manifest.title) out.removeAt(1);
  return '${out.join('\n\n')}\n';
}

/// The texts and images of a page: its main text, then the blocks from top
/// to bottom.
Iterable<String> _blocks(PageData page, String Function(String) link) {
  final placed = <({double x, double y, String text})>[];
  for (final element in page.elements) {
    switch (element) {
      case MarkdownElement(:final source, :final rect):
        if (source.trim().isEmpty) continue;
        placed.add((
          x: rect?.x ?? 0,
          y: rect?.y ?? double.negativeInfinity,
          text: source.trim(),
        ));
      case ImageElement(:final asset, :final rect):
        placed.add((x: rect.x, y: rect.y, text: '![](${link(asset)})'));
      default:
    }
  }
  placed.sort((a, b) => a.y == b.y ? a.x.compareTo(b.x) : a.y.compareTo(b.y));
  return placed.map((block) => block.text);
}
