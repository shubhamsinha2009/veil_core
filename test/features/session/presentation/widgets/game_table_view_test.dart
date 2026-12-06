import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';
import 'package:veil_core/features/session/presentation/widgets/game_table_view.dart';

import '../../../../helpers/session_ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await initSessionUiTestHarness();
  });

  setUp(() {
    resetSessionUiTestMocks();
  });

  Widget buildSubject(SessionBlocState state, GlobalKey pileKey) {
    return wrapSessionTestApp(
      child: Scaffold(
        body: Center(
          child: SizedBox(
            width: 360,
            height: 260,
            child: GameTableView(state: state, pileKey: pileKey),
          ),
        ),
      ),
    );
  }

  group('GameTableView', () {
    testWidgets('shows PILE EMPTY and SELECT RANK when pile is 0 on my turn', (
      tester,
    ) async {
      final state = makeSessionBlocState(
        pileCount: 0,
        activeParticipantId: 'me',
        lastMove: null,
        stagedRank: null,
      );

      await tester.pumpWidget(buildSubject(state, GlobalKey()));
      await tester.pump();

      expect(find.text('PILE EMPTY'), findsOneWidget);
      expect(find.text('SELECT RANK'), findsOneWidget);
    });

    testWidgets(
      'shows pile count and declared round rank when pile is non-empty and round is set',
      (tester) async {
        final state = makeSessionBlocState(
          pileCount: 7,
          activeParticipantId: 'p2',
          lastMove: GameMove(
            playerId: 'me',
            declaredRank: UnitRank.ace,
            actualUnits: const [
              Unit(id: 'c1', type: UnitType.spades, rank: UnitRank.ace),
            ],
          ),
        );

        await tester.pumpWidget(buildSubject(state, GlobalKey()));
        await tester.pump();

        expect(find.text('7'), findsOneWidget);
        expect(find.text('CARDS'), findsOneWidget);
        expect(find.text('ACES'), findsOneWidget);
        expect(find.text('PILE EMPTY'), findsNothing);
      },
    );

    testWidgets(
      'shows opponent selecting status when pile is empty and not my turn',
      (tester) async {
        final state = makeSessionBlocState(
          pileCount: 0,
          activeParticipantId: 'p2',
          pNames: const {'me': 'You', 'p2': 'Alex Morgan'},
          lastMove: null,
          stagedRank: null,
        );

        await tester.pumpWidget(buildSubject(state, GlobalKey()));
        await tester.pump();

        expect(find.text('ALEX SELECTING'), findsOneWidget);
      },
    );

    testWidgets('shows SHUFFLING indicator when lastEvent is shuffling', (
      tester,
    ) async {
      final state = makeSessionBlocState(
        pileCount: 0,
        lastEvent: SessionEventType.shuffling,
      );

      await tester.pumpWidget(buildSubject(state, GlobalKey()));
      await tester.pump();

      expect(find.text('SHUFFLING'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });
  });
}
