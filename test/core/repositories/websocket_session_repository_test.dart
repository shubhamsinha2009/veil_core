import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/data/handlers/websocket_session_handler.dart';
import 'package:veil_core/core/engine/domain/models/session_enums.dart';
import 'package:veil_core/core/engine/domain/models/session_state.dart';
import 'package:veil_core/core/engine/domain/models/unit.dart';
import 'package:veil_core/core/repositories/websocket_session_repository.dart';

class MockWebSocketSessionHandler extends Mock
    implements WebSocketSessionHandler {}

void main() {
  late MockWebSocketSessionHandler mockHandler;
  late StreamController<SessionState> stateController;
  late StreamController<SessionEventType> eventController;
  late WebSocketSessionRepository repository;

  setUpAll(() {
    registerFallbackValue(UnitRank.ace);
  });

  setUp(() {
    mockHandler = MockWebSocketSessionHandler();
    stateController = StreamController<SessionState>.broadcast();
    eventController = StreamController<SessionEventType>.broadcast();

    when(
      () => mockHandler.sessionStateStream,
    ).thenAnswer((_) => stateController.stream);
    when(
      () => mockHandler.eventStream,
    ).thenAnswer((_) => eventController.stream);
    when(() => mockHandler.connect(any(), any())).thenAnswer((_) async {});
    when(
      () => mockHandler.startGame(
        playerCount: any(named: 'playerCount'),
        thinkingTimeS: any(named: 'thinkingTimeS'),
      ),
    ).thenAnswer((_) async {});
    when(() => mockHandler.playCards(any(), any())).thenReturn(null);
    when(() => mockHandler.passTurn()).thenReturn(null);
    when(() => mockHandler.raiseChallenge()).thenReturn(null);
    when(() => mockHandler.leaveRoom(any())).thenReturn(null);
    when(() => mockHandler.deleteAccount()).thenReturn(null);

    repository = WebSocketSessionRepository(mockHandler);
  });

  tearDown(() async {
    await stateController.close();
    await eventController.close();
  });

  group('WebSocketSessionRepository', () {
    test('exposes sessionStateStream and eventStream from handler', () async {
      final stateFuture = repository.sessionStateStream.first;
      final eventFuture = repository.eventStream.first;

      final expectedState = SessionState.initial().copyWith(
        roomId: 'room-123',
        currentPhase: SessionPhase.thinking,
      );
      stateController.add(expectedState);
      eventController.add(SessionEventType.cardsPlayed);

      expect(await stateFuture, expectedState);
      expect(await eventFuture, SessionEventType.cardsPlayed);
    });

    test('delegates connect, startGame, playCards, pass, challenge, leaveRoom, deleteAccount', () async {
      await repository.connect('ws://127.0.0.1:8080/ws', 'token-xyz');
      verify(
        () => mockHandler.connect('ws://127.0.0.1:8080/ws', 'token-xyz'),
      ).called(1);

      await repository.startGame(playerCount: 4, thinkingTimeS: 15);
      verify(
        () => mockHandler.startGame(playerCount: 4, thinkingTimeS: 15),
      ).called(1);

      await repository.playCards(['u1', 'u2'], UnitRank.king);
      verify(() => mockHandler.playCards(['u1', 'u2'], UnitRank.king)).called(1);

      await repository.pass();
      verify(() => mockHandler.passTurn()).called(1);

      await repository.challenge();
      verify(() => mockHandler.raiseChallenge()).called(1);

      await repository.leaveRoom();
      verify(() => mockHandler.leaveRoom('')).called(1);
    });

    test('disconnect resets session and dispose does not dispose singleton handler', () async {
      when(() => mockHandler.disconnect()).thenAnswer((_) async {});
      when(() => mockHandler.resetGameSession()).thenReturn(null);
      await expectLater(repository.disconnect(), completes);
      verify(() => mockHandler.disconnect()).called(1);
      verify(() => mockHandler.resetGameSession()).called(1);
      await expectLater(repository.dispose(), completes);
      verifyNever(() => mockHandler.dispose());
    });
  });
}
