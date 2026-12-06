import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_state.dart';
import 'package:veil_core/features/game/presentation/widgets/chat_widget.dart';
import 'package:veil_core/features/game/presentation/widgets/emoji_picker.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';
import 'package:veil_core/features/session/presentation/screens/session_screen.dart';
import 'package:veil_core/features/session/presentation/widgets/game_win_overlay.dart';
import 'package:veil_core/features/session/presentation/widgets/session_bottom_controls.dart';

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

    when(() => mockSessionBloc.handler).thenReturn(testGameSessionHandler);
    when(
      () => mockNotificationBloc.state,
    ).thenReturn(const NotificationIdle());

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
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
      child: const SessionScreen(),
    );
  }

  group('SessionScreen', () {
    testWidgets('signals client ready after entry animation completes', (
      tester,
    ) async {
      setPhoneViewport(tester);
      final state = makeSessionBlocState();

      await tester.pumpWidget(buildSubject(initialState: state));
      await tester.pump(const Duration(milliseconds: 1300));

      verify(() => testGameSessionHandler.signalClientReady()).called(1);
    });

    testWidgets('renders spectator mode cleanly', (tester) async {
      setPhoneViewport(tester);
      final state = makeSessionBlocState(isSpectator: true);

      await tester.pumpWidget(buildSubject(initialState: state));
      await tester.pump(const Duration(milliseconds: 1300));

      expect(find.text('SPECTATING'), findsOneWidget);
      expect(find.byType(SessionBottomControls), findsNothing);
    });

    testWidgets(
      'renders GameWinOverlay on finished phase and navigates home with WebSocket leaveRoom',
      (tester) async {
        setPhoneViewport(tester);
        final finishedState = makeSessionBlocState(
          currentPhase: SessionPhase.finished,
          winnerId: 'me',
        );
        whenListen(
          mockSessionBloc,
          sessionController.stream,
          initialState: finishedState,
        );

        await tester.pumpWidget(
          wrapSessionTestApp(
            sessionBloc: mockSessionBloc,
            notificationBloc: mockNotificationBloc,
            routes: {
              '/home': (_) => const Scaffold(body: Text('Home Route')),
              '/session': (_) => const SessionScreen(),
            },
            child: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => Navigator.pushNamed(
                    context,
                    '/session',
                    arguments: {'useWebSocket': true},
                  ),
                  child: const Text('Go Session'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Go Session'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1300));

        expect(find.byType(GameWinOverlay), findsOneWidget);
        expect(find.text('YOU WON!'), findsOneWidget);

        await tester.ensureVisible(find.text('HOME'));
        await tester.tap(find.text('HOME'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 400));

        verify(() => testWebSocketSessionHandler.leaveRoom('')).called(1);
        verify(
          () => mockSessionBloc.add(const SessionResetRequested()),
        ).called(1);
        expect(find.text('Home Route'), findsOneWidget);
      },
    );

    testWidgets(
      'PLAY AGAIN routes to /matchmaking for match_ public online rooms (#149)',
      (tester) async {
        setPhoneViewport(tester);
        final finishedState = makeSessionBlocState(
          roomId: 'match_12345',
          currentPhase: SessionPhase.finished,
          winnerId: 'me',
        );
        whenListen(
          mockSessionBloc,
          sessionController.stream,
          initialState: finishedState,
        );

        await tester.pumpWidget(
          wrapSessionTestApp(
            sessionBloc: mockSessionBloc,
            notificationBloc: mockNotificationBloc,
            routes: {
              '/home': (_) => const Scaffold(body: Text('Home Route')),
              '/matchmaking': (_) =>
                  const Scaffold(body: Text('Matchmaking Route')),
              '/session': (_) => const SessionScreen(),
            },
            child: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => Navigator.pushNamed(
                    context,
                    '/session',
                    arguments: {'useWebSocket': true},
                  ),
                  child: const Text('Go Session'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Go Session'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1300));

        await tester.ensureVisible(find.text('PLAY AGAIN'));
        await tester.tap(find.text('PLAY AGAIN'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 400));

        verify(() => testWebSocketSessionHandler.leaveRoom('')).called(1);
        verify(
          () => mockSessionBloc.add(const SessionResetRequested()),
        ).called(1);
        expect(find.text('Matchmaking Route'), findsOneWidget);
      },
    );

    testWidgets(
      'toggles chat and emoji overlays with mutual exclusion when enableGameChat is true',
      (tester) async {
        setPhoneViewport(tester);
        AppConfig.instance.enableGameChat = true;
        final state = makeSessionBlocState();

        await tester.pumpWidget(buildSubject(initialState: state));
        await tester.pump(const Duration(milliseconds: 1300));

        expect(find.byType(ChatWidget), findsNothing);
        expect(find.byType(EmojiPicker), findsNothing);

        await tester.tap(find.byIcon(Icons.chat_bubble_outline));
        await tester.pump();
        expect(find.byType(ChatWidget), findsOneWidget);
        expect(find.byType(EmojiPicker), findsNothing);

        await tester.tap(find.byIcon(Icons.emoji_emotions_outlined));
        await tester.pump();
        expect(find.byType(ChatWidget), findsNothing);
        expect(find.byType(EmojiPicker), findsOneWidget);

        await tester.tap(find.byIcon(Icons.chat_bubble_outline));
        await tester.pump();
        expect(find.byType(ChatWidget), findsOneWidget);
        expect(find.byType(EmojiPicker), findsNothing);
      },
    );

    testWidgets(
      'shows Leave Game dialog on back pop and leaves to /home when confirmed',
      (tester) async {
        setPhoneViewport(tester);
        final state = makeSessionBlocState();

        await tester.pumpWidget(
          buildSubject(
            initialState: state,
            routes: {'/home': (_) => const Scaffold(body: Text('Home Route'))},
          ),
        );
        await tester.pump(const Duration(milliseconds: 1300));

        final BuildContext sessionContext = tester.element(
          find.byType(SessionScreen),
        );
        unawaited(Navigator.of(sessionContext).maybePop());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Leave Game?'), findsOneWidget);
        expect(
          find.text('Are you sure you want to leave the game?'),
          findsOneWidget,
        );

        await tester.tap(find.text('Cancel'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Leave Game?'), findsNothing);
        expect(find.byType(SessionScreen), findsOneWidget);

        unawaited(Navigator.of(sessionContext).maybePop());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Leave Game?'), findsOneWidget);

        await tester.tap(find.text('Leave'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        verify(
          () => mockSessionBloc.add(const SessionResetRequested()),
        ).called(1);
        expect(find.text('Home Route'), findsOneWidget);
      },
    );

    testWidgets(
      'handles SessionShowSnackBar and SessionShowTurnPopup side effects cleanly',
      (tester) async {
        setPhoneViewport(tester);
        final initialState = makeSessionBlocState();

        await tester.pumpWidget(buildSubject(initialState: initialState));
        await tester.pump(const Duration(milliseconds: 1300));

        sessionController.add(
          initialState.copyWith(
            effect: () => const SessionShowSnackBar('Sync issue', isError: true),
          ),
        );
        await tester.pump();

        verify(
          () => mockNotificationBloc.add(
            const ShowErrorNotification('Sync issue'),
          ),
        ).called(1);

        sessionController.add(
          initialState.copyWith(
            effect: () => const SessionShowTurnPopup('YOUR TURN'),
          ),
        );
        await tester.pump();
        expect(find.text('YOUR TURN'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 1600));
        expect(find.text('YOUR TURN'), findsNothing);
      },
    );
  });
}
