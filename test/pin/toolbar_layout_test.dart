import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/toolbar/color_bar.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/tools/highlighter.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pin/editor/pin_toolbar.dart';
import 'package:saber/pin/editor/pin_tools.dart';
import 'package:saber/pin/elements/text_mark/text_mark_element.dart';
import 'package:saber/pin/model/edit_history.dart';

void main() {
  FlavorConfig.setup();

  testWidgets('the toolbar is a bar, not a full-screen panel', (tester) async {
    tester.view.physicalSize = const Size(1270, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tools = PinToolState();
    addTearDown(tools.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('Quaderno')),
          body: const SizedBox.expand(key: Key('body')),
          bottomNavigationBar: PinToolbar(
            tools: tools,
            history: EditHistory(),
            historyChanges: tools,
            onUndo: () {},
            onRedo: () {},
          ),
        ),
      ),
    );
    final bar = tester.getSize(find.byType(PinToolbar));
    expect(bar.height, lessThan(80));
    expect(
      tester.getSize(find.byKey(const Key('body'))).height,
      greaterThan(500),
    );
    expect(find.text('Quaderno'), findsOneWidget);
  });

  testWidgets('all tools are in sight on an iPad, and fit when upright', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 768);
    addTearDown(tester.view.reset);
    final tools = PinToolState();
    addTearDown(tools.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          bottomNavigationBar: PinToolbar(
            tools: tools,
            history: EditHistory(),
            historyChanges: tools,
            onUndo: () {},
            onRedo: () {},
          ),
        ),
      ),
    );
    for (final width in [1024.0, 768.0, 320.0]) {
      tester.view.physicalSize = Size(width, 768);
      for (final tool in PinTool.values) {
        tools.select(tool);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$tool at $width');
        if (width < 1024) continue;
        for (final label in [
          'Penna stilografica',
          'Forme',
          'Mano: scorri con penna e mouse',
        ]) {
          expect(
            find.byTooltip(label).hitTestable(),
            findsOneWidget,
            reason: '$label with $tool',
          );
        }
      }
    }
  });

  testWidgets('Text tool: two mark colors, separate from the pens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1270, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tools = PinToolState();
    addTearDown(tools.dispose);
    // Shared preferences: put them back for the other tests.
    final saved = (
      highlight: stows.pinMarkHighlightColor.value,
      line: stows.pinMarkLineColor.value,
      chronological: List.of(stows.recentColorsChronological.value),
      positioned: List.of(stows.recentColorsPositioned.value),
    );
    addTearDown(() {
      stows.pinMarkHighlightColor.value = saved.highlight;
      stows.pinMarkLineColor.value = saved.line;
      stows.recentColorsChronological.value = saved.chronological;
      stows.recentColorsPositioned.value = saved.positioned;
    });
    final picked = <Color>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          bottomNavigationBar: PinToolbar(
            tools: tools,
            history: EditHistory(),
            historyChanges: tools,
            onUndo: () {},
            onRedo: () {},
            onColorPicked: picked.add,
          ),
        ),
      ),
    );
    final penColor = tools.pens[PinTool.fountainPen]!.color;
    expect(find.byType(ColorBar), findsOneWidget);
    expect(find.byTooltip('Colore delle evidenziazioni'), findsNothing);

    await tester.ensureVisible(
      find.byTooltip('Testo: seleziona e copia dal PDF'),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Testo: seleziona e copia dal PDF'));
    await tester.pump();
    expect(find.byTooltip('Colore delle evidenziazioni'), findsOneWidget);
    expect(find.byType(Slider), findsNothing); // no size for text

    // Highlights: picked with the highlighter's transparency.
    tools.color = Colors.green;
    expect(
      tools.markColor(TextMarkStyle.highlight),
      Colors.green.withAlpha(Highlighter.alpha),
    );
    // Lines: their own color.
    await tester.ensureVisible(
      find.byTooltip('Colore di sottolineature e barrature'),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Colore di sottolineature e barrature'));
    await tester.pump();
    tools.color = Colors.blue;
    expect(
      tools.markColor(TextMarkStyle.underline),
      Colors.blue.withAlpha(255),
    );
    expect(
      tools.markColor(TextMarkStyle.highlight),
      Colors.green.withAlpha(Highlighter.alpha),
    );
    expect(tools.pens[PinTool.fountainPen]!.color, penColor);
    // Picked colors join Saber's recent colors.
    expect(
      stows.recentColorsPositioned.value,
      contains(Colors.blue.withAlpha(255).toARGB32().toString()),
    );

    // The bar's own buttons pick colors and report them.
    await tester.tap(find.byTooltip(t.editor.colors.red).last); // preset
    expect(picked, isNotEmpty);
    expect(tools.markColor(TextMarkStyle.underline), Colors.red.withAlpha(255));
  });
}
