import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/features/session/domain/models/match_stats.dart';
import 'package:veil_core/features/session/presentation/widgets/game_win_overlay.dart';

import '../../../../helpers/session_ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await initSessionUiTestHarness();
  });

  setUp(() {
    resetSessionUiTestMocks();
  });

  const sampleStats = MatchStats(
    totalTurns: 18,
    totalChallenges: 7,
    totalCardsPlayed: 32,
    bluffsCaught: 2,
    falseAlarms: 1,
    successfulBluffs: 3,
    bluffsCaughtByOthers: 4,
    matchDuration: Duration(minutes: 2, seconds: 15),
  );

  group('GameWinOverlay', () {
    testWidgets(
      'renders win state, positive coins, match stats, and triggers callbacks',
      (tester) async {
        setPhoneViewport(tester);
        var playAgainCalled = false;
        var homeCalled = false;

        await tester.pumpWidget(
          wrapSessionTestApp(
            child: GameWinOverlay(
              winnerId: 'me',
              winnerName: 'You',
              coinsEarned: 400,
              gameLog: const ['You played 2 Aces', 'Alex passed'],
              matchStats: sampleStats,
              onBackToHome: () => homeCalled = true,
              onPlayAgain: () => playAgainCalled = true,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 700));

        expect(find.text('YOU WON!'), findsOneWidget);
        expect(find.text('DECK MASTER'), findsOneWidget);
        expect(find.text('+400'), findsOneWidget);
        expect(find.text('COINS'), findsOneWidget);

        expect(find.text('SUCCESSFUL BLUFFS'), findsOneWidget);
        expect(find.text('3'), findsOneWidget);
        expect(find.text('BLUFFS CAUGHT'), findsOneWidget);
        expect(find.text('2'), findsOneWidget);
        expect(find.text('FALSE ALARMS'), findsOneWidget);
        expect(find.text('1'), findsOneWidget);
        expect(find.text('CAUGHT BY OTHERS'), findsOneWidget);
        expect(find.text('4'), findsOneWidget);
        expect(find.text('TOTAL TURNS'), findsOneWidget);
        expect(find.text('18'), findsOneWidget);
        expect(find.text('DURATION'), findsOneWidget);
        expect(find.text('2m 15s'), findsOneWidget);

        await tester.ensureVisible(find.text('PLAY AGAIN'));
        await tester.tap(find.text('PLAY AGAIN'));
        await tester.pump();
        expect(playAgainCalled, isTrue);

        await tester.ensureVisible(find.text('HOME'));
        await tester.tap(find.text('HOME'));
        await tester.pump();
        expect(homeCalled, isTrue);
      },
    );

    testWidgets(
      'renders loss state with winner name, negative coins, and hides PLAY AGAIN when null',
      (tester) async {
        setPhoneViewport(tester);
        var homeCalled = false;

        await tester.pumpWidget(
          wrapSessionTestApp(
            child: GameWinOverlay(
              winnerId: 'p2',
              winnerName: 'Alex',
              coinsEarned: -100,
              gameLog: const [],
              matchStats: sampleStats,
              onBackToHome: () => homeCalled = true,
              onPlayAgain: null,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 700));

        expect(find.text('GAME OVER'), findsOneWidget);
        expect(find.text('Alex VICTORIOUS'), findsOneWidget);
        expect(find.text('-100'), findsOneWidget);
        expect(find.text('PLAY AGAIN'), findsNothing);

        await tester.ensureVisible(find.text('HOME'));
        await tester.tap(find.text('HOME'));
        await tester.pump();
        expect(homeCalled, isTrue);
      },
    );

    testWidgets('tapping VIEW MATCH LOG opens bottom sheet with game log', (
      tester,
    ) async {
      setPhoneViewport(tester);

      await tester.pumpWidget(
        wrapSessionTestApp(
          child: GameWinOverlay(
            winnerId: 'me',
            winnerName: 'You',
            coinsEarned: 400,
            gameLog: const ['You played 2 Aces', 'Alex called bluff!'],
            matchStats: sampleStats,
            onBackToHome: () {},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 700));

      await tester.ensureVisible(find.text('VIEW MATCH LOG'));
      await tester.tap(find.text('VIEW MATCH LOG'));
      await tester.pumpAndSettle();

      expect(find.text('MATCH LOG'), findsOneWidget);
      expect(find.text('You played 2 Aces'), findsOneWidget);
      expect(find.text('Alex called bluff!'), findsOneWidget);
    });
  });
}
