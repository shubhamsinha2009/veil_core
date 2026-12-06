import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/core/engine/domain/models/room_event.dart';
import 'package:veil_core/features/lobby/presentation/screens/join_room_screen.dart';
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

  group('JoinRoomScreen', () {
    testWidgets('does nothing when room code is empty', (tester) async {
      UiTestHarness.setTestScreenSize(tester);

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(child: const JoinRoomScreen()),
      );

      await tester.tap(find.byType(PrimaryButton));
      await tester.pump();

      verifyNever(
        () => UiTestHarness.webSocketSessionHandler.connect(
          any(),
          any(),
          displayName: any(named: 'displayName'),
        ),
      );
      verifyNever(
        () => UiTestHarness.webSocketSessionHandler.joinPrivateRoom(
          any(),
          password: any(named: 'password'),
          isSpectator: any(named: 'isSpectator'),
        ),
      );
    });

    testWidgets(
      'joins private room with uppercase code, password, spectator flag and navigates to /lobby on RoomJoined',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final mockPlatformUser = UiTestHarness.createMockUserPlatform(
          uid: 'guest-1',
          token: 'guest-token',
        );
        UiTestHarness.setMockFirebaseUser(mockPlatformUser);

        final sessionBloc = UiTestHarness.createDefaultSessionBloc();
        final roomEvents = StreamController<RoomEvent>.broadcast();
        when(
          () => UiTestHarness.webSocketSessionHandler.roomEventStream,
        ).thenAnswer((_) => roomEvents.stream);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            sessionBloc: sessionBloc,
            child: const JoinRoomScreen(),
          ),
        );

        final fields = find.byType(TextField);
        await tester.enterText(fields.at(0), 'abc123');
        await tester.enterText(fields.at(1), 'pass42');
        await tester.tap(find.byType(Checkbox));
        await tester.pump();

        await tester.tap(find.byType(PrimaryButton));
        await tester.pump();

        verify(
          () => UiTestHarness.webSocketSessionHandler.connect(
            AppConfig.instance.serverUrl,
            'guest-token',
            displayName: any(named: 'displayName'),
          ),
        ).called(1);
        verify(
          () => sessionBloc.add(any(that: isA<SessionHandlerSwapped>())),
        ).called(1);
        verify(
          () => UiTestHarness.webSocketSessionHandler.joinPrivateRoom(
            'ABC123',
            password: 'pass42',
            isSpectator: true,
          ),
        ).called(1);

        roomEvents.add(
          const RoomJoined(
            roomCode: 'ABC123',
            roomName: 'Royal Bluff',
            hostId: 'host-1',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('ROUTE:/lobby'), findsOneWidget);
        await roomEvents.close();
      },
    );

    testWidgets('shows error SnackBar and re-enables button on RoomError', (
      tester,
    ) async {
      UiTestHarness.setTestScreenSize(tester);
      final mockPlatformUser = UiTestHarness.createMockUserPlatform(
        token: 'guest-token',
      );
      UiTestHarness.setMockFirebaseUser(mockPlatformUser);

      final roomEvents = StreamController<RoomEvent>.broadcast();
      when(
        () => UiTestHarness.webSocketSessionHandler.roomEventStream,
      ).thenAnswer((_) => roomEvents.stream);

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(child: const JoinRoomScreen()),
      );

      await tester.enterText(find.byType(TextField).first, 'ROOM1');
      await tester.tap(find.byType(PrimaryButton));
      await tester.pump();

      expect(find.text('JOINING...'), findsOneWidget);

      roomEvents.add(
        const RoomError(code: 'NOT_FOUND', message: 'Room not found'),
      );
      await tester.pump();

      expect(find.text('Error: Room not found'), findsOneWidget);
      expect(find.text('JOIN ROOM'), findsNWidgets(2));

      await roomEvents.close();
    });
  });
}
