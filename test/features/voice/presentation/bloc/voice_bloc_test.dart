import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/domain/handlers/voice_session_handler.dart';
import 'package:veil_core/core/error/failure.dart';
import 'package:veil_core/features/voice/presentation/bloc/voice_bloc.dart';

class MockVoiceSessionHandler extends Mock implements VoiceSessionHandler {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockVoiceSessionHandler mockHandler;

  setUp(() {
    mockHandler = MockVoiceSessionHandler();
    when(() => mockHandler.setVoiceCallback(any())).thenReturn(null);
    when(() => mockHandler.setVoiceManager(any())).thenReturn(null);
  });

  group('VoiceBloc', () {
    test('registers callback and manager on creation and clears on close', () async {
      final bloc = VoiceBloc(myUserId: 'user_1', handler: mockHandler);
      verify(() => mockHandler.setVoiceCallback(any())).called(1);
      verify(() => mockHandler.setVoiceManager(any())).called(1);

      await bloc.close();
      verify(() => mockHandler.setVoiceCallback(null)).called(1);
      verify(() => mockHandler.setVoiceManager(null)).called(1);
    });

    blocTest<VoiceBloc, VoiceState>(
      'updates speaker, queue position, and mute state on VoiceStateUpdated',
      build: () => VoiceBloc(myUserId: 'user_1', handler: mockHandler),
      act: (bloc) {
        bloc.add(
          const VoiceStateUpdated({
            'currentSpeakerId': 'user_1',
            'queue': ['user_2', 'user_1'],
            'timeRemainingS': 15,
            'version': 2,
          }),
        );
      },
      expect: () => [
        isA<VoiceState>()
            .having((s) => s.currentSpeakerId, 'currentSpeakerId', 'user_1')
            .having((s) => s.isMyTurn, 'isMyTurn', isTrue)
            .having((s) => s.isMuted, 'isMuted', isFalse)
            .having((s) => s.myQueuePosition, 'myQueuePosition', 1)
            .having((s) => s.timeRemainingS, 'timeRemainingS', 15),
      ],
    );

    blocTest<VoiceBloc, VoiceState>(
      'ignores outdated VoiceStateUpdated versions',
      build: () => VoiceBloc(myUserId: 'user_1', handler: mockHandler),
      act: (bloc) {
        bloc.add(
          const VoiceStateUpdated({
            'currentSpeakerId': 'user_2',
            'queue': <String>[],
            'timeRemainingS': 20,
            'version': 5,
          }),
        );
        bloc.add(
          const VoiceStateUpdated({
            'currentSpeakerId': 'user_3',
            'queue': <String>[],
            'timeRemainingS': 10,
            'version': 3, // Outdated: should be ignored
          }),
        );
      },
      expect: () => [
        isA<VoiceState>()
            .having((s) => s.currentSpeakerId, 'currentSpeakerId', 'user_2')
            .having((s) => s.isMyTurn, 'isMyTurn', isFalse)
            .having((s) => s.isMuted, 'isMuted', isTrue),
      ],
    );

    blocTest<VoiceBloc, VoiceState>(
      'emits failure when VoiceErrorOccurred is added',
      build: () => VoiceBloc(myUserId: 'user_1', handler: mockHandler),
      act: (bloc) {
        bloc.add(const VoiceErrorOccurred(UnknownFailure('Mic denied')));
      },
      expect: () => [
        isA<VoiceState>().having(
          (s) => s.failure?.message,
          'failure.message',
          'Mic denied',
        ),
      ],
    );
  });
}
