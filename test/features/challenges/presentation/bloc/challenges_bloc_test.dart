import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/features/challenges/data/challenges_repository.dart';
import 'package:veil_core/features/challenges/domain/models/daily_challenge.dart';
import 'package:veil_core/features/challenges/presentation/bloc/challenges_bloc.dart';

class MockChallengesRepository extends Mock implements ChallengesRepository {}

void main() {
  late MockChallengesRepository mockRepository;
  late StreamController<List<DailyChallenge>> challengesController;

  final sampleChallenges = [
    DailyChallenge(
      id: 'c1',
      title: 'Win 3 Games',
      description: 'Win 3 multiplayer matches',
      goal: 3,
      reward: 150,
      type: 'wins',
      current: 2,
      completed: false,
      isClaimed: false,
    ),
    DailyChallenge(
      id: 'c2',
      title: 'Call 5 Bluffs',
      description: 'Successfully catch 5 bluffs',
      goal: 5,
      reward: 250,
      type: 'bluffs',
      current: 5,
      completed: true,
      isClaimed: false,
    ),
  ];

  setUp(() {
    mockRepository = MockChallengesRepository();
    challengesController = StreamController<List<DailyChallenge>>.broadcast();
    when(
      () => mockRepository.challengesStream,
    ).thenAnswer((_) => challengesController.stream);
    when(
      () => mockRepository.claimResultStream,
    ).thenAnswer((_) => const Stream<Map<String, dynamic>>.empty());
    when(() => mockRepository.isConnected).thenReturn(true);
    when(() => mockRepository.fetchChallenges()).thenReturn(null);
    when(() => mockRepository.claimReward(any())).thenReturn(null);
  });

  tearDown(() async {
    await challengesController.close();
  });

  group('ChallengesBloc', () {
    test('initial state is ChallengesInitial', () {
      final bloc = ChallengesBloc(mockRepository);
      expect(bloc.state, isA<ChallengesInitial>());
      bloc.close();
    });

    blocTest<ChallengesBloc, ChallengesState>(
      'emits [ChallengesLoading] and calls fetchChallenges on LoadChallenges',
      build: () => ChallengesBloc(mockRepository),
      act: (bloc) => bloc.add(LoadChallenges()),
      expect: () => [isA<ChallengesLoading>()],
      verify: (_) {
        verify(() => mockRepository.fetchChallenges()).called(1);
      },
    );

    blocTest<ChallengesBloc, ChallengesState>(
      'emits [ChallengesLoading, ChallengesLoaded] when repository stream emits',
      build: () => ChallengesBloc(mockRepository),
      act: (bloc) async {
        bloc.add(LoadChallenges());
        challengesController.add(sampleChallenges);
      },
      expect: () => [
        isA<ChallengesLoading>(),
        ChallengesLoaded(sampleChallenges),
      ],
    );

    blocTest<ChallengesBloc, ChallengesState>(
      'calls claimReward on ClaimChallenge event',
      build: () => ChallengesBloc(mockRepository),
      act: (bloc) => bloc.add(ClaimChallenge('c2')),
      expect: () => <ChallengesState>[],
      verify: (_) {
        verify(() => mockRepository.claimReward('c2')).called(1);
      },
    );

    test('close cancels repository stream subscription cleanly', () async {
      final bloc = ChallengesBloc(mockRepository);
      expect(challengesController.hasListener, isTrue);

      await bloc.close();

      expect(challengesController.hasListener, isFalse);
      challengesController.add(sampleChallenges);
    });
  });
}
