import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/data/handlers/websocket_session_handler.dart';
import 'package:veil_core/features/challenges/data/challenges_repository.dart';
import 'package:veil_core/features/challenges/domain/models/daily_challenge.dart';

class MockWebSocketSessionHandler extends Mock
    implements WebSocketSessionHandler {}

void main() {
  late MockWebSocketSessionHandler mockHandler;
  late StreamController<List<DailyChallenge>> challengesController;
  late StreamController<Map<String, dynamic>> claimResultController;
  late ChallengesRepository repository;

  setUp(() {
    mockHandler = MockWebSocketSessionHandler();
    challengesController = StreamController<List<DailyChallenge>>.broadcast();
    claimResultController = StreamController<Map<String, dynamic>>.broadcast();

    when(
      () => mockHandler.challengesStream,
    ).thenAnswer((_) => challengesController.stream);
    when(
      () => mockHandler.challengeClaimResultStream,
    ).thenAnswer((_) => claimResultController.stream);
    when(() => mockHandler.requestChallenges()).thenReturn(null);
    when(() => mockHandler.claimChallenge(any())).thenReturn(null);

    repository = ChallengesRepository(mockHandler);
  });

  tearDown(() async {
    await challengesController.close();
    await claimResultController.close();
  });

  group('ChallengesRepository', () {
    test('exposes challengesStream and claimResultStream from handler', () async {
      final challenge = DailyChallenge(
        id: 'c1',
        title: 'First Win',
        description: 'Win 1 game',
        goal: 1,
        reward: 100,
        type: 'wins',
        current: 1,
        completed: true,
        isClaimed: false,
      );

      final challengesFuture = repository.challengesStream.first;
      final claimFuture = repository.claimResultStream.first;

      challengesController.add([challenge]);
      claimResultController.add({'challengeId': 'c1', 'success': true});

      expect(await challengesFuture, [challenge]);
      expect(await claimFuture, {'challengeId': 'c1', 'success': true});
    });

    test('fetchChallenges delegates to handler.requestChallenges', () {
      repository.fetchChallenges();
      verify(() => mockHandler.requestChallenges()).called(1);
    });

    test('claimReward delegates to handler.claimChallenge', () {
      repository.claimReward('challenge-42');
      verify(() => mockHandler.claimChallenge('challenge-42')).called(1);
    });
  });

  group('DailyChallenge model', () {
    test('fromJson parses all fields accurately', () {
      final challenge = DailyChallenge.fromJson({
        'id': 'daily_1',
        'title': 'Bluff Master',
        'description': 'Win 2 rounds with bluffs',
        'goal': 4,
        'reward': 300,
        'type': 'bluffs',
        'current': 3,
        'completed': false,
        'isClaimed': false,
      });

      expect(challenge.id, 'daily_1');
      expect(challenge.title, 'Bluff Master');
      expect(challenge.description, 'Win 2 rounds with bluffs');
      expect(challenge.goal, 4);
      expect(challenge.reward, 300);
      expect(challenge.type, 'bluffs');
      expect(challenge.current, 3);
      expect(challenge.completed, isFalse);
      expect(challenge.isClaimed, isFalse);
      expect(challenge.progress, closeTo(0.75, 0.0001));
    });

    test('progress getter clamps values to [0.0, 1.0]', () {
      final zeroProgress = DailyChallenge(
        id: 'z',
        title: 'Zero',
        description: 'Desc',
        goal: 5,
        reward: 50,
        type: 'wins',
        current: -2,
        completed: false,
        isClaimed: false,
      );
      final overProgress = DailyChallenge(
        id: 'o',
        title: 'Over',
        description: 'Desc',
        goal: 5,
        reward: 50,
        type: 'wins',
        current: 9,
        completed: true,
        isClaimed: true,
      );

      expect(zeroProgress.progress, 0.0);
      expect(overProgress.progress, 1.0);
    });
  });
}
