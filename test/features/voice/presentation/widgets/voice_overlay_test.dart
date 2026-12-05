import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/error/failure.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/features/voice/presentation/bloc/voice_bloc.dart';
import 'package:veil_core/features/voice/presentation/widgets/voice_overlay.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  Widget buildOverlay(VoiceBloc voiceBloc) {
    return UiTestHarness.wrapWithApp(
      child: BlocProvider<VoiceBloc>.value(
        value: voiceBloc,
        child: Scaffold(
          body: SizedBox.expand(
            child: VoiceOverlay(
              sessionHandler: UiTestHarness.voiceSessionHandler,
            ),
          ),
        ),
      ),
    );
  }

  group('VoiceOverlay', () {
    testWidgets(
      'renders SPEAK button when idle and calls raiseHand on tap',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final voiceBloc = MockVoiceBloc();
        when(() => voiceBloc.state).thenReturn(const VoiceState());

        await tester.pumpWidget(buildOverlay(voiceBloc));

        expect(find.text('SPEAK'), findsOneWidget);
        await tester.tap(find.text('SPEAK'));
        await tester.pump();

        verify(() => UiTestHarness.voiceSessionHandler.raiseHand()).called(1);
      },
    );

    testWidgets(
      'renders queue position and WAITING button when user is queued',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final voiceBloc = MockVoiceBloc();
        when(() => voiceBloc.state).thenReturn(
          const VoiceState(
            currentSpeakerId: 'u2',
            queue: ['u3', 'me'],
            timeRemainingS: 4,
            isMyTurn: false,
            myQueuePosition: 1,
          ),
        );

        await tester.pumpWidget(buildOverlay(voiceBloc));

        expect(find.text('In Queue: 2'), findsOneWidget);
        expect(find.text('Position: #2'), findsOneWidget);
        expect(find.text('User u2 Speaking... (4s)'), findsOneWidget);
        expect(find.text('WAITING #2'), findsOneWidget);

        await tester.tap(find.text('WAITING #2'));
        await tester.pump();
        verify(() => UiTestHarness.voiceSessionHandler.raiseHand()).called(1);
      },
    );

    testWidgets(
      'renders SPEAKING banner and DONE button when isMyTurn is true',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final voiceBloc = MockVoiceBloc();
        when(() => voiceBloc.state).thenReturn(
          const VoiceState(
            currentSpeakerId: 'me',
            timeRemainingS: 3,
            isMyTurn: true,
          ),
        );

        await tester.pumpWidget(buildOverlay(voiceBloc));

        expect(find.text('SPEAKING (3s)'), findsOneWidget);
        expect(find.text('DONE'), findsOneWidget);

        await tester.tap(find.text('DONE'));
        await tester.pump();
        verify(() => UiTestHarness.voiceSessionHandler.raiseHand()).called(1);
      },
    );

    testWidgets(
      'dispatches ShowErrorNotification when VoiceState emits failure',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final voiceBloc = MockVoiceBloc();
        final notificationBloc = UiTestHarness.createDefaultNotificationBloc();
        final controller = StreamController<VoiceState>.broadcast();
        whenListen(voiceBloc, controller.stream, initialState: const VoiceState());

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            notificationBloc: notificationBloc,
            child: BlocProvider<VoiceBloc>.value(
              value: voiceBloc,
              child: Scaffold(
                body: SizedBox.expand(
                  child: VoiceOverlay(
                    sessionHandler: UiTestHarness.voiceSessionHandler,
                  ),
                ),
              ),
            ),
          ),
        );

        controller.add(
          const VoiceState(failure: UnknownFailure('Mic permission denied')),
        );
        await tester.pump();

        verify(
          () => notificationBloc.add(
            any(
              that: isA<ShowErrorNotification>().having(
                (e) => e.message,
                'message',
                'Mic permission denied',
              ),
            ),
          ),
        ).called(1);

        await controller.close();
      },
    );
  });
}
