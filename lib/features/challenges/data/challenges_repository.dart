import '../../../core/engine/data/handlers/websocket_session_handler.dart';
import '../../../core/engine/domain/models/session_enums.dart';
import '../domain/models/daily_challenge.dart';

class ChallengesRepository {
  final WebSocketSessionHandler _handler;

  ChallengesRepository(this._handler);

  bool get isConnected =>
      _handler.connectionStatus == ConnectionStatus.connected;

  Stream<List<DailyChallenge>> get challengesStream =>
      _handler.challengesStream;
  Stream<Map<String, dynamic>> get claimResultStream =>
      _handler.challengeClaimResultStream;

  void fetchChallenges() {
    _handler.requestChallenges();
  }

  void claimReward(String challengeId) {
    _handler.claimChallenge(challengeId);
  }
}
