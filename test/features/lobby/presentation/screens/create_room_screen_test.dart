import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/core/engine/domain/models/room_event.dart';
import 'package:veil_core/features/auth/domain/models/user_stats.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_state.dart';
import 'package:veil_core/features/lobby/presentation/screens/create_room_screen.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/shared/components/primary_button.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('CreateRoomScreen', () {
    testWidgets(
      'switching to Public Match hides boot amount and navigates to /matchmaking on submit',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const CreateRoomScreen()),
        );

        expect(find.text('BOOT AMOUNT (COINS)'), findsOneWidget);

        await tester.tap(find.text('Public Match'));
        await tester.pump();

        expect(find.text('BOOT AMOUNT (COINS)'), findsNothing);

        await tester.tap(find.byType(PrimaryButton));
        await tester.pumpAndSettle();

        expect(find.text('ROUTE:/matchmaking'), findsOneWidget);
      },
    );

    testWidgets(
      'shows insufficient coins snackbar when private room boot exceeds coins',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final mockUser = UiTestHarness.createMockAuthUser();
        const lowStats = UserStats(userId: 'u1', name: 'P1', coins: 50);
        final authBloc = UiTestHarness.createDefaultAuthBloc(
          state: Authenticated(mockUser, stats: lowStats),
        );

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const CreateRoomScreen(),
          ),
        );

        await tester.tap(find.byType(PrimaryButton));
        await tester.pump();

        expect(
          find.text('Insufficient coins for this boot amount!'),
          findsOneWidget,
        );
        verifyNever(
          () => UiTestHarness.webSocketSessionHandler.createPrivateRoom(
            roomName: any(named: 'roomName'),
            password: any(named: 'password'),
            maxPlayers: any(named: 'maxPlayers'),
            bootAmount: any(named: 'bootAmount'),
            voiceChat: any(named: 'voiceChat'),
            spectatorMode: any(named: 'spectatorMode'),
          ),
        );
      },
    );

    testWidgets(
      'connects, swaps handler, creates private room with form values, and navigates to /lobby on RoomCreated',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final mockPlatformUser = UiTestHarness.createMockUserPlatform(
          uid: 'host-1',
          displayName: 'Host',
          token: 'host-token',
        );
        UiTestHarness.setMockFirebaseUser(mockPlatformUser);

        final mockUser = UiTestHarness.createMockAuthUser(uid: 'host-1');
        const okStats = UserStats(userId: 'host-1', name: 'Host', coins: 500);
        final authBloc = UiTestHarness.createDefaultAuthBloc(
          state: Authenticated(mockUser, stats: okStats),
        );
        final sessionBloc = UiTestHarness.createDefaultSessionBloc();
        final roomEvents = StreamController<RoomEvent>.broadcast();
        when(
          () => UiTestHarness.webSocketSessionHandler.roomEventStream,
        ).thenAnswer((_) => roomEvents.stream);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            sessionBloc: sessionBloc,
            child: const CreateRoomScreen(),
          ),
        );

        // Update room name & password
        final textFields = find.byType(TextField);
        await tester.enterText(textFields.at(0), 'Royal Bluff');
        await tester.enterText(textFields.at(1), 'secret99');

        // Toggle Voice Chat off & Spectator Mode on
        final switches = find.byType(Switch);
        await tester.ensureVisible(switches.at(0));
        await tester.tap(switches.at(0));
        await tester.ensureVisible(switches.at(1));
        await tester.tap(switches.at(1));
        await tester.pump();

        await tester.tap(find.byType(PrimaryButton));
        await tester.pump();

        verify(
          () => UiTestHarness.webSocketSessionHandler.connect(
            AppConfig.instance.serverUrl,
            'host-token',
            displayName: 'Host',
          ),
        ).called(1);
        verify(
          () => sessionBloc.add(
            any(that: isA<SessionHandlerSwapped>()),
          ),
        ).called(1);
        verify(
          () => UiTestHarness.webSocketSessionHandler.createPrivateRoom(
            roomName: 'Royal Bluff',
            password: 'secret99',
            maxPlayers: 5,
            bootAmount: 100,
            voiceChat: false,
            spectatorMode: true,
          ),
        ).called(1);

        roomEvents.add(
          const RoomCreated(
            roomCode: 'XYZ123',
            roomId: 'room-1',
            roomName: 'Royal Bluff',
            hostId: 'host-1',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('ROUTE:/lobby'), findsOneWidget);
        await roomEvents.close();
      },
    );
  });
}
