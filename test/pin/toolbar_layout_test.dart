import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/toolbar/color_bar.dart';
import 'package:ping_notes/data/flavor_config.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/data/tools/highlighter.dart';
import 'package:ping_notes/i18n/strings.g.dart';
import 'package:ping_notes/pin/editor/pin_toolbar.dart';
import 'package:ping_notes/pin/editor/pin_tools.dart';
import 'package:ping_notes/pin/elements/text_mark/text_mark_element.dart';
import 'package:ping_notes/pin/model/edit_history.dart';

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
        for (final label in ['Highlighter', 'Hand: move objects, scroll']) {
          expect(
            find.byTooltip(label).hitTestable(),
            findsOneWidget,
            reason: '$label with $tool',
          );
        }
      }
    }
  });

  testWidgets('the pens share a button: held or right-clicked, it offers all', (
    tester,
  ) async {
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
    Finder button(String pen) =>
        find.byTooltip('$pen (hold or right-click for others)');
    expect(find.text('Fountain pen'), findsNothing);
    expect(tools.tool, PinTool.ballpointPen, reason: 'to begin with');
    await tester.longPress(button('Ballpoint pen'));
    await tester.pumpAndSettle();
    expect(find.text('Highlighter'), findsNothing);
    await tester.tap(find.text('Fountain pen'));
    await tester.pumpAndSettle();
    expect(tools.tool, PinTool.fountainPen);

    // From another tool, a tap goes back to the last pen.
    await tester.tap(find.byTooltip('Highlighter'));
    await tester.pumpAndSettle();
    await tester.tap(button('Fountain pen'));
    await tester.pumpAndSettle();
    expect(tools.tool, PinTool.fountainPen);

    await tester.tap(button('Fountain pen'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pencil'));
    await tester.pumpAndSettle();
    expect(tools.tool, PinTool.pencil);
    expect(button('Pencil'), findsOneWidget);
  });

  testWidgets('thickness: a step at a time, typed, or a usual one', (
    tester,
  ) async {
    final tools = PinToolState();
    final sizes = {
      for (final tool in [PinTool.ballpointPen, PinTool.highlighter])
        tool: tools.pens[tool]!.options.size,
    };
    addTearDown(() {
      sizes.forEach((tool, size) => (tools..select(tool)).size = size);
      tools.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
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
    Future<void> tap(Finder what) async {
      await tester.tap(what);
      await tester.pumpAndSettle();
    }

    final value = find.byTooltip('Thickness: type it or pick one');
    tools.size = 5;
    await tester.pumpAndSettle();
    expect(find.text('1.05 mm'), findsOneWidget);
    await tap(find.byTooltip('Thicker'));
    expect(find.text('1.1 mm'), findsOneWidget);
    await tap(find.byTooltip('Thicker'));
    expect(find.text('1.2 mm'), findsOneWidget);
    await tap(find.byTooltip('Thinner'));
    expect(find.text('1.1 mm'), findsOneWidget);

    await tap(value);
    await tap(find.text('0.7'));
    expect(tools.millimetres, closeTo(0.7, 1e-9));

    // Typed, with a comma; the keyboard does not cover the panel.
    await tap(value);
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    addTearDown(tester.view.reset);
    await tester.enterText(find.byType(TextField), '0,45');
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(find.byType(TextField)).dy,
      lessThan(600 - 900 / tester.view.devicePixelRatio),
    );
    await tap(find.byTooltip('Done'));
    tester.view.resetViewInsets();
    expect(tools.millimetres, closeTo(0.45, 1e-9));

    // Too much is the most there is; nothing typed changes nothing.
    await tap(value);
    await tester.enterText(find.byType(TextField), '90');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(tools.size, tools.currentPen.sizeMax);
    await tap(value);
    await tester.enterText(find.byType(TextField), '');
    await tester.pump(const Duration(seconds: 1));
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(tools.size, tools.currentPen.sizeMax);

    tools
      ..select(PinTool.highlighter)
      ..millimetres = 10.5;
    await tester.pumpAndSettle();
    await tap(find.byTooltip('Thinner'));
    expect(find.text('10 mm'), findsOneWidget);
    await tap(find.byTooltip('Thinner'));
    expect(find.text('9 mm'), findsOneWidget);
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
    expect(find.byTooltip('Highlight color'), findsNothing);

    final text = find.byTooltip(
      'Write: Markdown text (hold or right-click for others)',
    );
    await tester.ensureVisible(text);
    await tester.pumpAndSettle();
    await tester.tap(text);
    await tester.pumpAndSettle();
    expect(tools.tool, PinTool.write, reason: 'Write to begin with');
    await tester.tap(text, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Text: select and copy from the PDF'));
    await tester.pumpAndSettle();
    expect(tools.tool, PinTool.text);
    await tester.pump();
    expect(find.byTooltip('Highlight color'), findsOneWidget);
    expect(find.byTooltip('Thicker'), findsNothing); // no size for text

    // Highlights: picked with the highlighter's transparency.
    tools.color = Colors.green;
    expect(
      tools.markColor(TextMarkStyle.highlight),
      Colors.green.withAlpha(Highlighter.alpha),
    );
    // Lines: their own color.
    await tester.ensureVisible(
      find.byTooltip('Underline and strikethrough color'),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Underline and strikethrough color'));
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
