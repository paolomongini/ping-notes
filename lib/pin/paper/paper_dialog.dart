import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/editor/pin_toolbar.dart';
import 'package:ping_notes/pin/elements/markdown/markdown_element.dart';
import 'package:ping_notes/pin/elements/markdown/md_parser.dart';
import 'package:ping_notes/pin/elements/markdown/md_view.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/model/geometry.dart';
import 'package:ping_notes/pin/model/open_notebook.dart';
import 'package:ping_notes/pin/model/page_data.dart';
import 'package:ping_notes/pin/paper/paper.dart';
import 'package:ping_notes/pin/paper/text_grid.dart';
import 'package:sbn/canvas_background_pattern.dart';

typedef _Chosen = ({
  PatternBackground paper,

  /// Whether the paper was picked, not only shown as it was.
  bool picked,

  /// The box under the papers.
  bool checked,

  /// For the whole notebook only.
  TextGrid text,
});

/// Asks which paper the pages [targets] (or sheets, or a post-it) should
/// have, and gives it to them in one undo step. On a PDF page it is drawn
/// over the PDF.
Future<void> choosePaper(
  BuildContext context,
  OpenNotebook notebook,
  List<String> targets, {
  required void Function(String message) onMessage,
}) => _choose(context, notebook, targets, onMessage: onMessage, whole: false);

/// Asks for the text size and the paper of the whole [notebook].
Future<void> chooseNotebookPaper(
  BuildContext context,
  OpenNotebook notebook, {
  required void Function(String message) onMessage,
}) => _choose(
  context,
  notebook,
  [?notebook.outline.pageIds.firstOrNull],
  onMessage: onMessage,
  whole: true,
);

