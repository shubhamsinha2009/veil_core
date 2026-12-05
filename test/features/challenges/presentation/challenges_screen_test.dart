import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/features/challenges/domain/models/daily_challenge.dart';
import 'package:veil_core/features/challenges/presentation/bloc/challenges_bloc.dart';
import 'package:veil_core/features/challenges/presentation/challenges_screen.dart';

import '../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
    registerFallbackValue(LoadChallenges());
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  Widget buildScreen(ChallengesBloc bloc) {
    return UiTestHarness.wrapWithApp(
      child: BlocProvider<ChallengesBloc>.value(
        value: bloc,
        child: const ChallengesScreen(),
      ),
    );
  }

  group('ChallengesScreen', () {
    testWidgets('shows loading spinner when state is ChallengesLoading', (
      tester,
    ) async {
      UiTestHarness.setTestScreenSize(tester);
      final bloc = MockChallengesBloc();
      when(() => bloc.state).thenReturn(ChallengesLoading());

      await tester.pumpWidget(buildScreen(bloc));

      expect(find.text('DAILY CHALLENGES'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('shows error message when state is ChallengesError', (
      tester,
    ) async {
      UiTestHarness.setTestScreenSize(tester);
      final bloc = MockChallengesBloc();
      when(() => bloc.state).thenReturn(ChallengesError('Failed to load'));

      await tester.pumpWidget(buildScreen(bloc));

      expect(find.text('Failed to load'), findsOneWidget);
    });

    testWidgets(
      'renders in-progress, claimable, and claimed challenges and dispatches ClaimChallenge',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final bloc = MockChallengesBloc();
        final challenges = [
          DailyChallenge(
            id: 'c1',
            title: 'Win 3 Matches',
            description: 'Defeat opponents in online games',
            goal: 3,
            reward: 250,
            type: 'wins',
            current: 1,
            completed: false,
            isClaimed: false,
          ),
          DailyChallenge(
            id: 'c2',
            title: 'Play 5 Games',
            description: 'Complete 5 full sessions',
            goal: 5,
            reward: 400,
            type: 'games_played',
            current: 5,
            completed: true,
            isClaimed: false,
          ),
          DailyChallenge(
            id: 'c3',
            title: 'Coin Collector',
            description: 'Earn 1000 coins',
            goal: 1000,
            reward: 500,
            type: 'coins_won',
            current: 1000,
            completed: true,
            isClaimed: true,
          ),
        ];
        when(() => bloc.state).thenReturn(ChallengesLoaded(challenges));

        await tester.pumpWidget(buildScreen(bloc));

        expect(find.text('WIN 3 MATCHES'), findsOneWidget);
        expect(find.text('1 / 3'), findsOneWidget);
        expect(find.text('IN PROGRESS'), findsOneWidget);

        expect(find.text('PLAY 5 GAMES'), findsOneWidget);
        expect(find.text('5 / 5'), findsOneWidget);
        expect(find.text('CLAIM'), findsOneWidget);

        expect(find.text('COIN COLLECTOR'), findsOneWidget);
        expect(find.text('CLAIMED'), findsOneWidget);

        await tester.tap(find.text('CLAIM'));
        await tester.pump();

        verify(
          () => bloc.add(
            any(
              that: isA<ClaimChallenge>().having(
                (e) => e.challengeId,
                'challengeId',
                'c2',
              ),
            ),
          ),
        ).called(1);
      },
    );
  });
}
