import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/core/engine/domain/logic/game_rules.dart';
import 'package:veil_core/core/engine/domain/models/game_move.dart';
import 'package:veil_core/core/engine/domain/models/participant.dart';
import 'package:veil_core/core/engine/domain/models/unit.dart';

void main() {
  group('GameRules', () {
    test('isBluff returns false when all units match declaredRank', () {
      final move = GameMove(
        playerId: 'p1',
        declaredRank: UnitRank.ace,
        actualUnits: const [
          Unit(id: '1', type: UnitType.spades, rank: UnitRank.ace),
          Unit(id: '2', type: UnitType.hearts, rank: UnitRank.ace),
        ],
      );
      expect(GameRules.isBluff(move), isFalse);
    });

    test('isBluff returns true when any unit differs from declaredRank', () {
      final move = GameMove(
        playerId: 'p1',
        declaredRank: UnitRank.ace,
        actualUnits: const [
          Unit(id: '1', type: UnitType.spades, rank: UnitRank.ace),
          Unit(id: '2', type: UnitType.hearts, rank: UnitRank.king),
        ],
      );
      expect(GameRules.isBluff(move), isTrue);
    });

    test('getNextParticipantId wraps around circle and falls back to first', () {
      const participants = [
        Participant(id: 'p1', name: 'A', unitCount: 5),
        Participant(id: 'p2', name: 'B', unitCount: 5),
        Participant(id: 'p3', name: 'C', unitCount: 5),
      ];

      expect(GameRules.getNextParticipantId('p1', participants), 'p2');
      expect(GameRules.getNextParticipantId('p3', participants), 'p1');
      expect(GameRules.getNextParticipantId('unknown', participants), 'p1');
    });

    test('canParticipantCallBluff requires non-null lastMove and active participant', () {
      final move = GameMove(
        playerId: 'p1',
        declaredRank: UnitRank.two,
        actualUnits: const [
          Unit(id: '1', type: UnitType.clubs, rank: UnitRank.two),
        ],
      );

      expect(GameRules.canParticipantCallBluff('p2', 'p2', null), isFalse);
      expect(GameRules.canParticipantCallBluff('p3', 'p2', move), isFalse);
      expect(GameRules.canParticipantCallBluff('p2', 'p2', move), isTrue);
    });

    test('hasPlayerWon checks potentialWinnerId and pass/next-round conditions', () {
      expect(
        GameRules.hasPlayerWon(
          playerId: 'p1',
          potentialWinnerId: 'p2',
          passCount: 4,
          participantCount: 5,
          isNextPlayerStartingRound: true,
        ),
        isFalse,
      );

      expect(
        GameRules.hasPlayerWon(
          playerId: 'p1',
          potentialWinnerId: 'p1',
          passCount: 4,
          participantCount: 5,
          isNextPlayerStartingRound: false,
        ),
        isTrue,
      );

      expect(
        GameRules.hasPlayerWon(
          playerId: 'p1',
          potentialWinnerId: 'p1',
          passCount: 0,
          participantCount: 5,
          isNextPlayerStartingRound: true,
        ),
        isTrue,
      );
    });

    test('getBluffLoserId and shouldResetWinProgress handle bluff outcomes', () {
      expect(
        GameRules.getBluffLoserId(
          wasBluff: true,
          blufferId: 'bluffer',
          challengerId: 'challenger',
        ),
        'bluffer',
      );
      expect(
        GameRules.getBluffLoserId(
          wasBluff: false,
          blufferId: 'bluffer',
          challengerId: 'challenger',
        ),
        'challenger',
      );
      expect(GameRules.shouldResetWinProgress('bluffer', 'bluffer'), isTrue);
      expect(GameRules.shouldResetWinProgress('challenger', 'bluffer'), isFalse);
    });
  });
}
