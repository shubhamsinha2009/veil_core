import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/domain/handlers/voice_session_handler.dart';
import 'package:veil_core/core/repositories/websocket_voice_repository.dart';

class MockVoiceSessionHandler extends Mock implements VoiceSessionHandler {}

void main() {
  late MockVoiceSessionHandler mockHandler;
  late StreamController<Map<String, dynamic>> voiceStateController;
  late WebSocketVoiceRepository repository;

  setUp(() {
    mockHandler = MockVoiceSessionHandler();
    voiceStateController = StreamController<Map<String, dynamic>>.broadcast();

    when(() => mockHandler.raiseHand()).thenAnswer((_) async {});
    when(() => mockHandler.sendVoiceSDP(any())).thenReturn(null);
    when(() => mockHandler.sendVoiceICE(any())).thenReturn(null);

    repository = WebSocketVoiceRepository(
      mockHandler,
      voiceStateController.stream,
    );
  });

  tearDown(() async {
    await voiceStateController.close();
  });

  group('WebSocketVoiceRepository', () {
    test('exposes voiceStateStream', () async {
      final future = repository.voiceStateStream.first;
      final payload = <String, dynamic>{
        'speakerId': 'user-1',
        'queue': <String>['user-2'],
      };

      voiceStateController.add(payload);

      expect(await future, payload);
    });

    test('delegates raiseHand, sendSDP, and sendICE to VoiceSessionHandler', () async {
      await repository.initialize();
      await repository.raiseHand();
      verify(() => mockHandler.raiseHand()).called(1);

      final sdpData = <String, dynamic>{'sdp': 'v=0...', 'type': 'offer'};
      await repository.sendSDP(sdpData);
      verify(() => mockHandler.sendVoiceSDP(sdpData)).called(1);

      final iceData = <String, dynamic>{
        'candidate': 'cand-1',
        'sdpMid': '0',
        'sdpMLineIndex': 0,
      };
      await repository.sendICE(iceData);
      verify(() => mockHandler.sendVoiceICE(iceData)).called(1);

      await expectLater(repository.toggleMute(), completes);
      await expectLater(repository.dispose(), completes);
    });
  });
}
