import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/domain/models/session_enums.dart';
import 'package:veil_core/features/auth/domain/models/user_stats.dart';
import 'package:veil_core/features/profile/domain/models/user_profile.dart';
import 'package:veil_core/features/profile/presentation/screens/profile_view_screen.dart';
import 'package:veil_core/features/social/presentation/screens/leaderboard_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('LeaderboardScreen', () {
    testWidgets(
      'shows offline message when WebSocketSessionHandler is disconnected',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        when(
          () => UiTestHarness.webSocketSessionHandler.connectionStatus,
        ).thenReturn(ConnectionStatus.disconnected);
        when(
          () => UiTestHarness.webSocketSessionHandler.leaderboardStream,
        ).thenAnswer((_) => const Stream.empty());

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const LeaderboardScreen()),
        );

        expect(find.text('GLOBAL RANKINGS'), findsOneWidget);
        expect(find.text('Not connected to server'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
      },
    );

    testWidgets(
      'requests leaderboard, renders empty state, then ranked tiles and navigates to profile on tap',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final leaderboardController =
            StreamController<List<UserStats>>.broadcast();
        when(
          () => UiTestHarness.webSocketSessionHandler.connectionStatus,
        ).thenReturn(ConnectionStatus.connected);
        when(
          () => UiTestHarness.webSocketSessionHandler.leaderboardStream,
        ).thenAnswer((_) => leaderboardController.stream);
        when(
          () => UiTestHarness.profileRepository.getProfile('p1'),
        ).thenAnswer(
          (_) async => UserProfile(
            userId: 'p1',
            name: 'Champion',
            photoUrl: null,
            stats: const UserStats(
              userId: 'p1',
              name: 'Champion',
              gamesPlayed: 20,
              wins: 12,
              losses: 8,
              rank: 'Monarch',
            ),
            isOnline: true,
            isFriend: false,
            joinedDate: DateTime(2025, 1, 1),
          ),
        );

        var backCalled = false;
        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            child: LeaderboardScreen(onBack: () => backCalled = true),
          ),
        );

        verify(
          () => UiTestHarness.webSocketSessionHandler.requestLeaderboard(),
        ).called(1);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        leaderboardController.add(const []);
        await tester.pump();
        expect(find.text('No rankings available yet'), findsOneWidget);

        leaderboardController.add(const [
          UserStats(
            userId: 'p1',
            name: 'Champion',
            gamesPlayed: 20,
            wins: 12,
            losses: 8,
            rank: 'Monarch',
          ),
          UserStats(
            userId: 'p2',
            name: 'Challenger',
            gamesPlayed: 10,
            wins: 5,
            losses: 5,
            rank: 'Knight',
          ),
        ]);
        await tester.pump();

        expect(find.text('1'), findsOneWidget);
        expect(find.text('Champion'), findsOneWidget);
        expect(find.text('MONARCH'), findsOneWidget);
        expect(find.text('12 WINS'), findsOneWidget);
        expect(find.text('60.0% WR'), findsOneWidget);
        expect(find.text('2'), findsOneWidget);
        expect(find.text('Challenger'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.arrow_back));
        await tester.pump();
        expect(backCalled, isTrue);

        await tester.tap(find.text('Champion'));
        await tester.pumpAndSettle();
        expect(find.byType(ProfileViewScreen), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await leaderboardController.close();
      },
    );
  });
}
