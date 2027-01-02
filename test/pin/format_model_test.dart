import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ping_notes/pin/elements/image/image_element.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/elements/stroke/stroke_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/model/pin_id.dart';

/// JSON as it comes back from disk (no Dart-side typed lists or objects).
Json roundTripJson(Json json) => jsonDecode(jsonEncode(json)) as Json;

PinElement roundTrip(PinElement element) =>
    standardElements.decode(roundTripJson(element.toJson()));

StrokeElement sampleStroke() => StrokeElement(
  id: PinId.element(),
  tool: 'fountainPen',
  color: 0xff1a1a1a,
  size: 2.5,
  points: Float32List.fromList([10, 20, 0.5, 11.25, 21.5, 0.75, -3, 900, 1]),
);

void main() {
  group('PinId', () {
    test('has the prefix and 26 base32 characters', () {
      final id = PinId.page();
      expect(id, matches(RegExp(r'^pg_[a-z2-7]{26}$')));
    });

    test('does not repeat', () {
      final ids = {for (var i = 0; i < 10000; i++) PinId.element()};
      expect(ids, hasLength(10000));
    });
  });

  group('elements', () {
    test('stroke round-trips exactly, points included', () {
      final stroke = sampleStroke();
      final back = roundTrip(stroke) as StrokeElement;
      expect(back.id, stroke.id);
      expect(back.tool, 'fountainPen');
      expect(back.color, 0xff1a1a1a);
      expect(back.size, 2.5);
      expect(back.points, stroke.points);
      expect(back.toJson(), stroke.toJson());
    });

    test('stroke color is written as #AARRGGBB', () {
      expect(sampleStroke().toJson()['color'], '#ff1a1a1a');
    });

    test('stroke points that are not triplets: rejected, element kept', () {
      final json = sampleStroke().toJson()
        ..['points'] = base64Encode(Uint8List(8));
      expect(() => StrokeElement.fromJson(json), throwsFormatException);
      final element = standardElements.decode(json);
      expect(element, isA<UnknownElement>());
      expect(element.toJson(), json);
    });

    test('image round-trips', () {
      final image = ImageElement(
        id: PinId.element(),
        asset: '${'a' * 64}.png',
        rect: const PinRect(40, 300, 200, 150),
      );
      final back = roundTrip(image) as ImageElement;
      expect(back.asset, image.asset);
      expect(back.rect, image.rect);
    });

    test('markdown flow and free round-trip', () {
      final flow = MarkdownElement(
        id: PinId.element(),
        layout: MarkdownLayout.flow,
        source: '# Limiti\n\nSia \$f\$ continua.',
      );
      final free = MarkdownElement(
        id: PinId.element(),
        layout: MarkdownLayout.free,
        source: r'$$\lim_{x \to 0} \frac{\sin x}{x} = 1$$',
        rect: const PinRect(620, 120, 180),
      );
      expect((roundTrip(flow) as MarkdownElement).source, flow.source);
      final freeBack = roundTrip(free) as MarkdownElement;
      expect(freeBack.layout, MarkdownLayout.free);
      expect(freeBack.rect, const PinRect(620, 120, 180));
    });

    test('markdown free without rect: rejected, element kept', () {
      final json = {
        'id': PinId.element(),
        'type': 'markdown',
        'v': 1,
        'layout': 'free',
        'source': 'x',
      };
      expect(() => MarkdownElement.fromJson(json), throwsFormatException);
      expect(standardElements.decode(json), isA<UnknownElement>());
    });

    test('unknown type is kept unchanged', () {
      final json = {
        'id': PinId.element(),
        'type': 'postit',
        'v': 3,
        'text': 'ricordati',
        'nested': {
          'a': [1, 2, 3],
        },
      };
      final element = standardElements.decode(json);
      expect(element, isA<UnknownElement>());
      expect(element.toJson(), json);
    });

    test('known type with a newer version is kept unchanged', () {
      final json = sampleStroke().toJson()
        ..['v'] = 99
        ..['futureField'] = true;
      final element = standardElements.decode(roundTripJson(json));
      expect(element, isA<UnknownElement>());
      expect(element.toJson(), roundTripJson(json));
    });

    test('unknown fields of a known type survive a round trip', () {
      final json = sampleStroke().toJson()..['futureField'] = {'x': 1};
      final back = standardElements.decode(roundTripJson(json));
      expect(back, isA<StrokeElement>());
      expect(back.toJson()['futureField'], {'x': 1});
    });

    test('a known type its decoder cannot read is kept unchanged', () {
      // e.g. a shape kind added by a newer Pin without bumping the version.
      final json = sampleStroke().toJson()
        ..['shape'] = {
          'kind': 'arrow',
          'from': [0, 0],
          'to': [1, 1],
        };
      final element = standardElements.decode(roundTripJson(json));
      expect(element, isA<UnknownElement>());
      expect(element.toJson(), roundTripJson(json));
    });

    test('unknown fields of shapes survive a round trip', () {
      final json = sampleStroke().toJson()
        ..['shape'] = {'kind': 'circle', 'cx': 1, 'cy': 2, 'r': 3, 'dash': 4};
      final back = standardElements.decode(roundTripJson(json));
      expect(back, isA<StrokeElement>());
      expect((back.toJson()['shape']! as Json)['dash'], 4);
    });

    test('element without id, type or v is rejected', () {
      expect(
        () => standardElements.decode({'type': 'stroke', 'v': 1}),
        throwsFormatException,
      );
    });
  });

  group('PageData', () {
    PageData samplePage() => PageData(
      id: PinId.page(),
      size: PageSize.a4Portrait,
      elements: [
        sampleStroke(),
        MarkdownElement(
          id: PinId.element(),
          layout: MarkdownLayout.flow,
          source: 'Ciao',
        ),
      ],
    );

    test('round-trips through bytes', () {
      final page = samplePage();
      final back = PageData.decode(page.encode(), standardElements);
      expect(back.toJson(), page.toJson());
      expect(back.contentHash, page.contentHash);
    });

    test('PDF background and flow continuation round-trip', () {
      final page = PageData(
        id: PinId.page(),
        size: PageSize.letterPortrait,
        background: PdfBackground(asset: '${'b' * 64}.pdf', page: 3),
        flowContinuation: PinId.element(),
      );
      final back = PageData.decode(page.encode(), standardElements);
      expect(back.background, page.background);
      expect(back.flowContinuation, page.flowContinuation);
      expect(back.size, PageSize.letterPortrait);
    });

    test('pattern background with color round-trips', () {
      final page = PageData(
        id: PinId.page(),
        size: PageSize.slide16x9,
        background: const PatternBackground(pattern: 'grid', color: 0xfffff8e1),
      );
      final back = PageData.decode(page.encode(), standardElements);
      expect(back.background, page.background);
    });

    test('distance between the lines: kept, missing or unreadable', () {
      PageData read(Json background) => PageData.fromJson(
        roundTripJson(samplePage().toJson()..['background'] = background),
        standardElements,
      );
      const paper = PatternBackground(
        pattern: 'college',
        spacing: 22.5,
        thickness: 0.7,
        margin: 60,
      );
      final page = samplePage().copyWith(background: paper);
      final back = PageData.decode(page.encode(), standardElements);
      expect(back.background, paper);
      expect(back.contentHash, page.contentHash);

      // Written before it existed: the file does not change.
      final old = read({'pattern': 'grid', 'color': null});
      expect((old.background as PatternBackground).spacing, isNull);
      expect(old.toJson()['background'], {'pattern': 'grid', 'color': null});

      for (final bad in ['wide', 0, -3, <Object?>[]]) {
        final json = {
          'pattern': 'grid',
          'color': null,
          'spacing': bad,
          'thickness': bad,
          'margin': 40,
        };
        final page = read(json);
        final paper = page.background as PatternBackground;
        expect(paper.spacing, isNull);
        expect(page.toJson()['background'], json);
        expect(paper.thickness, isNull);
        expect(paper.margin, 40);
        const dots = PatternBackground(pattern: 'dots', spacing: 12);
        expect(paper.withLinesOf(dots).toJson(), dots.toJson());
      }
    });

    test('paper over a PDF: kept, missing or unreadable', () {
      PageData read(Json background) => PageData.fromJson(
        roundTripJson(samplePage().toJson()..['background'] = background),
        standardElements,
      );
      const pdf = PdfBackground(
        asset: 'x.pdf',
        page: 2,
        over: PatternBackground(pattern: 'grid', spacing: 12),
      );
      final page = samplePage().copyWith(background: pdf);
      final back = PageData.decode(page.encode(), standardElements);
      expect(back.background, pdf);
      expect(back.contentHash, page.contentHash);
      for (final over in [
        null,
        'grid',
        {'image': 'a.png'},
      ]) {
        final json = {'pdf': 'x.pdf', 'page': 2, 'over': ?over};
        final page = read(json);
        final background = page.background as PdfBackground;
        expect(background.over, isNull);
        expect(page.toJson()['background'], json);
        expect(background.withOver(pdf.over), pdf);
        expect(background.withOver(null).toJson(), {'pdf': 'x.pdf', 'page': 2});
      }
    });

    test('hash is stable and changes with content', () {
      final page = samplePage();
      expect(page.contentHash, page.contentHash);
      expect(page.contentHash, hasLength(16));
      final changed = page.copyWith(elements: page.elements.sublist(1));
      expect(changed.contentHash, isNot(page.contentHash));
      expect(page.fileName, '${page.id}.${page.contentHash}.json');
    });

    test('one unreadable element does not hide the rest of the page', () {
      final json = samplePage().toJson();
      (json['elements']! as List).add({
        'id': 'el_bad',
        'type': 'stroke',
        'v': 1,
        'color': 'not a color',
      });
      final back = PageData.fromJson(roundTripJson(json), standardElements);
      expect(back.elements, hasLength(3));
      expect(back.elements.last, isA<UnknownElement>());
    });

    test('unknown background kinds and fields are kept unchanged', () {
      for (final background in [
        {'image': 'abc.png', 'fit': 'cover'},
        {'pattern': 'grid', 'color': null, 'spacing': 12},
        {
          'pdf': 'x.pdf',
          'page': 2,
          'crop': [0, 0, 1, 1],
        },
      ]) {
        final json = samplePage().toJson()..['background'] = background;
        final back = PageData.fromJson(roundTripJson(json), standardElements);
        expect(back.toJson()['background'], background);
      }
    });

    test('unknown page fields survive a round trip', () {
      final json = samplePage().toJson()..['futureField'] = 'x';
      final back = PageData.fromJson(roundTripJson(json), standardElements);
      expect(back.toJson()['futureField'], 'x');
    });
  });

  group('Manifest', () {
    Manifest sampleManifest() => Manifest(
      id: PinId.notebook(),
      title: 'Analisi 2',
      revision: 7,
      chapters: [
        Chapter(
          id: 'ch_1',
          title: 'Limiti',
          items: [
            const PageRef('pg_a'),
            Chapter(
              id: 'ch_2',
              title: 'Limiti notevoli',
              items: [
                const PageRef('pg_b'),
                Chapter(
                  id: 'ch_3',
                  title: 'Ancora più dentro',
                  items: [const PageRef('pg_c')],
                ),
              ],
            ),
            const PageRef('pg_d'),
          ],
        ),
        Chapter(id: 'ch_4', title: 'Derivate', items: [const PageRef('pg_e')]),
      ],
      pages: {
        for (final id in ['pg_a', 'pg_b', 'pg_c', 'pg_d', 'pg_e'])
          id: PageEntry(file: '$id.0000000000000000.json'),
      },
      bookmarks: [
        const Bookmark(id: 'bm_1', pageId: 'pg_c', title: 'Teorema', y: 310),
      ],
      settings: {'defaultPageSize': 'A4'},
    );

    test('round-trips with nested chapters', () {
      final manifest = sampleManifest();
      final back = Manifest.decode(manifest.encode());
      expect(back.toJson(), manifest.toJson());
    });

    test('lists pages in reading order through nested chapters', () {
      expect(sampleManifest().pageIds, [
        'pg_a',
        'pg_b',
        'pg_c',
        'pg_d',
        'pg_e',
      ]);
    });

    test('a consistent manifest has no problems', () {
      expect(sampleManifest().problems(), isEmpty);
    });

    test('reports missing, duplicate and unreferenced pages', () {
      final manifest = sampleManifest();
      final broken = manifest.copyWith(
        chapters: [
          ...manifest.chapters,
          Chapter(
            id: 'ch_5',
            title: 'Rotto',
            items: [const PageRef('pg_a'), const PageRef('pg_zz')],
          ),
        ],
        pages: {
          ...manifest.pages,
          'pg_orphan': const PageEntry(file: 'pg_orphan.x.json'),
        },
      );
      expect(broken.problems(), [
        'Page pg_a is listed twice',
        'Chapter references missing page pg_zz',
        'Page pg_orphan is in no chapter',
      ]);
    });

    test('conflict flag round-trips', () {
      final conflict = PageConflict(
        base: 'pg_b.0.json',
        versions: [
          PageVersion(
            file: 'pg_b.2.json',
            device: 'iPad',
            time: DateTime.utc(2027, 1, 2, 3),
          ),
        ],
        doubts: {'el_1', PageConflict.pageItself},
      );
      final manifest = sampleManifest();
      final withConflict = manifest.copyWith(
        pages: {
          ...manifest.pages,
          'pg_b': PageEntry(file: 'pg_b.1.json', conflict: conflict),
        },
      );
      final back = Manifest.decode(withConflict.encode());
      expect(back.pages['pg_b']!.conflict, conflict);
      expect(back.pages['pg_a']!.conflict, isNull);
    });

    test('a newer format is detected', () {
      final json = sampleManifest().toJson()
        ..['format'] = Manifest.currentFormat + 1;
      expect(Manifest.fromJson(roundTripJson(json)).isNewerFormat, isTrue);
      expect(sampleManifest().isNewerFormat, isFalse);
    });

    test('unknown fields of page entries and bookmarks survive', () {
      final json = sampleManifest().toJson();
      ((json['pages']! as Json)['pg_a']! as Json)['syncedHash'] = 'abc';
      ((json['bookmarks']! as List).first as Json)['color'] = 'red';
      final back = Manifest.fromJson(roundTripJson(json));
      expect(back.toJson(), roundTripJson(json));
    });

    test('the revision hash identifies the content', () {
      final manifest = sampleManifest();
      expect(manifest.revisionHash, hasLength(16));
      expect(
        manifest.revisionHash,
        Manifest.decode(manifest.encode()).revisionHash,
      );
      expect(
        manifest.copyWith(title: 'x').revisionHash,
        isNot(manifest.revisionHash),
      );
    });

    test('unknown fields (e.g. tags) survive a round trip', () {
      final json = sampleManifest().toJson()
        ..['tags'] = {
          'analisi': ['pg_a'],
        };
      final back = Manifest.fromJson(roundTripJson(json));
      expect(back.toJson()['tags'], {
        'analisi': ['pg_a'],
      });
    });
  });
}
