import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/merge/page_merge.dart';
import 'package:ping_notes/pin/merge/three_way.dart';
import 'package:ping_notes/pin/model/manifest.dart';
import 'package:ping_notes/pin/model/page_data.dart';

/// The page [now], in doubt, with what was in doubt as in version [chosen].
///
/// Only that changes: what was merged without doubts stays, and so does what
/// was written after. [versions] are the contents of [conflict]'s versions,
/// in order, and [base] the one they come from, if known.
PageData chooseVersion({
  required PageData now,
  required PageConflict conflict,
  required List<PageData> versions,
  required PageData? base,
  required int chosen,
}) {
  if (base != null && versions.length == 2) {
    PageData mergedAs(int index) => mergePages(
      base,
      versions[0],
      versions[1],
      prefer: index == 0 ? Side.ours : Side.theirs,
    ).page;
    return mergePages(
      mergedAs(1 - chosen),
      now,
      mergedAs(chosen),
      prefer: Side.theirs,
    ).page;
  }
  final version = versions[chosen];
  final wanted = {
    for (final element in version.elements)
      if (conflict.doubts.contains(element.id)) element.id: element,
  };
  final page = conflict.doubts.contains(PageConflict.pageItself)
      ? now.copyWith(size: version.size, background: version.background)
      : now;
  return page.copyWith(
    elements: <PinElement>[
      for (final element in page.elements) wanted.remove(element.id) ?? element,
      ...wanted.values,
    ],
  );
}
