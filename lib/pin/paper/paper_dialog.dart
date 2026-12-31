import 'package:material_ui/material_ui.dart';
import 'package:saber/pin/model/open_notebook.dart';
import 'package:saber/pin/model/page_data.dart';
import 'package:saber/pin/paper/paper.dart';
import 'package:sbn/canvas_background_pattern.dart';

typedef _Chosen = ({
  PatternBackground paper,

  /// The box under the papers.
  bool checked,
});

/// Asks which paper the pages [targets] (or sheets, or a post-it) should
/// have, and gives it to them in one undo step. On a PDF page it is drawn
/// over the PDF.
Future<void> choosePaper(
  BuildContext context,
  OpenNotebook notebook,
  List<String> targets, {
  required void Function(String message) onMessage,
}) async {
  if (targets.isEmpty || notebook.readOnly) return;
  PageBackground? background;
  try {
    background = (await notebook.page(targets.first)).background;
  } on Object {
    background = null;
  }
  if (!context.mounted) return;
  final current = switch (background) {
    PatternBackground() => background,
    PdfBackground(:final over) => over,
    _ => null,
  };
  // For the pages in order, not for a sheet or a post-it.
  final canBeEverywhere =
      notebook.outline.positionOfPage(targets.first) != null;
  final chosen = await showDialog<_Chosen>(
    context: context,
    builder: (context) => _PaperDialog(
      title: targets.length > 1 ? 'Paper of ${targets.length} pages' : 'Paper',
      note: background is PdfBackground
          ? 'It is drawn over the PDF page, under what you write.'
          : null,
      current: measured(
        current ?? const PatternBackground(),
        notebook.outline.settings,
      ),
      box: canBeEverywhere ? 'The whole notebook, new pages too' : null,
      action: 'Use',
    ),
  );
  if (chosen == null) return;
  final everywhere = chosen.checked;
  List<String> ids() => [
    for (final id in everywhere ? _wholeNotebook(notebook) : targets)
      if (notebook.outline.containsPage(id)) id,
  ];

  var unreadable = false;
  for (final id in ids()) {
    try {
      if (notebook.outline.containsPage(id)) await notebook.page(id);
    } on Object {
      unreadable = true;
    }
  }

  final blank = patternOf(chosen.paper) == .none;
  // Whoever picks only PDF pages wants it there; otherwise it is asked.
  var overPdf = true;
  final loaded = [for (final id in ids()) ?notebook.loadedPage(id)];
  final pdfs = loaded.where((page) => page.background is PdfBackground).length;
  if (!blank && pdfs > 0 && (everywhere || pdfs < loaded.length)) {
    if (!context.mounted) return;
    final answer = await _askOverPdf(context, pdfs);
    if (answer == null) return;
    overPdf = answer;
  }

  // From here on nothing waits: these are the pages as they are now.
  final pages = <PageData>[];
  for (final id in ids()) {
    final page = notebook.loadedPage(id);
    final next = switch (page?.background) {
      final PatternBackground paper => paper.withLinesOf(chosen.paper),
      final PdfBackground pdf => pdf.withOver(
        overPdf && !blank ? chosen.paper : null,
      ),
      _ => null,
    };
    if (next != null && next != page!.background) {
      pages.add(page.copyWith(background: next));
    }
  }
  notebook.updatePages(
    pages,
    settings: everywhere
        ? withNotebookPaper(notebook.outline.settings, chosen.paper)
        : null,
    label: 'Paper',
  );
  if (unreadable && context.mounted) {
    onMessage('Some pages cannot be read: their paper is not changed.');
  }
}

/// The pages and the sheets at their sides. Post-its have their own paper.
Iterable<String> _wholeNotebook(OpenNotebook notebook) =>
    notebook.outline.allPageIds.where(
      (id) =>
          !(notebook.outline.attachmentOf(id)?.attachment.isPostIt ?? false),
    );

/// Whether the paper should be seen on the [count] PDF pages too; null to
/// change nothing.
Future<bool?> _askOverPdf(BuildContext context, int count) => showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('Show the paper over the PDF?'),
    content: Text(
      count == 1
          ? 'One of these pages comes from a PDF.'
          : '$count of these pages come from a PDF.',
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: () => Navigator.of(context).pop(false),
        child: const Text('Not on the PDF'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(true),
        child: const Text('Over the PDF'),
      ),
    ],
  ),
);

/// Asks, before a PDF is imported, for the paper of the new notebook and
/// whether it is seen over the PDF. Null: do not import.
Future<({PatternBackground paper, bool overPdf})?> askImportPaper(
  BuildContext context,
) async {
  final chosen = await showDialog<_Chosen>(
    context: context,
    builder: (context) => _PaperDialog(
      title: 'Paper of the notebook',
      note: 'The pages you add to the PDF will have it.',
      current: usualPaper(.grid),
      box: 'Show it over the PDF pages too',
      action: 'Import',
    ),
  );
  if (chosen == null) return null;
  return (
    paper: chosen.paper,
    overPdf: chosen.checked && patternOf(chosen.paper) != .none,
  );
}

class _PaperDialog extends StatefulWidget {
  const new({
    required this.title,
    required this.note,
    required this.current,
    required this.box,
    required this.action,
  });

  final String title;
  final String? note;

  /// The paper chosen at first; see [measured].
  final PatternBackground current;

  /// What the box under the papers says; null for no box.
  final String? box;

