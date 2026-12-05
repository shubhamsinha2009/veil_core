import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/core/error/failure.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_state.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';
import 'package:veil_core/features/session/presentation/screens/lobby_screen.dart';
import 'package:veil_core/features/session/presentation/widgets/participant_avatar.dart';
import 'package:veil_core/shared/components/primary_button.dart';

import '../../../../helpers/session_ui_test_harness.dart';

void main() {
  late MockSessionBloc mockSessionBloc;
  late MockAppNotificationBloc mockNotificationBloc;
  late StreamController<SessionBlocState> sessionController;

  setUpAll(() async {
    await initSessionUiTestHarness();
  });

  setUp(() {
    resetSessionUiTestMocks();
    mockSessionBloc = MockSessionBloc();
    mockNotificationBloc = MockAppNotificationBloc();
    sessionController = StreamController<SessionBlocState>.broadcast();

    when(
      () => mockSessionBloc.handler,
    ).thenReturn(testWebSocketSessionHandler);
    when(
      () => mockNotificationBloc.state,
    ).thenReturn(const NotificationIdle());
  });

  tearDown(() async {
    await sessionController.close();
    await mockSessionBloc.close();
    await mockNotificationBloc.close();
  });

  Widget buildSubject({
    required SessionBlocState initialState,
    Map<String, WidgetBuilder>? routes,
  }) {
    whenListen(
      mockSessionBloc,
      sessionController.stream,
      initialState: initialState,
    );
    return wrapSessionTestApp(
      sessionBloc: mockSessionBloc,
      notificationBloc: mockNotificationBloc,
      routes: routes,
      child: const LobbyScreen(),
    );
  }

  group('LobbyScreen', () {
    testWidgets(
      'displays room code, participant grid, and waiting state when fewer than 2 players',
      (tester) async {
        setPhoneViewport(tester);
        final state = makeSessionBlocState(
          roomId: 'ROOM42',
          currentPhase: SessionPhase.lobby,
          participants: const [
            Participant(
              id: 'me',
              sessionId: 'me',
              name: 'You',
              unitCount: 0,
              isMe: true,
            ),
          ],
        );

        await tester.pumpWidget(buildSubject(initialState: state));
        await tester.pump();

        expect(find.text('ROOM CODE'), findsOneWidget);
        expect(find.text('ROOM42'), findsOneWidget);
        expect(find.text('PARTICIPANTS (1/10)'), findsOneWidget);
        expect(find.byType(ParticipantAvatar), findsOneWidget);
        expect(find.text('You'), findsOneWidget);
        expect(find.text('(You)'), findsOneWidget);
        expect(find.text('Waiting for players...'), findsOneWidget);
        expect(find.byType(PrimaryButton), findsNothing);
      },
    );

    testWidgets(
      'copies room code to clipboard and shows snackbar when copy button tapped',
      (tester) async {
        setPhoneViewport(tester);
        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>?;
                copiedText = args?['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final state = makeSessionBlocState(
          roomId: 'VEIL99',
          currentPhase: SessionPhase.lobby,
          participants: const [
            Participant(
              id: 'me',
              sessionId: 'me',
              name: 'You',
              unitCount: 0,
              isMe: true,
            ),
          ],
        );

        await tester.pumpWidget(buildSubject(initialState: state));
        await tester.pump();

        await tester.tap(find.byIcon(Icons.copy));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(copiedText, 'VEIL99');
        expect(find.text('Room code copied!'), findsOneWidget);
      },
    );

    testWidgets(
      'shows START SESSION when 2+ players and starts private game on tap',
      (tester) async {
        setPhoneViewport(tester);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              SystemChannels.platform,
              (call) async => null,
            );
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final state = makeSessionBlocState(
          roomId: 'ROOM42',
          currentPhase: SessionPhase.lobby,
          participants: makeTestParticipants(),
        );

        await tester.pumpWidget(buildSubject(initialState: state));
        await tester.pump();

        expect(find.text('PARTICIPANTS (2/10)'), findsOneWidget);
        expect(find.text('Ready'), findsOneWidget);
        expect(find.text('Waiting for players...'), findsNothing);
        expect(find.text('START SESSION'), findsOneWidget);

        await tester.tap(find.text('START SESSION'));
        await tester.pump();

        verify(
          () => testWebSocketSessionHandler.startPrivateGame('ROOM42'),
        ).called(1);
      },
    );

    testWidgets(
      'dispatches error notification and clears session error on failure',
      (tester) async {
        setPhoneViewport(tester);
        final initialState = makeSessionBlocState(
          roomId: 'ROOM42',
          currentPhase: SessionPhase.lobby,
          participants: const [],
        );

        await tester.pumpWidget(buildSubject(initialState: initialState));
        await tester.pump();

        sessionController.add(
          initialState.copyWith(failure: const SessionFailure('Room is full')),
        );
        await tester.pump();

        verify(
          () => mockNotificationBloc.add(
            const ShowErrorNotification('Room is full'),
          ),
        ).called(1);
        verify(
          () => mockSessionBloc.add(const SessionErrorCleared()),
        ).called(1);
      },
    );

    testWidgets('navigates to /session when phase transitions out of lobby', (
      tester,
    ) async {
      setPhoneViewport(tester);
      Object? routeArgs;
      final initialState = makeSessionBlocState(
        roomId: 'ROOM42',
        currentPhase: SessionPhase.lobby,
        participants: makeTestParticipants(),
      );

      await tester.pumpWidget(
        buildSubject(
          initialState: initialState,
          routes: {
            '/session': (context) {
              routeArgs = ModalRoute.of(context)?.settings.arguments;
              return const Scaffold(body: Text('Session Destination'));
            },
          },
        ),
      );
      await tester.pump();

      sessionController.add(
        makeSessionBlocState(
          roomId: 'ROOM42',
          currentPhase: SessionPhase.starting,
          participants: makeTestParticipants(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Session Destination'), findsOneWidget);
      expect(routeArgs, {'useWebSocket': true});
    });

    testWidgets('back button leaves WebSocket room and pops lobby route', (
      tester,
    ) async {
      setPhoneViewport(tester);
      final state = makeSessionBlocState(
        roomId: 'ROOM42',
        currentPhase: SessionPhase.lobby,
        participants: const [],
      );
      whenListen(mockSessionBloc, sessionController.stream, initialState: state);

      await tester.pumpWidget(
        wrapSessionTestApp(
          sessionBloc: mockSessionBloc,
          notificationBloc: mockNotificationBloc,
          routes: {'/lobby': (_) => const LobbyScreen()},
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.pushNamed(context, '/lobby'),
                child: const Text('Open Lobby'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Lobby'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(LobbyScreen), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      verify(() => testWebSocketSessionHandler.leaveRoom('ROOM42')).called(1);
      expect(find.byType(LobbyScreen), findsNothing);
      expect(find.text('Open Lobby'), findsOneWidget);
    });
  });
}
