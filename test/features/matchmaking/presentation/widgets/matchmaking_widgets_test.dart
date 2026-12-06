import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/core/theme/colors.dart';
import 'package:veil_core/features/matchmaking/presentation/bloc/matchmaking_event.dart';
import 'package:veil_core/features/matchmaking/presentation/widgets/empty_slot.dart';
import 'package:veil_core/features/matchmaking/presentation/widgets/matchmaking_connection_banner.dart';
import 'package:veil_core/features/matchmaking/presentation/widgets/matchmaking_header.dart';
import 'package:veil_core/features/matchmaking/presentation/widgets/matchmaking_orbit.dart';
import 'package:veil_core/features/matchmaking/presentation/widgets/matchmaking_participants_grid.dart';
import 'package:veil_core/features/matchmaking/presentation/widgets/matchmaking_status_view.dart';
import 'package:veil_core/features/matchmaking/presentation/widgets/matchmaking_timeout_dialog.dart';
import 'package:veil_core/features/matchmaking/presentation/widgets/participant_card.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
    registerFallbackValue(StartMatchmaking());
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('MatchmakingStatusView', () {
    testWidgets('displays searching and found states accurately', (
      tester,
    ) async {
      final palette = AppColors.getPalette(AppThemeMode.classic);

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Scaffold(
            body: MatchmakingStatusView(
              isMatchFound: false,
              participantCount: 2,
              palette: palette,
            ),
          ),
        ),
      );

      expect(find.text('Looking for players...'), findsOneWidget);
      expect(find.text('Players found: 2 / 5'), findsOneWidget);

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Scaffold(
            body: MatchmakingStatusView(
              isMatchFound: true,
              participantCount: 5,
              palette: palette,
            ),
          ),
        ),
      );

      expect(find.text('Match Found!'), findsOneWidget);
      expect(find.text('Players found: 5 / 5'), findsOneWidget);
    });
  });

  group('MatchmakingOrbit', () {
    testWidgets('renders 4 orbiting cards driven by AnimationController', (
      tester,
    ) async {
      final controller = AnimationController(
        vsync: const TestVSync(),
        duration: const Duration(seconds: 2),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Scaffold(
            body: Center(child: MatchmakingOrbit(controller: controller)),
          ),
        ),
      );

      expect(find.byIcon(Icons.style), findsNWidgets(4));

      controller.value = 0.5;
      await tester.pump();
      expect(find.byIcon(Icons.style), findsNWidgets(4));
    });
  });

  group('MatchmakingParticipantsGrid, ParticipantCard, EmptySlot', () {
    testWidgets('deduplicates, puts isMe first, and fills remaining empty slots', (
      tester,
    ) async {
      UiTestHarness.setTestScreenSize(tester);

      const pOther = Participant(
        id: 'u2',
        name: 'Alice',
        rank: 'Knight',
        unitCount: 0,
      );
      const pMe = Participant(
        id: 'u1',
        name: 'Bob',
        rank: 'King',
        unitCount: 0,
        isMe: true,
      );
      const pDup = Participant(
        id: 'u2',
        name: 'Alice Duplicate',
        unitCount: 0,
      );

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: const Scaffold(
            body: MatchmakingParticipantsGrid(
              participants: [pOther, pMe, pDup],
            ),
          ),
        ),
      );

      expect(find.byType(ParticipantCard), findsNWidgets(2));
      expect(find.byType(EmptySlot), findsNWidgets(3));
      expect(find.text('Me'), findsOneWidget);
      expect(find.text('KING'), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('KNIGHT'), findsOneWidget);
      expect(find.text('Waiting...'), findsNWidgets(3));

      // Verify sorting: 'Me' appears before 'Alice' vertically/horizontally
      final mePos = tester.getTopLeft(find.text('Me'));
      final alicePos = tester.getTopLeft(find.text('Alice'));
      expect(mePos.dx < alicePos.dx, isTrue);
    });
  });

  group('MatchmakingHeader', () {
    testWidgets('shows countdown, highlights <= 10s, and invokes onClose', (
      tester,
    ) async {
      final controller = AnimationController(
        vsync: const TestVSync(),
        duration: const Duration(milliseconds: 500),
      );
      addTearDown(controller.dispose);

      final palette = AppColors.getPalette(AppThemeMode.classic);
      var closed = false;

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Scaffold(
            body: MatchmakingHeader(
              secondsRemaining: 8,
              onClose: () => closed = true,
              palette: palette,
              pulseAnimation: controller,
            ),
          ),
        ),
      );

      expect(find.text('Finding a Match'), findsOneWidget);
      final countdownFinder = find.text('Starting in: 8 seconds');
      expect(countdownFinder, findsOneWidget);
      final textWidget = tester.widget<Text>(countdownFinder);
      expect(textWidget.style?.color, palette.danger);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      expect(closed, isTrue);
    });
  });

  group('MatchmakingConnectionBanner', () {
    testWidgets('hides when connected and displays correct text for other states', (
      tester,
    ) async {
      final controller = AnimationController(
        vsync: const TestVSync(),
        duration: const Duration(milliseconds: 500),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Scaffold(
            body: MatchmakingConnectionBanner(
              status: ConnectionStatus.connected,
              pulseController: controller,
            ),
          ),
        ),
      );
      expect(find.text('Reconnecting to server...'), findsNothing);
      expect(find.text('Connection Lost'), findsNothing);

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Scaffold(
            body: MatchmakingConnectionBanner(
              status: ConnectionStatus.reconnecting,
              pulseController: controller,
            ),
          ),
        ),
      );
      expect(find.text('Reconnecting to server...'), findsOneWidget);

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Scaffold(
            body: MatchmakingConnectionBanner(
              status: ConnectionStatus.failed,
              pulseController: controller,
            ),
          ),
        ),
      );
      expect(find.text('Connection Lost'), findsOneWidget);
    });
  });

  group('MatchmakingTimeoutDialog', () {
    testWidgets('Wait closes dialog and Leave dispatches CancelMatchmaking and pops screen', (
      tester,
    ) async {
      UiTestHarness.setTestScreenSize(tester);
      final palette = AppColors.getPalette(AppThemeMode.classic);
      final bloc = MockMatchmakingBloc();

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (innerContext) => Scaffold(
                        body: ElevatedButton(
                          onPressed: () => showMatchmakingTimeoutDialog(
                            innerContext,
                            palette,
                            bloc,
                          ),
                          child: const Text('TRIGGER DIALOG'),
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('HOME'),
              ),
            ),
          ),
        ),
      );

      // Push inner screen and open dialog -> tap Wait
      await tester.tap(find.text('HOME'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('TRIGGER DIALOG'));
      await tester.pump();

      expect(find.text('15 Seconds Remaining!'), findsOneWidget);
      expect(find.text('Closing in 5 seconds...'), findsOneWidget);

      await tester.tap(find.text('Wait'));
      await tester.pumpAndSettle();
      expect(find.byType(MatchmakingTimeoutDialog), findsNothing);
      expect(find.text('TRIGGER DIALOG'), findsOneWidget);

      // Re-open dialog -> tap Leave
      await tester.tap(find.text('TRIGGER DIALOG'));
      await tester.pump();
      await tester.tap(find.text('Leave'));
      await tester.pumpAndSettle();

      verify(
        () => bloc.add(any(that: isA<CancelMatchmaking>())),
      ).called(1);
      expect(find.byType(MatchmakingTimeoutDialog), findsNothing);
      expect(find.text('TRIGGER DIALOG'), findsOneWidget);
    });

    testWidgets('auto-closes after 5 second countdown', (tester) async {
      UiTestHarness.setTestScreenSize(tester);
      final palette = AppColors.getPalette(AppThemeMode.classic);
      final bloc = MockMatchmakingBloc();

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () =>
                    showMatchmakingTimeoutDialog(context, palette, bloc),
                child: const Text('OPEN'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN'));
      await tester.pump();
      expect(find.text('Closing in 5 seconds...'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      expect(find.byType(MatchmakingTimeoutDialog), findsNothing);
    });
  });
}