Future<void> _choose(
  BuildContext context,
  OpenNotebook notebook,
  List<String> targets, {
  required void Function(String message) onMessage,
  required bool whole,
}) async {
  if (targets.isEmpty || notebook.readOnly) return;
  PageBackground? background;
  try {
    background = (await notebook.page(targets.first)).background;
  } on Object {
    background = null;
  }
  if (!context.mounted) return;
  final settings = notebook.outline.settings;
  final chosenBefore = whole ? notebookPaper(settings) : null;
  final current =
      chosenBefore ??
      switch (background) {
        PatternBackground() => background,
        PdfBackground(:final over) => over,
        _ => null,
      };
  // For the pages in order, not for a sheet or a post-it.
  final canBeEverywhere =
      !whole && notebook.outline.positionOfPage(targets.first) != null;
  final chosen = await showDialog<_Chosen>(
    context: context,
    builder: (context) => _PaperDialog(
      title: whole
          ? 'Text and paper'
          : targets.length > 1
          ? 'Paper of ${targets.length} pages'
          : 'Paper',
      note: background is PdfBackground && !whole
          ? 'It is drawn over the PDF page, under what you write.'
          : null,
      current: current ?? const PatternBackground(),
      settings: settings,
      text: whole ? _TextChoice.always : _TextChoice.whenChecked,
      box: canBeEverywhere ? 'The whole notebook, new pages too' : null,
      action: 'Use',
    ),
  );
  if (chosen == null) return;
  final everywhere = whole || chosen.checked;
  // Changing only the text leaves every page the paper it has.
  final papers = !whole || chosen.picked;
  final before = TextGrid.of(settings);
  List<String> ids() => [
    for (final id in everywhere ? _wholeNotebook(notebook) : targets)
      if (notebook.outline.containsPage(id)) id,
  ];

  var unreadable = false;
  for (final id in everywhere ? notebook.outline.allPageIds : ids()) {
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
  if (papers && !blank && pdfs > 0 && (everywhere || pdfs < loaded.length)) {
    if (!context.mounted) return;
    final answer = await _askOverPdf(context, pdfs);
    if (answer == null) return;
    overPdf = answer;
  }

  // From here on nothing waits: these are the pages as they are now.
  final pages = <String, PageData>{};
  for (final id in papers ? ids() : const <String>[]) {
    final page = notebook.loadedPage(id);
    final next = switch (page?.background) {
      final PatternBackground paper => paper.withLinesOf(chosen.paper),
      final PdfBackground pdf => pdf.withOver(
        overPdf && !blank ? chosen.paper : null,
      ),
      _ => null,
    };
    if (next != null && next != page!.background) {
      pages[id] = page.copyWith(background: next);
    }
  }
  // The texts as big as the notebook's stay so; the others were chosen one
  // by one.
  final size = chosen.text.size;
  if (everywhere && size != before.size) {
    for (final id in notebook.outline.allPageIds) {
      final page = pages[id] ?? notebook.loadedPage(id);
      if (page == null) continue;
      bool follows(PinElement element) =>
          element is MarkdownElement &&
          element.effectiveFontSize == before.size;
      if (!page.elements.any(follows)) continue;
      pages[id] = page.copyWith(
        elements: [
          for (final element in page.elements)
            if (element is MarkdownElement && follows(element))
              element.copyWith(fontSize: size)
            else
              element,
        ],
      );
    }
  }
  notebook.updatePages(
    [...pages.values],
    settings: everywhere
        ? chosen.text.writtenIn(
            papers
                ? withNotebookPaper(notebook.outline.settings, chosen.paper)
                : notebook.outline.settings,
          )
        : null,
    label: 'Paper',
  );
  if (unreadable && context.mounted) {
    onMessage('Some pages cannot be read: they are not changed.');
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
Future<({PatternBackground paper, bool overPdf, TextGrid text})?>
askImportPaper(BuildContext context) async {
  final chosen = await showDialog<_Chosen>(
    context: context,
    builder: (context) => _PaperDialog(
      title: 'Paper of the notebook',
      note: 'The pages you add to the PDF will have it.',
      current: usualPaper(.grid),
      settings: const {},
      text: _TextChoice.always,
      box: 'Show it over the PDF pages too',
      action: 'Import',
    ),
  );
  if (chosen == null) return null;
  return (
    paper: chosen.paper,
    overPdf: chosen.checked && patternOf(chosen.paper) != .none,
    text: chosen.text,
  );
}

/// When the size of the text can be chosen with the paper.
enum _TextChoice { always, whenChecked }

class _PaperDialog extends StatefulWidget {
  const new({
    required this.title,
    required this.note,
    required this.current,
    required this.settings,
    required this.text,
    required this.box,
    required this.action,
  });

  final String title;
  final String? note;

  /// The paper chosen at first.
  final PatternBackground current;

  /// Those of the notebook.
  final Json settings;
  final _TextChoice text;

  /// What the box under the papers says; null for no box.
  final String? box;

  /// On the button that confirms.
  final String action;

  @override
  State<_PaperDialog> createState() => _PaperDialogState();
}

class _PaperDialogState extends State<_PaperDialog> {
  late PatternBackground _chosen = widget.current;
  late var _text = TextGrid.of(widget.settings);
  var _checked = false;
  var _picked = false;

  bool get _choosesText => widget.text == _TextChoice.always || _checked;
  Json get _settings => (_choosesText ? _text : TextGrid.of(widget.settings))
      .writtenIn(widget.settings);

  /// With all its measures.
  PatternBackground get _paper => measured(_chosen, _settings);
  CanvasBackgroundPattern get _pattern => patternOf(_chosen);

  void _choose(CanvasBackgroundPattern pattern) {
    _picked = true; // also the one shown: to have it on every page
    if (pattern == _pattern) return;
    setState(() => _chosen = widget.current.withLinesOf(usualPaper(pattern)));
  }

  void _measure({double? spacing, double? thickness, double? margin}) =>
      setState(() {
        _picked = true;
        _chosen = _chosen.withLinesOf(
          PatternBackground(
            pattern: _chosen.pattern,
            spacing: spacing ?? _chosen.spacing,
            thickness: thickness ?? _paper.thickness,
            margin: margin ?? _paper.margin,
          ),
        );
      });

  @override
  Widget build(BuildContext context) {
    final color = switch (widget.current.color) {
      final int color => Color(color),
      null => Colors.white,
    };
    final choice = choiceOf(_pattern);
    final paper = _paper, grid = TextGrid.of(_settings);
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
                    if (_choosesText) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Expanded(child: Text('Text size')),
                          DropdownButton<double>(
                            key: const ValueKey('Text size'),
                            value: _text.size,
                            items: [
                              for (final size in {
                                ...PinToolbar.fontSizes,
                                _text.size,
                              }.toList()..sort())
                                DropdownMenuItem(
                                  value: size,
                                  child: Text('${_short(size)} pt'),
                                ),
                            ],
                            onChanged: (size) => setState(
                              () => _text = _text.copyWith(size: size),
                            ),
                          ),
                        ],
                      ),
                      const Text('Squares for each line of text'),
                      const SizedBox(height: 4),
                      SegmentedButton<int>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: 1, label: Text('One')),
                          ButtonSegment(value: 2, label: Text('Two')),
                          ButtonSegment(value: 0, label: Text('Not tied')),
                        ],
                        selected: {_text.squaresPerLine},
                        onSelectionChanged: (chosen) => setState(
                          () => _text = _text.copyWith(
                            squaresPerLine: chosen.single,
                          ),
                        ),
                      ),
                    ],
                    if (choice?.spacing != null || _choosesText) ...[
                      const SizedBox(height: 12),
                      _Preview(
                        paper: widget.current.withLinesOf(_chosen),
                        settings: _settings,
                      ),
                    ],
                    if (choice?.spacing case final spacing?) ...[
                      if (grid.rules(_pattern))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            '${choice!.spacingLabel}: '
                            '${_short(paper.spacing! / millimetre, 1)} mm, '
                            'from the size of the text',
                          ),
                        )
                      else
                        _MeasureSlider(
                          label: choice!.spacingLabel,
                          range: spacing,
                          step: 0.5,
                          points: paper.spacing!,
                          onChanged: (points) => _measure(spacing: points),
                        ),
                      _MeasureSlider(
                        label: 'Thickness',
                        range: thickness,
                        step: _pattern == .dots ? 0.1 : 0.05,
                        points: paper.thickness!,
                        onChanged: (points) => _measure(thickness: points),
                      ),
                      if (paper.margin case final margin?)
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
            // Only the lines: each page has its own color. A distance
            // that follows the text is not written down.
            paper: PatternBackground(
              pattern: _pattern == .none
                  ? PatternBackground.none
                  : _chosen.pattern,
              spacing: grid.rules(_pattern) ? null : paper.spacing,
              thickness: paper.thickness,
              margin: paper.margin,
            ),
            picked: _picked,
            checked: _checked,
            text: _text,
          )),
          child: Text(widget.action),
        ),
      ],
    );
  }
}

