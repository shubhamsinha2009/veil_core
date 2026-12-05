import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/features/matchmaking/presentation/screens/matchmaking_screen.dart';
import 'package:veil_core/features/matchmaking/presentation/widgets/matchmaking_orbit.dart';
import 'package:veil_core/features/matchmaking/presentation/widgets/matchmaking_participants_grid.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('MatchmakingScreen', () {
    testWidgets(
      'starts matchmaking, updates participants, swaps handler on connect, and navigates to /session when match found',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);

        final sessionController = StreamController<SessionState>.broadcast();
        final statusController = StreamController<ConnectionStatus>.broadcast();
        final sessionBloc = UiTestHarness.createDefaultSessionBloc();

        when(
          () => UiTestHarness.webSocketSessionHandler.connectionStatus,
        ).thenReturn(ConnectionStatus.connected);
        when(
          () => UiTestHarness.webSocketSessionHandler.sessionStateStream,
        ).thenAnswer((_) => sessionController.stream);
        when(
          () => UiTestHarness.webSocketSessionHandler.connectionStatusStream,
        ).thenAnswer((_) => statusController.stream);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            sessionBloc: sessionBloc,
            child: const MatchmakingScreen(),
          ),
        );
        await tester.pump();

        verify(
          () => UiTestHarness.webSocketSessionHandler.resetGameSession(),
        ).called(1);
        verify(
          () => UiTestHarness.webSocketSessionHandler.joinMatchmaking(),
        ).called(1);

        expect(find.text('Finding a Match'), findsOneWidget);
        expect(find.text('Looking for players...'), findsOneWidget);
        expect(find.text('Players found: 0 / 5'), findsOneWidget);
        expect(find.byType(MatchmakingOrbit), findsOneWidget);
        expect(find.byType(MatchmakingParticipantsGrid), findsOneWidget);

        // Transition status through connecting -> connected to trigger handler swap
        statusController.add(ConnectionStatus.connecting);
        await tester.pump();
        expect(find.text('Reconnecting to server...'), findsOneWidget);

        statusController.add(ConnectionStatus.connected);
        await tester.pump();
        verify(
          () => sessionBloc.add(any(that: isA<SessionHandlerSwapped>())),
        ).called(1);

        // Emit participants and thinking phase -> Match Found!
        sessionController.add(
          SessionState(
            roomId: 'room-77',
            participants: const [
              Participant(id: 'me', name: 'Hero', unitCount: 0, isMe: true),
              Participant(id: 'p2', name: 'Rival', unitCount: 0),
            ],
            myHand: const [],
            pileCount: 0,
            currentPhase: SessionPhase.thinking,
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('Match Found!'), findsOneWidget);
        expect(find.text('Players found: 2 / 5'), findsOneWidget);

        // Advance past AppConfig.instance.matchmakingDelaySeconds (1s)
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('ROUTE:/session'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await sessionController.close();
        await statusController.close();
      },
    );

    testWidgets(
      'tapping close button cancels matchmaking and pops route',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);

        when(
          () => UiTestHarness.webSocketSessionHandler.connectionStatus,
        ).thenReturn(ConnectionStatus.connected);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            child: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const MatchmakingScreen(),
                      ),
                    );
                  },
                  child: const Text('OPEN MATCHMAKING'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN MATCHMAKING'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(MatchmakingScreen), findsOneWidget);

        await tester.tap(find.byIcon(Icons.close));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        verify(
          () => UiTestHarness.webSocketSessionHandler.cancelMatchmaking(),
        ).called(1);
        expect(find.byType(MatchmakingScreen), findsNothing);
        expect(find.text('OPEN MATCHMAKING'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
