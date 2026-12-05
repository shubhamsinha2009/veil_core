import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/features/offline/domain/local_game_engine.dart';
import 'package:veil_core/features/offline/domain/models/offline_models.dart';

void main() {
  group('LocalGameEngine', () {
    late LocalGameEngine engine;

    setUp(() {
      engine = LocalGameEngine();
    });

    test('starts in lobby phase with empty players', () {
      expect(engine.state.phase, OfflinePhase.lobby);
      expect(engine.state.players, isEmpty);
      expect(engine.state.pile, isEmpty);
    });

    test('addPlayer adds unique players up to 10 in lobby only', () {
      for (var i = 0; i < 12; i++) {
        engine.addPlayer('p$i', 'Player $i');
      }
      expect(engine.state.players.length, 10);

      // Duplicate ID is ignored
      engine.removePlayer('p9');
      expect(engine.state.players.length, 9);
      engine.addPlayer('p0', 'Duplicate');
      expect(engine.state.players.length, 9);
    });

    test('start requires at least 2 players and deals full deck', () {
      engine.addPlayer('p1', 'Alice');
      engine.start();
      expect(engine.state.phase, OfflinePhase.lobby);

      engine.addPlayer('p2', 'Bob');
      engine.start();

      expect(engine.state.phase, OfflinePhase.thinking);
      expect(engine.state.turnOrder.length, 2);
      expect(engine.state.participants.length, 2);

      final totalCards = engine.state.players.fold<int>(
        0,
        (sum, p) => sum + p.hand.length,
      );
      expect(totalCards, 52);
    });

    test('start deals 2 decks (104 cards) when more than 6 players', () {
      for (var i = 0; i < 7; i++) {
        engine.addPlayer('p$i', 'Player $i');
      }
      engine.start();

      final totalCards = engine.state.players.fold<int>(
        0,
        (sum, p) => sum + p.hand.length,
      );
      expect(totalCards, 104);
    });

    test('playCards validates turn, card ownership, and transitions to challenging', () {
      engine.addPlayer('p1', 'Alice');
      engine.addPlayer('p2', 'Bob');
      engine.start();

      final activeId = engine.state.activePlayerID;
      final otherId = engine.state.players.firstWhere((p) => p.id != activeId).id;
      final activePlayer = engine.state.playerMap[activeId]!;
      final firstCard = activePlayer.hand.first;

      // Wrong player cannot play
      engine.playCards(otherId, [firstCard.id], firstCard.rank);
      expect(engine.state.phase, OfflinePhase.thinking);
      expect(engine.state.pile, isEmpty);

      // Empty card list is ignored
      engine.playCards(activeId, [], firstCard.rank);
      expect(engine.state.phase, OfflinePhase.thinking);

      // Valid play
      engine.playCards(activeId, [firstCard.id], firstCard.rank);
      expect(engine.state.phase, OfflinePhase.challenging);
      expect(engine.state.pile.length, 1);
      expect(engine.state.declaredRank, firstCard.rank);
      expect(engine.state.activePlayerID, otherId);
      expect(engine.state.playerMap[activeId]!.hand.length, activePlayer.hand.length - 1);
    });

    test('challenge penalizes challenger on truthful play', () {
      engine.addPlayer('p1', 'Alice');
      engine.addPlayer('p2', 'Bob');
      engine.start();

      final blufferId = engine.state.activePlayerID;
      final challengerId =
          engine.state.players.firstWhere((p) => p.id != blufferId).id;
      final card = engine.state.playerMap[blufferId]!.hand.first;
      final challengerInitialCount =
          engine.state.playerMap[challengerId]!.hand.length;

      // Truthful play
      engine.playCards(blufferId, [card.id], card.rank);
      engine.challenge(challengerId);

      expect(engine.state.phase, OfflinePhase.thinking);
      expect(engine.state.pile, isEmpty);
      expect(engine.state.declaredRank, isNull);
      expect(
        engine.state.playerMap[challengerId]!.hand.length,
        challengerInitialCount + 1,
      );
      expect(engine.state.activePlayerID, blufferId);
    });

    test('challenge penalizes bluffer on bluff play', () {
      engine.addPlayer('p1', 'Alice');
      engine.addPlayer('p2', 'Bob');
      engine.start();

      final blufferId = engine.state.activePlayerID;
      final challengerId =
          engine.state.players.firstWhere((p) => p.id != blufferId).id;
      final card = engine.state.playerMap[blufferId]!.hand.first;
      final blufferInitialCount =
          engine.state.playerMap[blufferId]!.hand.length;

      // Pick a different rank to force a bluff
      final bluffRank = OfflineRank.values.firstWhere((r) => r != card.rank);

      engine.playCards(blufferId, [card.id], bluffRank);
      engine.challenge(challengerId);

      expect(engine.state.phase, OfflinePhase.thinking);
      expect(engine.state.pile, isEmpty);
      expect(
        engine.state.playerMap[blufferId]!.hand.length,
        blufferInitialCount,
      );
      expect(engine.state.activePlayerID, challengerId);
    });

    test('pass resets round when all other players pass', () {
      engine.addPlayer('p1', 'Alice');
      engine.addPlayer('p2', 'Bob');
      engine.start();

      final starterId = engine.state.activePlayerID;
      final otherId =
          engine.state.players.firstWhere((p) => p.id != starterId).id;
      final card = engine.state.playerMap[starterId]!.hand.first;

      engine.playCards(starterId, [card.id], card.rank);
      expect(engine.state.phase, OfflinePhase.challenging);

      engine.pass(otherId);

      expect(engine.state.phase, OfflinePhase.thinking);
      expect(engine.state.declaredRank, isNull);
      expect(engine.state.lastMove, isNull);
      expect(engine.state.pile, isEmpty);
      expect(engine.state.activePlayerID, starterId);
    });
  });
}
