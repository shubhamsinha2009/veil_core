import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/features/collection/presentation/screens/deck_collection_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('DeckCollectionScreen', () {
    testWidgets(
      'displays deck collection, switches between Face Cards, Number, and Backs tabs, and handles back callback',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        var backCalled = false;

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            child: DeckCollectionScreen(onBack: () => backCalled = true),
          ),
        );

        expect(find.text('Elite Deck Collection'), findsOneWidget);
        expect(find.text('Unified Bluff Series'), findsOneWidget);
        expect(find.text('Face Cards'), findsOneWidget);
        expect(find.text('Number'), findsOneWidget);
        expect(find.text('Backs'), findsOneWidget);
        expect(find.text('EQUIP THIS DECK'), findsOneWidget);

        // Face cards showcase visible initially
        expect(find.text('K'), findsNWidgets(2));
        expect(find.text('A'), findsNWidgets(2));
        expect(find.text('Q'), findsNWidgets(2));
        expect(find.text('10'), findsNWidgets(2));

        // Switch to Backs tab
        await tester.tap(find.text('Backs'));
        await tester.pump();

        expect(find.text('AVAILABLE BACKS'), findsOneWidget);
        expect(find.text('Classic Mandala'), findsOneWidget);
        expect(find.text('Midnight Velvet'), findsOneWidget);
        expect(find.text('EQUIPPED'), findsOneWidget);

        // Switch to Number tab
        await tester.tap(find.text('Number'));
        await tester.pump();
        expect(find.text('AVAILABLE BACKS'), findsNothing);
        expect(find.text('10'), findsNWidgets(2));

        // Back button invokes onBack
        await tester.tap(find.byIcon(Icons.arrow_back));
        await tester.pump();
        expect(backCalled, isTrue);
      },
    );
  });
}
