import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/pin/editor/pin_toolbar.dart';
import 'package:saber/pin/editor/pin_tools.dart';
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
}
