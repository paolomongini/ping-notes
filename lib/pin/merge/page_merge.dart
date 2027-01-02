import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/elements/standard_elements.dart';
import 'package:ping_notes/pin/merge/text_merge.dart';
import 'package:ping_notes/pin/merge/three_way.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';

/// [doubts]: ids of the elements where the changes of both cannot be kept ([PageConflict.pageItself] for the paper or the
/// size). The page has the version of the side asked for.
typedef MergedPage = ({PageData page, Set<String> doubts});

/// Merges two versions of a page, element by element. Without a [base] (the
/// two never met) nothing is deleted, and what differs is in doubt.
MergedPage mergePages(
  PageData? base,
  PageData ours,
  PageData theirs, {
  required Side prefer,
}) {
  final doubts = <String>{};
  final was = _byId(base), our = _byId(ours), their = _byId(theirs);

  final merged = <String, PinElement>{};
  for (final id in {...their.keys, ...our.keys}) {
    final b = was[id], o = our[id], t = their[id];
    if (o == null || t == null) {
      final left = (o ?? t)!;
      // Deleted by the other side: it goes only if it is as it was.
      if (b != null && _sameElement(left, b)) continue;
      merged[id] = left;
    } else if (identical(o, t)) {
      merged[id] = t;
    } else {
      final (:element, :doubt) = _mergeElement(b, o, t, prefer);
      merged[id] = element;
      if (doubt) doubts.add(id);
    }
  }

  List<String> idsOf(PageData? page) => [...?page?.elements.map((e) => e.id)];
  var elements = [
    for (final id in mergeOrder(
      idsOf(base),
      idsOf(ours),
      idsOf(theirs),
      merged.keys.toSet(),
    ))
      merged[id]!,
  ];
  elements = _joinFlows(elements, [ours, theirs]);

  final header = mergeFields(
    base == null ? null : _header(base),
    _header(ours),
    _header(theirs),
    onBoth: (key) {
      doubts.add(PageConflict.pageItself);
      return prefer.of(_header(ours), _header(theirs))[key];
    },
  );
  final page = PageData.fromJson({
    ...header,
    'id': theirs.id,
    'elements': const <Object?>[],
  }, standardElements);
  return (page: page.copyWith(elements: elements), doubts: doubts);
}

Map<String, PinElement> _byId(PageData? page) => {
  for (final element in page?.elements ?? const <PinElement>[])
    element.id: element,
};

Json _header(PageData page) =>
    page.copyWith(elements: const []).toJson()..remove('elements');

bool _sameElement(PinElement a, PinElement b) =>
    identical(a, b) || sameJson(a.toJson(), b.toJson());

({PinElement element, bool doubt}) _mergeElement(
  PinElement? base,
  PinElement ours,
  PinElement theirs,
  Side prefer,
) {
  final b = base?.toJson(), o = ours.toJson(), t = theirs.toJson();
  if (sameJson(o, t) || (b != null && sameJson(o, b))) {
    return (element: theirs, doubt: false);
  }
  if (b != null && sameJson(t, b)) return (element: ours, doubt: false);

  final preferred = prefer.of(ours, theirs);
  // Which fields go together is known only for the types of this Pin.
  if (b == null ||
      ours is UnknownElement ||
      theirs is UnknownElement ||
      ours.type != theirs.type ||
      b['type'] != ours.type ||
      ours.version != theirs.version) {
    return (element: preferred, doubt: true);
  }
  var doubt = false;
  final fields = mergeFields(
    b,
    o,
    t,
    onBoth: (key) {
      if (ours is MarkdownElement && key == 'source') {
        final text = mergeText(
          b[key]! as String,
          o[key]! as String,
          t[key]! as String,
          prefer: prefer,
        );
        doubt |= text.conflict;
        return text.text;
      }
      doubt = true;
      return prefer.of(o, t)[key];
    },
  );
  final element = standardElements.decode(fields);
  // Two changes that are fine alone may make no sense together.
  return element is UnknownElement
      ? (element: preferred, doubt: true)
      : (element: element, doubt: doubt);
}

/// A page has one text. If each side started its own, they become one: two
/// would be written one over the other.
List<PinElement> _joinFlows(List<PinElement> elements, List<PageData> sides) {
  bool isFlow(PinElement element) =>
      element is MarkdownElement && element.layout == MarkdownLayout.flow;
  final flows = elements.where(isFlow).cast<MarkdownElement>().toList();
  if (flows.length < 2) return elements;
  for (final side in sides) {
    if (side.elements.where(isFlow).length > 1) return elements;
  }
  final texts = {
    for (final flow in flows)
      if (flow.source.trim().isNotEmpty) flow.source.trimRight(),
  };
  final joined = flows.first.copyWith(source: texts.join('\n\n'));
  return [
    for (final element in elements)
      if (identical(element, flows.first))
        joined
      else if (!isFlow(element))
        element,
  ];
}