/// [value] without zeros at the end.
String _short(double value, [int digits = 2]) {
  final rounded = double.parse(value.toStringAsFixed(digits));
  return rounded == rounded.roundToDouble() ? '${rounded.toInt()}' : '$rounded';
}

/// The top of a small page with [paper], and text on it.
class _Preview extends StatelessWidget {
  const new({required this.paper, required this.settings});

  final PatternBackground paper;
  final Json settings;

  static final _sample = MdDocument.parse('# Title\nText on the squares');

  @override
  Widget build(BuildContext context) {
    final whole = patternOf(paper) == .cornell;
    final page = whole ? PageSize.a4Portrait : const PageSize(300, 300);
    final text = TextGrid.of(settings);
    final area = PageGrid.of(page, paper, text).text;
    final size = text.scaleFor(text.size);
    return Container(
      height: 120,
      width: double.infinity,
      foregroundDecoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      color: switch (paper.color) {
        final int color => Color(color),
        null => Colors.white,
      },
      child: ClipRect(
        child: FittedBox(
          fit: BoxFit.fitWidth,
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: page.width,
            height: page.height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(
                  painter: PaperPainter.of(
                    paper,
                    page: page,
                    settings: settings,
                  ),
                ),
                if (!whole)
                  Positioned(
                    left: area.left,
                    top: area.top,
                    width: area.width,
                    child: FittedBox(
                      fit: BoxFit.fitWidth,
                      child: SizedBox(
                        width: area.width / size,
                        child: MarkdownView(
                          document: _sample,
                          metrics: text.metricsFor(text.size),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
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
          child: Text('${_short(size)} mm', textAlign: TextAlign.end),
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
                          page: pattern == .cornell
                              ? const PageSize(260, 260)
                              : const PageSize(110, 110),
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
