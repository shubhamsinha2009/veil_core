import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/features/rules/presentation/screens/rules_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('RulesScreen', () {
    testWidgets(
      'displays rules sections, expands Bluff Rules on tap, and pops on RETURN TO TABLE',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            child: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const RulesScreen(),
                      ),
                    );
                  },
                  child: const Text('OPEN RULES'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN RULES'));
        await tester.pumpAndSettle();

        expect(find.text('BLUFF (Indian Style) v1'), findsOneWidget);
        expect(find.text('Game Setup'), findsOneWidget);
        expect(find.textContaining('Players: 2 to 10'), findsOneWidget);
        expect(find.text('Bluff Rules'), findsOneWidget);
        expect(
          find.textContaining('Only the next player in order can call Bluff.'),
          findsNothing,
        );

        await tester.ensureVisible(find.text('Bluff Rules'));
        await tester.tap(find.text('Bluff Rules'));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Only the next player in order can call Bluff.'),
          findsOneWidget,
        );

        await tester.tap(find.text('RETURN TO TABLE'));
        await tester.pumpAndSettle();

        expect(find.byType(RulesScreen), findsNothing);
        expect(find.text('OPEN RULES'), findsOneWidget);
      },
    );
  });
}
