import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/core/engine/data/handlers/local_bot_session_handler.dart';
import 'package:veil_core/core/engine/domain/models/session_enums.dart';

void main() {
  group('LocalBotSessionHandler', () {
    late LocalBotSessionHandler handler;

    setUp(() {
      handler = LocalBotSessionHandler();
    });

    tearDown(() async {
      await handler.dispose();
    });

    test('startGame populates bot names and deals cards across players', () async {
      await handler.startGame(playerCount: 3, thinkingTimeS: 60);

      expect(handler.pNames['me'], 'You');
      expect(handler.pNames.containsKey('p1'), isTrue);
      expect(handler.pNames.containsKey('p2'), isTrue);
      expect(handler.currentState.participants.length, 3);
      expect(handler.currentState.phase, SessionPhase.thinking);

      final totalCards = handler.currentState.participants.fold<int>(
        0,
        (sum, p) => sum + p.unitCount,
      );
      expect(totalCards, 52);
    });

    test('sendChatMessage and sendEmojiMessage echo to chatStream', () async {
      final events = <Map<String, dynamic>>[];
      final sub = handler.chatStream.listen(events.add);

      handler.sendChatMessage('hello bots');
      handler.sendEmojiMessage('laugh');

      await Future<void>.delayed(Duration.zero);
      expect(events.length, 2);
      expect(events[0]['type'], 'chat');
      expect(events[0]['message'], 'hello bots');
      expect(events[0]['isMe'], isTrue);
      expect(events[1]['type'], 'emoji');
      expect(events[1]['emojiId'], 'laugh');

      await sub.cancel();
    });
  });
}
