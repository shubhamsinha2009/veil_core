import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/core/widgets/connection_status_indicator.dart';
import 'package:veil_core/features/session/domain/models/match_stats.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';
import 'package:veil_core/features/session/presentation/widgets/bluff_reveal_overlay.dart';
import 'package:veil_core/features/session/presentation/widgets/claim_badge.dart';
import 'package:veil_core/features/session/presentation/widgets/game_win_overlay.dart';
import 'package:veil_core/features/session/presentation/widgets/opponent_row.dart';

Widget _wrapWithMaterial(Widget child) {
  return MaterialApp(home: Scaffold(body: child));
}

void main() {
  group('BluffRevealOverlay', () {
    testWidgets('shows BLUFF DETECTED! when any card differs from declaredRank', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithMaterial(
          const BluffRevealOverlay(
            cards: [
              Unit(id: 'c1', type: UnitType.spades, rank: UnitRank.king),
              Unit(id: 'c2', type: UnitType.hearts, rank: UnitRank.ace),
            ],
            declaredRank: UnitRank.ace,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('BLUFF DETECTED!'), findsOneWidget);
      expect(find.text('DECLARED: ACES'), findsOneWidget);
    });

    testWidgets('shows NO BLUFF! when all cards match declaredRank', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithMaterial(
          const BluffRevealOverlay(
            cards: [
              Unit(id: 'c1', type: UnitType.hearts, rank: UnitRank.ace),
              Unit(id: 'c2', type: UnitType.clubs, rank: UnitRank.ace),
            ],
            declaredRank: UnitRank.ace,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('NO BLUFF!'), findsOneWidget);
      expect(find.text('DECLARED: ACES'), findsOneWidget);
    });
  });

  group('ClaimBadge', () {
    testWidgets('renders explicit cardCount when actualUnits is empty', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithMaterial(
          ClaimBadge(
            lastMove: GameMove(
              playerId: 'p1',
              declaredRank: UnitRank.queen,
              actualUnits: const [],
            ),
            cardCount: 3,
          ),
        ),
      );

      expect(find.text('3'), findsOneWidget);
      expect(find.text('Q'), findsOneWidget);
    });

    testWidgets('falls back to actualUnits.length when cardCount is null', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithMaterial(
          ClaimBadge(
            lastMove: GameMove(
              playerId: 'p1',
              declaredRank: UnitRank.ace,
              actualUnits: const [
                Unit(id: 'u1', type: UnitType.spades, rank: UnitRank.ace),
                Unit(id: 'u2', type: UnitType.hearts, rank: UnitRank.ace),
              ],
            ),
          ),
        ),
      );

      expect(find.text('2'), findsOneWidget);
      expect(find.text('A'), findsOneWidget);
    });
  });

  group('OpponentRow', () {
    testWidgets('renders all >4 opponents inside horizontal scroll view', (
      tester,
    ) async {
      final participants = [
        const Participant(id: 'me', name: 'You', unitCount: 5, isMe: true),
        for (int i = 1; i <= 6; i++)
          Participant(id: 'p$i', name: 'Opp $i', unitCount: 5),
      ];
      final state = SessionBlocState.initial().copyWith(
        engineState: SessionState.initial().copyWith(
          participants: participants,
        ),
      );
      final avatarKeys = {
        for (final p in participants) p.id: GlobalKey(),
      };

      await tester.pumpWidget(
        _wrapWithMaterial(OpponentRow(state: state, avatarKeys: avatarKeys)),
      );
      await tester.pump();

      expect(find.byType(SingleChildScrollView), findsOneWidget);
      for (int i = 1; i <= 6; i++) {
        expect(find.text('Opp $i'), findsOneWidget);
      }
      expect(find.text('You'), findsNothing);
    });

    testWidgets('renders <=4 opponents evenly without horizontal scroll view', (
      tester,
    ) async {
      final participants = [
        const Participant(id: 'me', name: 'You', unitCount: 5, isMe: true),
        for (int i = 1; i <= 3; i++)
          Participant(id: 'p$i', name: 'Opp $i', unitCount: 5),
      ];
      final state = SessionBlocState.initial().copyWith(
        engineState: SessionState.initial().copyWith(
          participants: participants,
        ),
      );
      final avatarKeys = {
        for (final p in participants) p.id: GlobalKey(),
      };

      await tester.pumpWidget(
        _wrapWithMaterial(OpponentRow(state: state, avatarKeys: avatarKeys)),
      );
      await tester.pump();

      expect(find.byType(SingleChildScrollView), findsNothing);
      for (int i = 1; i <= 3; i++) {
        expect(find.text('Opp $i'), findsOneWidget);
      }
    });
  });

  group('GameWinOverlay', () {
    testWidgets('renders win mode with positive coins and button callbacks', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      bool playAgainTapped = false;
      bool homeTapped = false;

      await tester.pumpWidget(
        _wrapWithMaterial(
          GameWinOverlay(
            winnerId: 'me',
            winnerName: 'You',
            coinsEarned: 300,
            gameLog: const ['You played 2 Aces'],
            matchStats: const MatchStats(
              successfulBluffs: 2,
              bluffsCaught: 1,
              totalTurns: 8,
              matchDuration: Duration(minutes: 2, seconds: 15),
            ),
            onBackToHome: () => homeTapped = true,
            onPlayAgain: () => playAgainTapped = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('YOU WON!'), findsOneWidget);
      expect(find.text('DECK MASTER'), findsOneWidget);
      expect(find.text('+300'), findsOneWidget);
      expect(find.text('2m 15s'), findsOneWidget);

      await tester.ensureVisible(find.text('PLAY AGAIN'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('PLAY AGAIN'));
      await tester.pumpAndSettle();
      expect(playAgainTapped, isTrue);

      await tester.ensureVisible(find.text('HOME'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('HOME'));
      await tester.pumpAndSettle();
      expect(homeTapped, isTrue);
    });

    testWidgets('renders loss mode with negative coins', (tester) async {
      await tester.pumpWidget(
        _wrapWithMaterial(
          GameWinOverlay(
            winnerId: 'p1',
            winnerName: 'Alice',
            coinsEarned: -100,
            gameLog: const [],
            matchStats: const MatchStats(),
            onBackToHome: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('GAME OVER'), findsOneWidget);
      expect(find.text('Alice VICTORIOUS'), findsOneWidget);
      expect(find.text('-100'), findsOneWidget);
      expect(find.text('PLAY AGAIN'), findsNothing);
    });

    testWidgets('renders 0-coin mode cleanly for bot/free/spectator games', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithMaterial(
          GameWinOverlay(
            winnerId: 'me',
            winnerName: 'You',
            coinsEarned: 0,
            gameLog: const [],
            matchStats: const MatchStats(),
            onBackToHome: () {},
            onPlayAgain: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('0'), findsWidgets);
      expect(find.text('COINS'), findsOneWidget);
    });
  });

  group('ConnectionStatusIndicator', () {
    testWidgets('hides when connected and shows banner when reconnecting', (
      tester,
    ) async {
      final controller = StreamController<ConnectionStatus>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(
        _wrapWithMaterial(
          ConnectionStatusIndicator(
            statusStream: controller.stream,
            initialStatus: ConnectionStatus.connected,
          ),
        ),
      );
      expect(find.text('Reconnecting...'), findsNothing);
      expect(find.text('Disconnected'), findsNothing);

      controller.add(ConnectionStatus.reconnecting);
      await tester.pump();

      expect(find.text('Reconnecting...'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      controller.add(ConnectionStatus.disconnected);
      await tester.pump();

      expect(find.text('Disconnected'), findsOneWidget);

      controller.add(ConnectionStatus.connected);
      await tester.pump();

      expect(find.text('Disconnected'), findsNothing);
    });
  });
}
