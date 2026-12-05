import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/models/system_status.dart';
import 'package:veil_core/core/theme/colors.dart';
import 'package:veil_core/features/auth/domain/models/user_stats.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_state.dart';
import 'package:veil_core/features/home/presentation/bloc/home_bloc.dart';
import 'package:veil_core/features/home/presentation/bloc/home_event.dart';
import 'package:veil_core/features/home/presentation/bloc/home_state.dart';
import 'package:veil_core/features/home/presentation/widgets/home_dashboard.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
    registerFallbackValue(HomeStarted());
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  Widget buildDashboard({
    required HomeBloc homeBloc,
    required HomeState homeState,
    AuthState? authState,
  }) {
    final authBloc = UiTestHarness.createDefaultAuthBloc(state: authState);
    return UiTestHarness.wrapWithApp(
      authBloc: authBloc,
      child: BlocProvider<HomeBloc>.value(
        value: homeBloc,
        child: Scaffold(
          body: HomeDashboard(
            palette: AppColors.getPalette(AppThemeMode.classic),
            homeState: homeState,
          ),
        ),
      ),
    );
  }

  group('HomeDashboard', () {
    testWidgets(
      'displays authenticated stats, REFILL chip when coins < 100, and dispatches refill & card events',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final homeBloc = MockHomeBloc();
        final homeState = HomeState(
          systemStatus: SystemStatus.healthy(),
          hasActiveSession: false,
          greeting: 'Good Morning',
        );
        when(() => homeBloc.state).thenReturn(homeState);

        final mockUser = UiTestHarness.createMockAuthUser(
          displayName: 'Elena Vance',
        );
        const stats = UserStats(
          userId: 'u1',
          name: 'Elena Vance',
          gamesPlayed: 20,
          wins: 15,
          losses: 5,
          rank: 'Duke',
          coins: 40,
        );

        await tester.pumpWidget(
          buildDashboard(
            homeBloc: homeBloc,
            homeState: homeState,
            authState: Authenticated(mockUser, stats: stats),
          ),
        );

        expect(find.text('GOOD MORNING'), findsOneWidget);
        expect(find.text('Elena'), findsOneWidget);
        expect(find.text('Duke'), findsOneWidget);
        expect(find.text('40'), findsOneWidget);
        expect(find.text('15'), findsOneWidget);
        expect(find.text('5'), findsOneWidget);
        expect(find.text('20'), findsOneWidget);
        expect(find.text('75.0%'), findsOneWidget);
        expect(find.text('REFILL'), findsOneWidget);
        expect(find.text('PLAY ONLINE'), findsOneWidget);
        expect(find.text('Entry: 100 Coins'), findsOneWidget);

        await tester.tap(find.text('REFILL'));
        await tester.tap(find.text('PLAY ONLINE'));
        await tester.tap(find.text('CREATE\nROOM'));
        await tester.tap(find.text('JOIN\nROOM'));

        await tester.ensureVisible(find.text('BOT\nMATCH'));
        await tester.tap(find.text('FRIENDS\nMATCH'));
        await tester.tap(find.text('BOT\nMATCH'));

        await tester.ensureVisible(find.text('Daily Challenge'));
        await tester.tap(find.text('Daily Challenge'));
        await tester.pump();

        verify(
          () => homeBloc.add(any(that: isA<HomeRefillCoinsClicked>())),
        ).called(1);
        verify(
          () => homeBloc.add(any(that: isA<HomePlayOnlineClicked>())),
        ).called(1);
        verify(
          () => homeBloc.add(any(that: isA<HomeCreateRoomClicked>())),
        ).called(1);
        verify(
          () => homeBloc.add(any(that: isA<HomeJoinRoomClicked>())),
        ).called(1);
        verify(
          () => homeBloc.add(any(that: isA<HomeFriendsMatchClicked>())),
        ).called(1);
        verify(
          () => homeBloc.add(any(that: isA<HomeBotMatchClicked>())),
        ).called(1);
        verify(
          () => homeBloc.add(any(that: isA<HomeDailyChallengeClicked>())),
        ).called(1);
      },
    );

    testWidgets(
      'displays RESUME GAME banner when hasActiveSession is true and hides REFILL when coins >= 100',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final homeBloc = MockHomeBloc();
        final homeState = HomeState(
          systemStatus: SystemStatus.healthy(),
          hasActiveSession: true,
          greeting: 'Good Afternoon',
        );
        when(() => homeBloc.state).thenReturn(homeState);

        final mockUser = UiTestHarness.createMockAuthUser(displayName: 'Sam');
        const stats = UserStats(
          userId: 'u2',
          name: 'Sam',
          coins: 500,
        );

        await tester.pumpWidget(
          buildDashboard(
            homeBloc: homeBloc,
            homeState: homeState,
            authState: Authenticated(mockUser, stats: stats),
          ),
        );

        expect(find.text('REFILL'), findsNothing);
        expect(find.text('GAME IN PROGRESS'), findsOneWidget);
        expect(find.text('RESUME GAME'), findsOneWidget);
        expect(find.text('Tap to rejoin'), findsOneWidget);
      },
    );
  });
}
