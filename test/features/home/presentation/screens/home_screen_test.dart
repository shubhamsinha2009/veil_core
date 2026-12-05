import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/core/constants/sound_assets.dart';
import 'package:veil_core/core/engine/domain/models/session_state.dart';
import 'package:veil_core/core/models/system_status.dart';
import 'package:veil_core/features/auth/domain/models/user_stats.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_state.dart';
import 'package:veil_core/features/home/presentation/screens/home_screen.dart';
import 'package:veil_core/features/home/presentation/widgets/coming_soon_modal.dart';
import 'package:veil_core/features/home/presentation/widgets/insufficient_coins_dialog.dart';
import 'package:veil_core/features/home/presentation/widgets/rejoin_game_dialog.dart';
import 'package:veil_core/features/home/presentation/widgets/system_status_diagnostics_modal.dart';
import 'package:veil_core/features/settings/presentation/screens/settings_screen.dart';
import 'package:veil_core/features/social/presentation/screens/friends_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('HomeScreen', () {
    testWidgets(
      'renders user info, plays lobby ambience, and opens diagnostics modal on status capsule tap',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final mockUser = UiTestHarness.createMockAuthUser(
          displayName: 'Arthur Pendelton',
        );
        const stats = UserStats(
          userId: 'test-uid',
          name: 'Arthur Pendelton',
          gamesPlayed: 10,
          wins: 6,
          losses: 4,
          rank: 'Baron',
          coins: 500,
        );
        final authBloc = UiTestHarness.createDefaultAuthBloc(
          state: Authenticated(mockUser, stats: stats),
        );
        when(
          () => UiTestHarness.greetingService.getTimeBasedGreeting(),
        ).thenReturn('Good Evening');
        when(
          () => UiTestHarness.systemStatusService.currentStatus,
        ).thenReturn(SystemStatus.healthy());

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const HomeScreen(),
          ),
        );
        await tester.pump();

        verify(
          () => UiTestHarness.audioService.playBgm(SoundAssets.lobbyAmbience),
        ).called(1);

        expect(find.text('GOOD EVENING'), findsOneWidget);
        expect(find.text('Arthur'), findsOneWidget);
        expect(find.text('Baron'), findsOneWidget);
        expect(find.text('500'), findsOneWidget);
        expect(find.text('SYSTEM HEALTHY'), findsOneWidget);

        await tester.tap(find.text('SYSTEM HEALTHY'));
        await tester.pumpAndSettle();

        expect(find.byType(SystemStatusDiagnosticsModal), findsOneWidget);
        expect(
          find.text('Multiplayer engine and cloud services are active.'),
          findsOneWidget,
        );

        await tester.tap(find.text('REFRESH ALL'));
        await tester.pumpAndSettle();
        expect(find.byType(SystemStatusDiagnosticsModal), findsNothing);
      },
    );

    testWidgets(
      'shows InsufficientCoinsDialog when PLAY ONLINE tapped with < 100 coins',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final mockUser = UiTestHarness.createMockAuthUser();
        const lowCoinStats = UserStats(
          userId: 'test-uid',
          name: 'Player',
          coins: 50,
        );
        final authBloc = UiTestHarness.createDefaultAuthBloc(
          state: Authenticated(mockUser, stats: lowCoinStats),
        );

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const HomeScreen(),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('PLAY ONLINE'));
        await tester.pumpAndSettle();

        expect(find.byType(InsufficientCoinsDialog), findsOneWidget);
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.byType(InsufficientCoinsDialog), findsNothing);
      },
    );

    testWidgets(
      'navigates to /matchmaking when PLAY ONLINE tapped with >= 100 coins',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final mockUser = UiTestHarness.createMockAuthUser();
        const okCoinStats = UserStats(
          userId: 'test-uid',
          name: 'Player',
          coins: 200,
        );
        final authBloc = UiTestHarness.createDefaultAuthBloc(
          state: Authenticated(mockUser, stats: okCoinStats),
        );

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const HomeScreen(),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('PLAY ONLINE'));
        await tester.pumpAndSettle();

        expect(find.text('ROUTE:/matchmaking'), findsOneWidget);
      },
    );

    testWidgets(
      'shows RejoinGameDialog when active session exists and starts new game on New Game tap',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        when(
          () => UiTestHarness.webSocketSessionHandler.currentSessionState,
        ).thenReturn(SessionState.initial().copyWith(roomId: 'room-42'));

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const HomeScreen()),
        );
        await tester.pump();

        expect(find.text('RESUME GAME'), findsOneWidget);
        await tester.tap(find.text('RESUME GAME'));
        await tester.pumpAndSettle();

        expect(find.byType(RejoinGameDialog), findsOneWidget);
        await tester.tap(find.text('New Game'));
        await tester.pumpAndSettle();

        verify(
          () => UiTestHarness.webSocketSessionHandler.leaveRoom(''),
        ).called(1);
        verify(
          () => UiTestHarness.webSocketSessionHandler.resetGameSession(),
        ).called(1);
        expect(find.text('ROUTE:/matchmaking'), findsOneWidget);
      },
    );

    testWidgets(
      'shows ComingSoonModal for disabled tabs and switches IndexedStack for enabled tabs',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        AppConfig.instance.enableInnerCircle = true;
        AppConfig.instance.enableGlobalRankings = false;

        final statusController = StreamController<SystemStatus>.broadcast();
        when(
          () => UiTestHarness.systemStatusService.statusStream,
        ).thenAnswer((_) => statusController.stream);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const HomeScreen()),
        );
        await tester.pump();

        // Tap Leaderboard tab (index 2, disabled -> ComingSoonModal)
        await tester.tap(
          find.descendant(
            of: find.byType(BottomNavigationBar),
            matching: find.byIcon(Icons.emoji_events_outlined),
          ),
        );
        await tester.pump(const Duration(milliseconds: 700));

        expect(find.byType(ComingSoonModal), findsOneWidget);
        expect(find.text('Global Rankings'), findsOneWidget);
        await tester.tap(find.text('GOT IT'));
        await tester.pumpAndSettle();

        // Tap Friends tab (index 1, enabled -> switches IndexedStack)
        await tester.tap(
          find.descendant(
            of: find.byType(BottomNavigationBar),
            matching: find.byIcon(Icons.people_outline),
          ),
        );
        await tester.pump();
        expect(find.byType(FriendsScreen), findsOneWidget);
        expect(find.text('THE INNER CIRCLE'), findsOneWidget);

        // Tap Settings tab (index 4 -> SettingsScreen)
        await tester.tap(
          find.descendant(
            of: find.byType(BottomNavigationBar),
            matching: find.byIcon(Icons.settings_outlined),
          ),
        );
        await tester.pump();
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(find.text('SETTINGS'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await statusController.close();
      },
    );
  });
}
