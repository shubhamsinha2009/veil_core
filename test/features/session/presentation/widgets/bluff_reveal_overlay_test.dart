import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/features/session/presentation/widgets/bluff_reveal_overlay.dart';
import 'package:veil_core/features/session/presentation/widgets/unit_card.dart';

import '../../../../helpers/session_ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await initSessionUiTestHarness();
  });

  setUp(() {
    resetSessionUiTestMocks();
  });

  group('BluffRevealOverlay', () {
    testWidgets(
      'displays BLUFF DETECTED! and highlights mismatched cards when any card differs from declaredRank',
      (tester) async {
        const cards = [
          Unit(id: 'c1', type: UnitType.spades, rank: UnitRank.ace),
          Unit(id: 'c2', type: UnitType.hearts, rank: UnitRank.king),
        ];

        await tester.pumpWidget(
          wrapSessionTestApp(
            child: const Scaffold(
              body: BluffRevealOverlay(
                cards: cards,
                declaredRank: UnitRank.ace,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('BLUFF DETECTED!'), findsOneWidget);
        expect(find.text('NO BLUFF!'), findsNothing);
        expect(find.text('DECLARED: ACES'), findsOneWidget);
        expect(find.text('RESOLVING...'), findsOneWidget);

        final unitCards = tester
            .widgetList<UnitCard>(find.byType(UnitCard))
            .toList();
        expect(unitCards.length, 2);
        expect(unitCards[0].isRevealed, isTrue);
        expect(unitCards[0].highlightError, isFalse);
        expect(unitCards[1].isRevealed, isTrue);
        expect(unitCards[1].highlightError, isTrue);
      },
    );

    testWidgets(
      'displays NO BLUFF! without highlightError when all cards match declaredRank',
      (tester) async {
        const cards = [
          Unit(id: 'c1', type: UnitType.spades, rank: UnitRank.queen),
          Unit(id: 'c2', type: UnitType.diamonds, rank: UnitRank.queen),
        ];

        await tester.pumpWidget(
          wrapSessionTestApp(
            child: const Scaffold(
              body: BluffRevealOverlay(
                cards: cards,
                declaredRank: UnitRank.queen,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('NO BLUFF!'), findsOneWidget);
        expect(find.text('BLUFF DETECTED!'), findsNothing);
        expect(find.text('DECLARED: QUEENS'), findsOneWidget);
        expect(find.text('RESOLVING...'), findsOneWidget);

        final unitCards = tester
            .widgetList<UnitCard>(find.byType(UnitCard))
            .toList();
        expect(unitCards.length, 2);
        expect(unitCards.every((c) => c.isRevealed && !c.highlightError), isTrue);
      },
    );
  });
}