  /// On the button that confirms.
  final String action;

  @override
  State<_PaperDialog> createState() => _PaperDialogState();
}

class _PaperDialogState extends State<_PaperDialog> {
  late PatternBackground _paper = widget.current;
  var _checked = false;

  CanvasBackgroundPattern get _pattern => patternOf(_paper);

  void _choose(CanvasBackgroundPattern pattern) {
    if (pattern == _pattern) return;
    setState(() => _paper = widget.current.withLinesOf(usualPaper(pattern)));
  }

  void _measure({double? spacing, double? thickness, double? margin}) =>
      setState(
        () => _paper = _paper.withLinesOf(
          PatternBackground(
            pattern: _paper.pattern,
            spacing: spacing ?? _paper.spacing,
            thickness: thickness ?? _paper.thickness,
            margin: margin ?? _paper.margin,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final color = switch (widget.current.color) {
      final int color => Color(color),
      null => Colors.white,
    };
    final choice = choiceOf(_pattern);
    final thickness = thicknessRange(_pattern);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.note case final note?) ...[
                      Text(note),
                      const SizedBox(height: 12),
                    ],
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final choice in paperChoices)
                          _PaperTile(
                            pattern: choice.pattern,
                            label: choice.label,
                            color: color,
                            selected: choice.pattern == _pattern,
                            onTap: () => _choose(choice.pattern),
                          ),
                      ],
                    ),
                    if (choice?.spacing case final spacing?) ...[
                      const SizedBox(height: 12),
                      // As it will be, a bit larger than real.
                      Container(
                        height: 90,
                        width: double.infinity,
                        foregroundDecoration: BoxDecoration(
                          border: Border.all(
                            color: Theme.of(context).colorScheme.outlineVariant,
                          ),
                        ),
                        color: color,
                        child: ClipRect(
                          child: OverflowBox(
                            // The bottom of a taller sheet: ruled paper has no lines at the top.
                            alignment: _pattern == .cornell
                                ? Alignment.topCenter
                                : Alignment.bottomCenter,
                            minHeight: 400,
                            maxHeight: 400,
                            child: CustomPaint(
                              size: Size.infinite,
                              painter: PaperPainter(
                                paper: _paper,
                                pageWidth: _pattern == .cornell ? 595 : 280,
                              ),
                            ),
                          ),
                        ),
                      ),
                      _MeasureSlider(
                        label: choice!.spacingLabel,
                        range: spacing,
                        step: 0.5,
                        points: _paper.spacing!,
                        onChanged: (points) => _measure(spacing: points),
                      ),
                      _MeasureSlider(
                        label: 'Thickness',
                        range: thickness,
                        step: _pattern == .dots ? 0.1 : 0.05,
                        points: _paper.thickness!,
                        onChanged: (points) => _measure(thickness: points),
                      ),
                      if (_paper.margin case final margin?)
                        _MeasureSlider(
                          label: 'Margin',
                          range: marginRange,
                          step: 1,
                          points: margin,
                          onChanged: (points) => _measure(margin: points),
                        ),
                    ],
                  ],
                ),
              ),
            ),
            // Always in sight, however low the window.
            if (widget.box case final box?)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(box),
                value: _checked,
                onChanged: (value) => setState(() => _checked = value!),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop((
            // Only the lines: each page has its own color.
            paper: const PatternBackground().withLinesOf(_paper),
            checked: _checked,
          )),
          child: Text(widget.action),
        ),
      ],
    );
  }
}

/// A measure of the paper, chosen in millimetres and kept in [points].
class _MeasureSlider extends StatelessWidget {
  const new({
    required this.label,
    required this.range,
    required this.step,
    required this.points,
    required this.onChanged,
  });

  final String label;
  final ({double min, double usual, double max}) range;
  final double step;
  final double points;
  final void Function(double points) onChanged;

  @override
  Widget build(BuildContext context) {
    final size = points / millimetre;
    // Without the zeros at the end.
    final shown = double.parse(size.toStringAsFixed(2));
    return Row(
      children: [
        SizedBox(width: 76, child: Text(label)),
        Expanded(
          child: Slider(
            key: ValueKey(label),
            min: range.min,
            max: range.max,
            divisions: ((range.max - range.min) / step).round(),
            // An imported paper may be out of the range.
            value: size.clamp(range.min, range.max),
            onChanged: (value) =>
                onChanged((value / step).round() * step * millimetre),
          ),
        ),
        SizedBox(
          width: 64,
          child: Text(
            '${shown == shown.roundToDouble() ? shown.toInt() : shown} mm',
            textAlign: TextAlign.end,
          ),
        ),
      ],
    );
  }
}

/// A corner of the paper, with its name.
class _PaperTile extends StatelessWidget {
  const new({
    required this.pattern,
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final CanvasBackgroundPattern pattern;
  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 86,
          child: Column(
            children: [
              Container(
                width: 78,
                height: 78,
                foregroundDecoration: BoxDecoration(
                  border: Border.all(
                    color: selected ? colors.primary : colors.outlineVariant,
                    width: selected ? 3 : 1,
                  ),
                ),
                color: color,
                child: CustomPaint(
                  painter: pattern == .none
                      ? null
                      : PaperPainter(
                          paper: usualPaper(pattern),
                          // A whole small page for Cornell, a corner of the
                          // others.
                          pageWidth: pattern == .cornell ? 260 : 110,
                        ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
